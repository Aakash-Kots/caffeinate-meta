# Agent hooks

Hooks tell the service exactly when an agent starts and stops working, instead of it guessing from CPU use. They're optional: without them the process scan still works.

Every hook runs `caffeinate-meta hook <agent>`, which reads the agent's JSON payload on stdin, turns it into a hold or release, prints nothing and always exits 0.

## Setting them up

```sh
caffeinate-meta hooks status              # which agents have them
caffeinate-meta hooks install             # every agent whose settings folder exists
caffeinate-meta hooks install claude codex
caffeinate-meta hooks remove              # take them out again
```

Or use **Agent Hooks** in the menu-bar app, which runs the same code with the CLI inside the app.

`install` edits the agent's user settings file. It keeps everything else in the file, and adds nothing if the hooks are already there, so running it twice is safe. Before each change it saves the file next to itself as `<file>.caffeinate-meta-backup-<time>` (never overwriting an earlier backup). It writes atomically and keeps the file's permissions. It leaves alone a file that isn't plain JSON (e.g. one with comments) and says so; add the hooks by hand there. `remove` takes out only entries whose command runs `caffeinate-meta hook`. The result has the same settings as before, though key order and spacing may differ. The first backup is the original file, byte for byte.

After installing, Claude Code and Gemini CLI pick the hooks up when a session starts. Codex runs new hooks only after you trust them with `/hooks`.

Snippets for doing it by hand, or for a project's settings, are in this folder. They call `caffeinate-meta` from `PATH`; `install` writes the full path of the CLI instead.

## Claude Code

File: `~/.claude/settings.json` (or `$CLAUDE_CONFIG_DIR/settings.json`). Snippet: [`claude-code/settings.json`](claude-code/settings.json).

| Event | Effect |
|---|---|
| `UserPromptSubmit`, `PostToolUse` | Hold `claude:<session_id>` for 15 minutes, renewing on every tool call |
| `Stop`, `SessionEnd` | Release it |

## Codex

File: `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`). Snippet: [`codex/hooks.json`](codex/hooks.json). Timeouts are in seconds; Codex allows at most 3 for `Interrupt` and `SessionEnd`.

| Event | Effect |
|---|---|
| `UserPromptSubmit`, `PostToolUse` | Hold `codex:<session_id>` for 15 minutes |
| `Stop`, `Interrupt`, `SessionEnd` | Release it |

## Gemini CLI

File: `~/.gemini/settings.json`. Snippet: [`gemini/settings.json`](gemini/settings.json). Timeouts are in milliseconds, and each hook has a `name`. Google is moving Gemini CLI users to Antigravity CLI; these hooks are for Gemini CLI and haven't been tried against a live install here.

| Event | Effect |
|---|---|
| `BeforeAgent`, `AfterTool` | Hold `gemini:<session_id>` for 15 minutes |
| `AfterAgent`, `SessionEnd` | Release it |

`caffeinate-meta hook <agent>` also maps `PreToolUse` (Claude Code, Codex) and `BeforeTool` (Gemini CLI) to a hold, if you add those events by hand. If a session crashes, its hold expires after 15 minutes without activity.

## Any other agent

Send one line of JSON to the service's socket (`~/Library/Application Support/caffeinate-meta/service.sock`):

```sh
caffeinate-meta hold my-agent:42 --ttl 15m --agent my-agent   # or:
echo '{"command":"hold","id":"my-agent:42","agent":"my-agent","ttlSeconds":900}' | nc -U "$HOME/Library/Application Support/caffeinate-meta/service.sock"

caffeinate-meta release my-agent:42
```

Renew the hold (send `hold` again with the same id) while working, and release it when done.

## The socket protocol

One line of JSON in, one line out, then the connection closes. Fields are flat; unknown fields are ignored, and new ones are only ever added, so old clients keep working.

| `command` | Fields | Effect |
|---|---|---|
| `status` | | Returns `status` (what `caffeinate-meta status --json` prints) |
| `hold` | `id` (required), `agent`, `reason`, `ttlSeconds` (default 900, at most 14400) | Holds or renews a lease |
| `release` | `id` (required) | Ends a lease |
| `pause` | `ttlSeconds` (default 3600, at most 86400) | Lets the Mac sleep normally whatever is working. Added in 0.2 |
| `resume` | | Ends a pause. Added in 0.2 |

Every reply is `{"ok": true|false, "error": "…", "status": {…}}`. In 0.2 `status` gains `pausedUntil` (only while paused) and `servicePID`. In 0.3 it gains `powerSimulated` (only when `CAFFEINATE_META_SIMULATE_POWER` is set, for testing) and `systemSleepDisabled` (only when the service has the lid-closed helper).
