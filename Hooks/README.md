# Agent hooks

Hooks tell the service exactly when an agent starts and stops working, instead of it guessing from CPU use. They're optional: without them the process scan still works.

Every hook runs `caffeinate-meta hook <agent>`, which reads the agent's JSON payload on stdin, turns it into a hold or release, prints nothing and always exits 0.

## Claude Code

Merge [`claude-code/settings.json`](claude-code/settings.json) into `~/.claude/settings.json` (all projects) or a project's `.claude/settings.json`.

| Event | Effect |
|---|---|
| `UserPromptSubmit`, `PostToolUse` | Hold `claude:<session_id>` for 15 minutes, renewing on every tool call |
| `Stop`, `SessionEnd` | Release it |

If a session crashes, its hold expires after 15 minutes without activity.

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

Every reply is `{"ok": true|false, "error": "…", "status": {…}}`. In 0.2 `status` gains `pausedUntil` (only while paused) and `servicePID`.
