# Architecture

## The problem in one paragraph

When a Mac sleeps, every process freezes; there's no way to exempt one. So "keep agents running" means "keep the whole Mac from sleeping while any agent is working, then let it sleep." Two things make that hard: telling a **working** agent from one that's merely **open** (sessions sit idle for hours), and **closing the lid**, which sleeps the Mac regardless of ordinary power assertions.

## How macOS sleep can be held off

| Mechanism | Stops idle sleep | Stops lid-close sleep (AC) | Stops lid-close sleep (battery) | Needs root | Released if we crash |
|---|---|---|---|---|---|
| `PreventUserIdleSystemSleep` assertion (`caffeinate -i`) | ✅ | ❌ | ❌ | No | ✅ |
| `PreventSystemSleep` assertion (`caffeinate -s`) | ✅ | ⚠️ unverified, run `scripts/lid-test.sh` | ❌ ignored on battery | No | ✅ |
| `pmset -a disablesleep 1` | ✅ | ✅ | ✅ | **Yes** | ❌ **stays on** |

Stage 1 uses only the first row. Stage 2 adds the third, behind a privileged helper with fail-safes, because a crash would otherwise leave a Mac awake in a bag.

## Components

```
 agents (any app)                 caffeinate-metad (user LaunchAgent)
 ─────────────────                ─────────────────────────────────────────────────────────
 claude, codex, gemini …  ──scan──▶ ProcessScanner ─▶ BusyClassifier ─┐
                                                                     ├─▶ WakePolicy ─▶ SleepAssertion
 hooks / caffeinate-meta hold ─socket─▶ LeaseTable ──────────────────┘        │        (IOKit)
                                                                              │
                           PowerStatus · ThermalLevel · (LidSensor) ──────────┘
                                                                              │ stage 2
                                                                              ▼
                                                  privileged helper (root LaunchDaemon, XPC)
                                                  pmset disablesleep on/off + fail-safes
```

Every `scanIntervalSeconds` (default 2s), and immediately on any hold/release, the service:

1. **Scans** (`ProcessScanner`): lists this user's processes with `libproc`, builds the parent→child tree, and matches agents by executable name, or by script name when the executable is an interpreter (`node …/bin/gemini`). Sub-agents nested under another agent are folded into their parent.
2. **Measures**: sums CPU time for each agent's whole subtree: the agent, the children it has reaped, and all live descendants. Tool calls (`npm test`, builds) run as children, so their work counts.
3. **Classifies** (`BusyClassifier`): busy if the subtree used ≥ `busyCPUPercent` of a core since the last scan, and stays busy for `idleGraceSeconds` after. Pure, unit-tested.
4. **Collects holds**: busy processes plus unexpired leases (`LeaseTable`).
5. **Decides** (`WakePolicy.decide`): one pure function from holds + power + thermal + settings to "hold the assertion? disable sleep?" with a human-readable reason.
6. **Applies**: takes or releases one `PreventUserIdleSystemSleep` assertion, logging only on changes.

## Two ways to detect work

| | Process scan | Hooks / leases |
|---|---|---|
| Setup | None; works with any agent | Per agent (`Hooks/`) |
| Precision | Heuristic: CPU over a threshold | Exact start/stop events |
| Failure mode | Long silent model calls can look idle (grace period covers most) | Agent crash leaves a lease (expiry covers it) |

Both feed the same policy, so either one can keep the Mac awake. Hooks are preferred where an agent supports them; the scan makes everything else work out of the box.

### What CPU use actually looks like (measured 2026-12-18, Claude Code 2.1 / Codex 0.177, Apple Silicon)

| Agent state | CPU across agent + children, per 2s window |
|---|---|
| Open, waiting for input (8 sessions) | 0.0–0.6% peak |
| Streaming a response / writing files | 0.5–2.5% |
| Running a tool (shell, build) | 3%+ |

Streaming tokens is cheap, so a working agent and an idle one are only about 1 point apart. The default threshold is therefore 1%, with a 90s grace period so a few quiet windows don't end a hold. This is the weakest part of detection: if it misfires, raise `busyCPUPercent` and rely on hooks. Network activity (bytes received from the model API) is a candidate second signal; see the roadmap.

## Why these choices

- **"Working", not "running".** Conductor's own *Caffeinate while agents are running* setting uses session status (`working`/`waiting`) for the same reason. On a typical machine most agent processes sit at ~0% CPU waiting for input.
- **One assertion, not one per agent.** Easier to reason about, and `pmset -g assertions` shows one clear owner.
- **Unix socket with one line of JSON** instead of XPC: any language, `nc -U` for debugging, no code signing needed in stage 1. Stage 2's helper uses XPC because it runs as root and must verify who's calling.
- **Polling, not process-launch notifications.** Endpoint Security would tell us about launches instantly, but needs an entitlement Apple grants by request. A 2s `libproc` scan costs a few milliseconds.
- **Swift.** IOKit power APIs, `SMAppService`, XPC and the menu bar are all native. Speed is the same as Rust for this workload.

## Stage 2: lid closed and the app bundle (planned)

```
caffeinate-meta.app
├── Contents/MacOS/caffeinate-meta           menu-bar UI (SwiftUI MenuBarExtra), socket client
├── Contents/MacOS/caffeinate-metad          the same service, registered with SMAppService.agent
├── Contents/MacOS/caffeinate-meta-helper    root helper, registered with SMAppService.daemon
└── Contents/Library/LaunchDaemons/…plist    helper's launchd job (BundleProgram)
```

The helper exposes one XPC call, `setSleepDisabled(Bool)`, checks the caller's code signature, and **turns sleep back on** when:
- the service's XPC connection drops (crash, quit, update);
- the helper starts (covers a reboot or panic while it was on);
- no renewal has arrived within a few minutes (watchdog).

The policy already decides `disableSystemSleep` with the battery and thermal guards; stage 2 only adds the code that acts on it. Shipping it needs an Apple Developer ID for signing and notarization.
