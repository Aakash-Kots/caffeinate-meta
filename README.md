# caffeinate-meta

`caffeinate` for every coding agent on your Mac at once.

Start Claude Code, Codex, Gemini CLI or any other agent, in any app, and walk away. The Mac stays awake while an agent is **working** and goes back to sleeping normally once the last one finishes. Agents that are open but waiting for you don't count. Nothing keeps the screen on, so battery use stays low.

> **Status:** early. Stage 1 (lid open, any app) works from source. Keeping the Mac running with the lid closed is planned; see [docs/ROADMAP.md](docs/ROADMAP.md).

## Why

Agents run for minutes or hours. macOS sleeps when the Mac sits idle, which pauses every agent mid-task. Running `caffeinate` by hand for each one is easy to forget. Leaving it on all the time drains the battery long after the work is done. Some apps (Conductor, for one) can keep the Mac awake for their own agents, but not for agents in other apps.

## How it works

1. A small background service watches for agent processes (`claude`, `codex`, `gemini`, `opencode`, `cursor-agent`, `aider`, `amp`, plus any you add), whatever app started them.
2. It measures CPU use across each agent and its child processes. An agent counts as working while it, or a tool it's running, uses CPU, and for 90 seconds after.
3. Agents with hooks (Claude Code today) can say exactly when they start and stop. See [Hooks/](Hooks/).
4. While anything is working, the service holds one `PreventUserIdleSystemSleep` assertion, the same as `caffeinate -i`. The display can still sleep.
5. When the last agent finishes, or the battery drops to 10%, or the Mac gets critically hot, it lets go and the Mac sleeps on its normal schedule.

More detail in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Install

Homebrew is coming with the first release. For now, from source (needs Xcode 16 or later):

```sh
git clone https://github.com/Aakash-Kots/caffeinate-meta && cd caffeinate-meta
swift build -c release
cp .build/release/caffeinate-meta .build/release/caffeinate-metad /usr/local/bin/
caffeinate-metad &          # or run it under launchd
```

## Use

```sh
caffeinate-meta status           # awake or not, and which agents are working
caffeinate-meta scan             # check detection without the service
caffeinate-meta doctor           # power, lid, thermal, config, service

caffeinate-meta hold build --ttl 2h --reason "long build"   # keep awake by hand
caffeinate-meta release build
```

Check what's holding the Mac awake at any time with `pmset -g assertions`.

## Configure

Optional `~/.config/caffeinate-meta/config.json`; every key is optional:

```json
{
  "busyCPUPercent": 1,
  "idleGraceSeconds": 90,
  "scanIntervalSeconds": 2,
  "extraAgents": [{ "id": "goose", "displayName": "Goose", "names": ["goose"] }],
  "wake": { "minimumBatteryPercent": 10 }
}
```

## Closing the lid

Power assertions don't stop a lid-close sleep. The only setting that does, on battery, is system-wide and needs admin rights:

```sh
sudo pmset -a disablesleep 1   # while agents run
sudo pmset -a disablesleep 0   # once they finish
```

Unlike an assertion, this stays on if the process that set it crashes, which could leave a Mac running hot in a bag. Stage 2 adds a privileged helper that turns it on only while agents work and turns it back off on any failure. Until then, `scripts/lid-test.sh` shows what your Mac does with the lid closed in each mode.

## Battery tips

- Let the display sleep. Avoid `caffeinate -d`.
- Lower brightness and unplug external drives before closing the lid.

## Contributing

Start with [AGENTS.md](AGENTS.md): commands, layout and the rules for changing sleep behaviour. It's written for coding agents and works just as well for people.

## License

MIT
