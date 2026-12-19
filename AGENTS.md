# AGENTS.md

Instructions for coding agents working on this repository. Humans should start with [README.md](README.md).

## What this is

caffeinate-meta keeps a Mac awake while any coding agent (Claude Code, Codex, Gemini CLI, …) is **working**, in any app, and lets it sleep normally once they're done. It's a background service (`caffeinate-metad`) plus a CLI (`caffeinate-meta`), written in Swift for macOS 14+.

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) before changing how detection, leases or the wake policy work. [docs/ROADMAP.md](docs/ROADMAP.md) says what's built and what's next.

## Commands

```sh
swift build                                   # debug build → .build/debug/
swift test                                    # all tests (Swift Testing)
swift test --filter WakePolicy                # one suite
swift build -c release                        # what Homebrew ships

.build/debug/caffeinate-meta scan             # what agents are running, busy or idle (no service needed)
.build/debug/caffeinate-meta doctor           # power, lid, thermal, config, service

# Run a dev copy of the service next to an installed one
CAFFEINATE_META_SOCKET=/tmp/cm-dev.sock .build/debug/caffeinate-metad
CAFFEINATE_META_SOCKET=/tmp/cm-dev.sock .build/debug/caffeinate-meta status
pmset -g assertions | grep -A1 caffeinate-meta   # confirm the assertion
```

Run `swift build` and `swift test` before you say you're done. Both must pass with no warnings.

## Layout

```
Sources/CaffeinateCore/     library: all logic
  Detection/                which processes are agents, and are they working
  Leases/                   explicit holds from hooks/CLI, with expiry
  Policy/                   WakePolicy: the single place sleep decisions are made
  Power/                    IOKit adapters: assertion, power source, lid, thermal
  IPC/                      JSON-over-Unix-socket protocol, hook → request mapping
  Support/                  config, paths, logging, duration parsing
Sources/CaffeinateDaemon/   caffeinate-metad: wires the loop together
Sources/CaffeinateCLI/      caffeinate-meta: status, hold, release, scan, hook, doctor
Tests/CaffeinateCoreTests/  tests for the library
Hooks/                      config snippets that connect agents to the service
App/                        stage 2: menu-bar app + privileged helper (not built yet)
Packaging/homebrew/         formula template for the tap
scripts/                    lid-test.sh and other manual tools
```

## Rules

**Keep decisions pure.** `WakePolicy`, `LeaseTable`, `BusyClassifier` and `AgentCatalog` take values (including the current `Date`) and return values. No IOKit, libproc, sockets, clocks or files in them. That's what makes every power edge case testable without closing a laptop lid. System calls go in the thin adapters (`ProcessScanner`, `SleepAssertion`, `PowerStatus`, `LidSensor`, `ThermalLevel`) and stay as dumb as possible.

**New sleep rule? It goes in `WakePolicy.decide`,** with a test in `WakePolicyTests`. Don't scatter power conditions through the service.

**Safety invariants. Never break these:**
- Every way of keeping the Mac awake must end on its own: leases expire (max 4h), the process assertion dies with the process, and the policy releases below the battery floor and when critically hot.
- Nothing may leave `pmset disablesleep` on after the service stops. Stage 2's helper must turn it off on disconnect, at boot and on a timer. If you can't guarantee that, don't ship it.
- Never run `sudo` or change `pmset` settings from tests, CI or the debug build.

**Hooks must be invisible.** `caffeinate-meta hook …` prints nothing to stdout, always exits 0 and gives up after 1s. Some agents add hook output to the model's context, and a hook failure must never block an agent.

**The socket protocol is public API.** Requests are flat, one line of JSON. Add optional fields; never rename or remove one.

**Detection means "working", not "running".** An open session waiting for input must not keep the Mac awake. If you change detection, check it with `caffeinate-meta scan` against real idle and busy agents, not just unit tests.

## Conventions

- Swift 6 language mode with strict concurrency. Service state lives on one serial `DispatchQueue`; mark classes `@unchecked Sendable` only when that confinement is real and commented.
- Tests use Swift Testing (`import Testing`, `@Test`, `#expect`), not XCTest. `#expect` can't call `mutating` methods; assign the result to a `let` first.
- No new dependencies without a clear reason. Currently only `swift-argument-parser`, used by the CLI.
- User-facing text (CLI output, logs, docs) is plain and specific: say what happened and what to do next.
- Adding an agent: add it to `AgentCatalog.builtIn` and add a test in `AgentCatalogTests`, using the real executable path and argv from `caffeinate-meta scan`/`ps`.
