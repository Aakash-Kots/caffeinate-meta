# App

The menu-bar app bundle. The code is in [`Sources/CaffeinateMenuBar`](../Sources/CaffeinateMenuBar); this folder holds the bundle's resources.

```sh
scripts/build-app.sh            # release → .build/app/release/caffeinate-meta.app
scripts/build-app.sh debug      # debug   → .build/app/debug/caffeinate-meta.app
open .build/app/release/caffeinate-meta.app
```

The script builds the three products with SwiftPM, copies them and [`Resources/Info.plist`](Resources/Info.plist) into a bundle, and signs it ad hoc (`codesign -s -`). No Xcode project or XcodeGen needed.

```
caffeinate-meta.app/Contents
├── Info.plist                      LSUIElement: menu bar only, no Dock icon
├── MacOS/caffeinate-meta-menubar   the app
├── MacOS/caffeinate-metad          the service it starts
├── MacOS/caffeinate-meta           the CLI (for hooks)
└── Resources/Hooks/
```

## Running a dev copy next to an installed one

Point the app at its own socket, config and log:

```sh
CAFFEINATE_META_SOCKET=/tmp/cm-dev.sock \
CAFFEINATE_META_CONFIG=/tmp/cm-dev.json \
CAFFEINATE_META_LOG=/tmp/cm-dev.log \
  .build/app/debug/caffeinate-meta.app/Contents/MacOS/caffeinate-meta-menubar
```

`CAFFEINATE_META_DAEMON=/path/to/caffeinate-metad` makes it start a different service binary. Only one copy runs per bundle id, except in `--self-test` mode.

## Self-test

```sh
scripts/e2e-app.sh              # builds, runs the self-test, then checks quit and crash paths
```

`--self-test <dir>` drives the real menu against the real service and writes `report.json` plus drawings of the menu at each step to `<dir>`. See [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md#the-menu-bar-app).

## Not built yet

- **Privileged helper** for lid-closed mode (`SMAppService.daemon`, XPC, fail-safes). Needs a Developer ID; see [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md#stage-2-lid-closed-planned-not-built).
- **Distribution:** Developer ID signing, notarization, DMG, Homebrew cask. An ad-hoc signed app runs on the Mac that built it; elsewhere Gatekeeper blocks it.
