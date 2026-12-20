# Roadmap

## 1. Measure lid-close behaviour
- [ ] Run `scripts/lid-test.sh` in each mode (`none`, `idle`, `system`, `disablesleep`) on battery and on AC, on Apple Silicon
- [ ] Record results in `docs/ARCHITECTURE.md` (replace the ⚠️ row)

## 2. Core service and CLI: stage 1 ✅ scaffolded
- [x] Swift package: `CaffeinateCore`, `caffeinate-metad`, `caffeinate-meta`
- [x] Agent detection by executable or interpreter script name
- [x] Busy/idle from subtree CPU with grace period
- [x] Leases with expiry; JSON-over-Unix-socket protocol
- [x] `WakePolicy` with battery floor and thermal cut-off
- [x] `PreventUserIdleSystemSleep` assertion
- [x] CLI: `status`, `hold`, `release`, `scan`, `hook claude`, `doctor`
- [ ] Tune `busyCPUPercent` / `idleGraceSeconds` against real sessions (long model calls, big builds). First measurement in ARCHITECTURE.md: idle ≤0.6%, streaming 0.5–2.5%, so the margin is thin
- [ ] Evaluate network activity per agent (bytes received from the model API) as a second busy signal for the streaming phase
- [ ] React to power-source changes immediately (`IOPSNotificationCreateRunLoopSource`) instead of on the next scan
- [ ] First release: tag `v0.1.0`, publish the Homebrew tap (`Packaging/homebrew/`)

## 3. Hooks
- [x] Claude Code: `Hooks/claude-code/settings.json` → `caffeinate-meta hook claude`
- [x] `caffeinate-meta hooks install|remove|status`: merges into the agent's user settings safely (keeps other settings, idempotent, timestamped backups, atomic writes, refuses non-JSON files); also in the menu under **Agent Hooks**
- [x] Codex (`hook codex`, `~/.codex/hooks.json`) and Gemini CLI (`hook gemini`, `~/.gemini/settings.json`), mapped from their documented events
- [ ] Try the Codex hooks in a live session after `/hooks` trust, and Gemini CLI's on a live install (not installed here; Google is moving users to Antigravity CLI)
- [ ] opencode: check which events it exposes
- [x] Document the socket protocol for agent authors (`Hooks/README.md`)

## 4. Stage 2: app bundle, menu bar, lid closed
- [x] `.app` bundle with the menu bar, service and CLI: `scripts/build-app.sh` (SPM + ad-hoc codesign; XcodeGen dropped, it wasn't needed)
- [x] Menu bar (AppKit `NSStatusItem`): what's holding the Mac awake, per-hold release, keep awake for 1h, pause for 1h / resume, start at login, copy status
- [x] App supervises its own service: starts it, restarts with backoff, and the service exits when the app does (even on `kill -9`)
- [x] `pause` / `resume` in the protocol, CLI and policy
- [x] End-to-end tests: `scripts/e2e.sh` (service, CLI, hooks), `scripts/e2e-app.sh` (real app, `--self-test`)
- [x] Privileged helper (`caffeinate-meta-helper`) registered with `SMAppService.daemon`, XPC with a Developer ID team-pinned code-signature requirement
- [x] Fail-safes: sleep back on at helper start, on disconnect, on lease expiry (watchdog), on SIGTERM; tested with a fake backend
- [x] Lid-closed menu item follows the helper's state (needs signing → set up → allow → on)
- [x] Power simulation for tests (`CAFFEINATE_META_SIMULATE_POWER`, stricter only)
- [x] Local drag-to-Applications DMG: `scripts/package-dmg.sh` (checks contents, signature, no secrets or home paths)
- [ ] **Needs a Developer ID:** sign with `SIGN_IDENTITY`, notarize, then register the helper on a real Mac and run `scripts/lid-test.sh` with the lid closed
- [ ] Signed + notarized DMG from GitHub Actions; Homebrew cask
- [ ] Notify when the service can't start (today the menu says so)

## Later
- Sparkle auto-updates
- Per-agent rules (e.g. never hold for a given agent on battery)
- Notification when the battery floor ends a hold mid-task
