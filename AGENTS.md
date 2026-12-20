# AGENTS.md

Instructions for coding agents working on this repository. Humans should start with [README.md](README.md).

## What this is

caffeinate-meta keeps a Mac awake while any coding agent (Claude Code, Codex, Gemini CLI, …) is **working**, in any app, and lets it sleep normally once they're done. It's a background service (`caffeinate-metad`), a CLI (`caffeinate-meta`) and a menu-bar app (`caffeinate-meta-menubar`, shipped as `caffeinate-meta.app`), written in Swift for macOS 14+.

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

scripts/build-app.sh debug                    # → .build/app/debug/caffeinate-meta.app (ad-hoc signed)
scripts/e2e.sh [debug|release]                # end to end: real service + CLI + hooks vs pmset
scripts/e2e-app.sh [debug|release]            # end to end: real menu-bar app (needs a GUI session)
```

The e2e scripts isolate everything (temp socket/config/log, fake agents from `scripts/fixtures/`, built-in agents off) and check that no assertion or process is left behind. Run them after changing the service, protocol, supervisor or menu.

Run `swift build` and `swift test` before you say you're done. Both must pass with no warnings.

## Layout

```
Sources/CaffeinateCore/     library: all logic
  Detection/                which processes are agents, and are they working
  Leases/                   explicit holds from hooks/CLI, with expiry
  Policy/                   WakePolicy: the single place sleep decisions are made
  Power/                    IOKit adapters: assertion, power source, lid, thermal
  IPC/                      JSON-over-Unix-socket protocol, hook → request mapping
  Presentation/             MenuPresentation: what the menu bar shows, as pure values
  Support/                  config, paths, logging, duration parsing, restart backoff
Sources/CaffeinateDaemon/   caffeinate-metad: wires the loop together
Sources/CaffeinateCLI/      caffeinate-meta: status, hold, release, pause, resume, scan, hook, doctor
Sources/CaffeinateMenuBar/  caffeinate-meta-menubar: NSStatusItem, service supervisor, --self-test
Tests/CaffeinateCoreTests/  tests for the library
Hooks/                      config snippets that connect agents to the service; protocol reference
App/                        bundle resources (Info.plist); privileged helper still to come
Packaging/homebrew/         formula template for the tap
scripts/                    build-app.sh, e2e.sh, e2e-app.sh, lid-test.sh, fixtures/
```

## Rules

**Keep decisions pure.** `WakePolicy`, `LeaseTable`, `Pause`, `BusyClassifier`, `AgentCatalog`, `MenuPresentation` and `RestartBackoff` take values (including the current `Date`) and return values. No IOKit, libproc, sockets, clocks or files in them. That's what makes every power edge case testable without closing a laptop lid. System calls go in the thin adapters (`ProcessScanner`, `SleepAssertion`, `PowerStatus`, `LidSensor`, `ThermalLevel`) and stay as dumb as possible.

**New sleep rule? It goes in `WakePolicy.decide`,** with a test in `WakePolicyTests`. Don't scatter power conditions through the service.

**Safety invariants. Never break these:**
- Every way of keeping the Mac awake must end on its own: leases expire (max 4h), the process assertion dies with the process, and the policy releases below the battery floor and when critically hot.
- Nothing may leave `pmset disablesleep` on after the service stops. Stage 2's helper must turn it off on disconnect, at boot and on a timer. If you can't guarantee that, don't ship it.
- Never run `sudo` or change `pmset` settings from tests, CI or the debug build.
- A service started by the menu-bar app must exit when the app does (`CAFFEINATE_META_PARENT_PID`), and the app must never stop a service it didn't start.

**Hooks must be invisible.** `caffeinate-meta hook …` prints nothing to stdout, always exits 0 and gives up after 1s. Some agents add hook output to the model's context, and a hook failure must never block an agent.

**The socket protocol is public API.** Requests are flat, one line of JSON. Add optional fields; never rename or remove one.

**Detection means "working", not "running".** An open session waiting for input must not keep the Mac awake. If you change detection, check it with `caffeinate-meta scan` against real idle and busy agents, not just unit tests.

## Conventions

- Swift 6 language mode with strict concurrency. Service state lives on one serial `DispatchQueue`; mark classes `@unchecked Sendable` only when that confinement is real and commented.
- Tests use Swift Testing (`import Testing`, `@Test`, `#expect`), not XCTest. `#expect` can't call `mutating` methods; assign the result to a `let` first.
- No new dependencies without a clear reason. Currently only `swift-argument-parser`, used by the CLI.
- User-facing text (CLI output, logs, docs) is plain and specific: say what happened and what to do next.
- Adding an agent: add it to `AgentCatalog.builtIn` and add a test in `AgentCatalogTests`, using the real executable path and argv from `caffeinate-meta scan`/`ps`.
