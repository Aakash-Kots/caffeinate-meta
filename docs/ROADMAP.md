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
- [ ] `caffeinate-meta install-hooks claude` that merges the snippet into `~/.claude/settings.json` safely
- [ ] Codex, Gemini CLI, opencode: check which events each exposes; add `hook <agent>` mappings where there's a start *and* stop signal
- [ ] Document the socket protocol for agent authors

## 4. Stage 2: app bundle, lid closed, menu bar
- [ ] `App/project.yml` (XcodeGen) building the `.app` with the service, helper and menu bar
- [ ] Privileged helper via `SMAppService.daemon`, XPC with caller code-signature check
- [ ] Fail-safes: off on disconnect, at helper start, on watchdog timeout
- [ ] Menu bar: what's holding the Mac awake, pause for 1h, lid-closed toggle
- [ ] Signed + notarized DMG from GitHub Actions; Homebrew cask

## Later
- Sparkle auto-updates
- Per-agent rules (e.g. never hold for a given agent on battery)
- Notification when the battery floor ends a hold mid-task
