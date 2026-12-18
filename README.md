# caffeinate-meta

`caffeinate` for every coding agent on your Mac at once.

Start Claude Code, Codex, Conductor or any other agent, close the lid and walk away. The Mac stays awake while any agent is still working and goes back to sleeping normally once the last one finishes. Nothing keeps the screen on, so battery use stays low.

## Why

Agents run for minutes or hours. macOS sleeps when the lid closes or the machine sits idle, which pauses every agent mid-task. Running `caffeinate` by hand for each one is easy to forget. Leaving it on all the time drains the battery long after the work is done.

caffeinate-meta holds one wake lock for as long as any agent is running and releases it when the last one exits.

## How it works

1. It watches for agent processes (`claude`, `codex` and anything else you list).
2. While at least one is running it holds a single `caffeinate -i` assertion. The system stays awake but the display is allowed to sleep, which is where most of the power goes.
3. When the last agent exits it releases the assertion, and the Mac sleeps on its normal schedule.

## Closing the lid on battery

`caffeinate` alone does not stop a lid-close sleep on battery. `caffeinate -s` only works on AC power. To keep agents running with the lid shut on battery, sleep has to be turned off at the system level while they work:

```sh
sudo pmset -a disablesleep 1   # while agents run
sudo pmset -a disablesleep 0   # once they finish
```

caffeinate-meta turns this on when the first agent starts and back off when the last one exits. That way your Mac is never stuck awake in a bag after the work is done.

## Doing it by hand today

Keep the Mac awake until a given process exits:

```sh
caffeinate -i -w <pid>
```

Keep it awake while a command runs:

```sh
caffeinate -i claude
```

## Battery tips

- Let the display sleep. Avoid `caffeinate -d`.
- Lower brightness and unplug external drives before closing the lid.
- Check what is holding the Mac awake with `pmset -g assertions`.

## License

MIT
