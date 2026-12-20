# App

The menu-bar app bundle. The code is in [`Sources/CaffeinateMenuBar`](../Sources/CaffeinateMenuBar); this folder holds the bundle's resources.

```sh
scripts/build-app.sh            # release → .build/app/release/caffeinate-meta.app
scripts/build-app.sh debug      # debug   → .build/app/debug/caffeinate-meta.app
open .build/app/release/caffeinate-meta.app
```

The script builds the four products with SwiftPM, copies them and [`Resources/Info.plist`](Resources/Info.plist) into a bundle, and signs it ad hoc (`codesign -s -`). Release builds strip debug symbols, so no build paths end up in the binaries. No Xcode project or XcodeGen needed.

```
caffeinate-meta.app/Contents
├── Info.plist                      LSUIElement: menu bar only, no Dock icon
├── MacOS/caffeinate-meta-menubar   the app
├── MacOS/caffeinate-metad          the service it starts
├── MacOS/caffeinate-meta           the CLI (for hooks)
├── MacOS/caffeinate-meta-helper    the lid-closed helper (runs only when Developer ID-signed)
├── Library/LaunchDaemons/io.github.aakash-kots.caffeinate-meta.helper.plist
└── Resources/Hooks/
```

To sign for distribution, set `SIGN_IDENTITY` to a Developer ID Application identity. That adds the hardened runtime and a secure timestamp. Notarize the result before shipping it:

```sh
SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" scripts/build-app.sh
```

## Disk image

```sh
scripts/package-dmg.sh          # → .build/dist/caffeinate-meta-<version>.dmg
```

A drag-to-Applications disk image with the app, an Applications link and a short README. The script mounts it read-only and checks it: the contents, the signature, every binary's architecture, the CLI's version, that the helper is a release build, and that it contains no keys, tokens, `.env` files or home-folder paths. Signed ad hoc it opens on the Mac that built it; on another Mac, Gatekeeper blocks it until it's signed and notarized.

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

`--self-test <dir>` drives the real menu against the real service and writes `report.json` plus drawings of the menu at each step to `<dir>`. Start at Login and the lid-closed helper's registration are file-backed fakes there (`CAFFEINATE_META_FAKE_LOGIN_ITEM`, `CAFFEINATE_META_FAKE_HELPER`), and agent hook settings are only edited when `HOME` is a temporary folder. See [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md#the-menu-bar-app).

## Recordings

```sh
scripts/record-demo.sh                  # the menu bar → .context/recordings/menu-bar.mp4
scripts/record-terminal.py              # a shell session → .context/recordings/terminal.mp4 (+ .cast)
```

Both run against an isolated service and need ffmpeg. The app records its own windows, so no Screen Recording permission is needed.

## Needs a Developer ID

- **Lid-closed mode:** the helper is built and bundled, but `SMAppService.daemon` and its XPC signature check need a Developer ID-signed app. Until then the menu item is disabled and says why. See [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md#stage-2-lid-closed-built-needs-a-developer-id-to-run).
- **Distribution:** notarization and a Homebrew cask. An ad-hoc signed app runs on the Mac that built it; elsewhere Gatekeeper blocks it.
