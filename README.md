# caffeinate-meta

`caffeinate` for every coding agent on your Mac at once.

Start Claude Code, Codex, Gemini CLI or any other agent, in any app, and walk away. The Mac stays awake while an agent is **working** and goes back to sleeping normally once the last one finishes. Agents that are open but waiting for you don't count. Nothing keeps the screen on, so battery use stays low.

> **Status:** early. The service, CLI and menu-bar app work from source (lid open, any app). Keeping the Mac running with the lid closed uses a privileged helper that is built but only runs in a Developer ID-signed app, which doesn't exist yet; see [docs/ROADMAP.md](docs/ROADMAP.md).

## Why

Agents run for minutes or hours. macOS sleeps when the Mac sits idle, which pauses every agent mid-task. Running `caffeinate` by hand for each one is easy to forget. Leaving it on all the time drains the battery long after the work is done. Some apps (Conductor, for one) can keep the Mac awake for their own agents, but not for agents in other apps.

## How it works

1. A small background service watches for agent processes (`claude`, `codex`, `gemini`, `opencode`, `cursor-agent`, `aider`, `amp`, plus any you add), whatever app started them.
2. It measures CPU use across each agent and its child processes. An agent counts as working while it, or a tool it's running, uses CPU, and for 90 seconds after.
3. Agents with hooks (Claude Code, Codex, Gemini CLI) can say exactly when they start and stop: `caffeinate-meta hooks install` sets them up. See [Hooks/](Hooks/).
4. While anything is working, the service holds one `PreventUserIdleSystemSleep` assertion, the same as `caffeinate -i`. The display can still sleep.
5. When the last agent finishes, or the battery drops to 10%, or the Mac gets critically hot, it lets go and the Mac sleeps on its normal schedule.

More detail in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Install

Homebrew is coming with the first release. For now, from source (needs Xcode 16 or later, macOS 14 or later).

### Menu-bar app

```sh
git clone https://github.com/Aakash-Kots/caffeinate-meta && cd caffeinate-meta
scripts/build-app.sh                       # → .build/app/release/caffeinate-meta.app
cp -R .build/app/release/caffeinate-meta.app /Applications/
open /Applications/caffeinate-meta.app
```

Or build a disk image and drag the app to Applications: `scripts/package-dmg.sh` → `.build/dist/caffeinate-meta-<version>.dmg`.

A cup appears in the menu bar. The app starts the service inside its bundle (`Contents/MacOS/caffeinate-metad`) and stops it when you quit. If a service is already running (for example from `brew services`), the app uses that one instead and leaves it alone.

| Icon | Meaning |
|---|---|
| Filled cup | Keeping the Mac awake: an agent is working, or something holds it |
| Empty cup | Sleeping normally |
| Pause circle | Paused: the Mac sleeps normally whatever is working |
| Dimmed cup | The service isn't running yet (the app restarts it if it crashes) |

The menu shows which agents are working, every hold (with a **Release** button each), **Keep Awake for 1 Hour**, **Pause for 1 Hour** / **Resume**, **Agent Hooks** (add or remove each agent's hooks), **Start at Login**, and **Copy Status as JSON**. **Keep Running with Lid Closed** stays disabled, with the reason, until the app is Developer ID-signed and its helper is approved.

The bundle is signed ad hoc, which is enough to run it on the Mac that built it. To use it elsewhere it needs a Developer ID signature and notarization; see [App/README.md](App/README.md).

### Service and CLI only

```sh
swift build -c release
cp .build/release/caffeinate-meta .build/release/caffeinate-metad /usr/local/bin/
caffeinate-metad &          # or run it under launchd
```

## Use

```sh
caffeinate-meta status           # awake or not, and which agents are working
caffeinate-meta scan             # check detection without the service
caffeinate-meta doctor           # power, lid, thermal, config, service
caffeinate-meta hooks install    # connect Claude Code, Codex and Gemini CLI (backs up their settings first)
caffeinate-meta hooks remove     # undo it

caffeinate-meta hold build --ttl 2h --reason "long build"   # keep awake by hand (at most 4h)
caffeinate-meta release build

caffeinate-meta pause 2h         # let the Mac sleep normally for a while (at most 24h)
caffeinate-meta resume
```

Check what's holding the Mac awake at any time with `pmset -g assertions`. The service logs to stderr; the menu-bar app sends it to `~/Library/Logs/caffeinate-meta/service.log`.

## Configure

Optional `~/.config/caffeinate-meta/config.json`; every key is optional:

```json
{
  "busyCPUPercent": 1,
  "idleGraceSeconds": 90,
  "scanIntervalSeconds": 2,
  "extraAgents": [{ "id": "goose", "displayName": "Goose", "names": ["goose"] }],
  "includeBuiltInAgents": true,
  "wake": { "minimumBatteryPercent": 10 }
}
```

Set `includeBuiltInAgents` to `false` to watch only `extraAgents`.

## Closing the lid

Power assertions don't stop a lid-close sleep. The only setting that does, on battery, is system-wide and needs admin rights:

```sh
sudo pmset -a disablesleep 1   # while agents run
sudo pmset -a disablesleep 0   # once they finish
```

Unlike an assertion, this stays on if the process that set it crashes, which could leave a Mac running hot in a bag. Stage 2's privileged helper turns it on only while agents work and turns it back off on any failure: when it starts, when the service disconnects, and when a 2-minute lease isn't renewed. It's built, but runs only in a Developer ID-signed app. Until then, `scripts/lid-test.sh` shows what your Mac does with the lid closed in each mode.

## Battery tips

- Let the display sleep. Avoid `caffeinate -d`.
- Lower brightness and unplug external drives before closing the lid.

## Testing

```sh
swift test                 # unit tests: policy, leases, detection, protocol, menu states
scripts/e2e.sh [release]       # real service + CLI + hooks, checked against `pmset -g assertions`
scripts/e2e-app.sh [release]   # real menu-bar app: clicks its menu, crashes and restarts the service
scripts/package-dmg.sh         # drag-to-Applications disk image, checked after it's built
```

The end-to-end scripts use their own socket, config and log in a temp directory and their own fake agents, so they don't touch an installed service, your hooks or login items. They never run `sudo` or change `pmset` settings, and they check that every assertion is released and every process they started has exited. `e2e-app.sh` needs a logged-in GUI session and saves its menu drawings and report to `.context/e2e-app/`.

## Contributing

Start with [AGENTS.md](AGENTS.md): commands, layout and the rules for changing sleep behaviour. It's written for coding agents and works just as well for people.

## License

MIT
