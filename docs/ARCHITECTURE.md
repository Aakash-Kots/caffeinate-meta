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
 agents (any app)                 caffeinate-metad (child of the menu-bar app, or launchd)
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
5. **Decides** (`WakePolicy.decide`): one pure function from holds + power + thermal + pause + settings to "hold the assertion? disable sleep?" with a human-readable reason. A pause (`Pause`, at most 24h) wins over everything and only ever lets the Mac sleep more.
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

## The menu-bar app

```
caffeinate-meta.app                         built by scripts/build-app.sh, signed ad hoc
├── Contents/MacOS/caffeinate-meta-menubar  AppKit NSStatusItem, LSUIElement (no Dock icon)
├── Contents/MacOS/caffeinate-metad         the same service as the CLI install
├── Contents/MacOS/caffeinate-meta          the CLI, for hooks
└── Contents/Resources/Hooks/               hook snippets
```

The app is only a socket client plus a supervisor. All sleep decisions stay in the service.

- **Status:** every 2s (and whenever the menu opens or an action runs) it sends `status` and builds the menu from `MenuPresentation.make`, a pure function in `CaffeinateCore`. Every menu state is unit-tested there; the AppKit code just copies titles and enabled flags.
- **Actions** are ordinary protocol requests: `hold`/`release` with id `menu-bar` (1h), `pause`/`resume`, and `release` for any hold listed.
- **Supervision** (`ServiceSupervisor`): if nothing answers on the socket, the app starts its bundled `caffeinate-metad` as a child process, with `CAFFEINATE_META_PARENT_PID` set to its own pid. If that child exits, the app starts it again after 1s, 2s, 4s … up to 30s (`RestartBackoff`), so a crash loop can't spin the CPU. If another service already answers (`brew services`, a dev copy), the app uses it and never stops it.
- **The service never outlives the app that started it.** The service watches `CAFFEINATE_META_PARENT_PID` with a `DispatchSource` process-exit source and stops when that process goes, even after `kill -9` of the app. It also checks before binding the socket, so an orphan never starts. On a normal quit the app sends SIGTERM and waits up to 2s.
- **Why AppKit, not SwiftUI `MenuBarExtra`:** an `NSMenu` can be driven from code (`performActionForItem`, `performClick` on the status item), which is what `--self-test` does. It also gives submenus per hold and disabled items with subtitles.
- **Why not `SMAppService.agent` for the service:** a launchd agent registered by the app keeps running after the app quits, so the menu could no longer stop it. Running it as the app's child keeps "quit means nothing keeps the Mac awake" simple. Users who want the service without the app use `brew services`.
- **Start at Login** uses `SMAppService.mainApp` and only shows when running from a bundle.

### Testing the app without a person at the Mac

`caffeinate-meta-menubar --self-test <dir>` runs the real app against a real service it starts. It clicks the real menu items, opens the real menu from the status item, kills the service with SIGKILL to check the restart, and checks `pmset -g assertions` after each step. It refuses to run without `CAFFEINATE_META_SOCKET` and `CAFFEINATE_META_CONFIG`, so it can't touch a real install. `scripts/e2e-app.sh` runs it and then checks the app's quit and crash paths from outside.

Screen Recording permission would be needed to capture the menu's real pixels, because the window server draws menus. So the self-test saves *drawings* of the live `NSMenu` and the status item's image (labelled as such), and separately checks that the real menu window appeared on screen.

## Stage 2: lid closed (planned, not built)

```
caffeinate-meta.app
├── Contents/MacOS/caffeinate-meta-helper    root helper, registered with SMAppService.daemon
└── Contents/Library/LaunchDaemons/…plist    helper's launchd job (BundleProgram)
```

The helper exposes one XPC call, `setSleepDisabled(Bool)`, checks the caller's code signature, and **turns sleep back on** when:
- the service's XPC connection drops (crash, quit, update);
- the helper starts (covers a reboot or panic while it was on);
- no renewal has arrived within a few minutes (watchdog).

The policy already decides `disableSystemSleep` with the battery and thermal guards, and `status --json` reports it. Today the service logs that lid-closed mode "needs the privileged helper" and keeps holding only the lid-open assertion; the menu shows **Keep Running with Lid Closed** disabled. Stage 2 only adds the code that acts on the decision. Shipping it needs an Apple Developer ID (`SMAppService.daemon` and the XPC code-signature check don't work with ad-hoc signing) and testing on a real Mac with `sudo`, which tests and CI must never do.

What is verified today without touching `pmset`: `WakePolicyTests` covers every lid-closed rule (AC, battery spare charge, heat, pause), and `scripts/e2e.sh` turns lid-closed mode on against the real service and checks that `decision.disableSystemSleep` is true, the log says it needs the helper, and `pmset -g` still shows `SleepDisabled 0`.
