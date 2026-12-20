#!/usr/bin/env bash
# Builds caffeinate-meta.app: the menu-bar app with the service and CLI inside.
#
# Usage: scripts/build-app.sh [debug|release]      (default: release)
#
# Output: .build/app/<config>/caffeinate-meta.app, signed ad hoc (codesign -s -),
# which is enough to run it on this Mac. Distributing it needs a Developer ID
# signature and notarization; see App/README.md.
#
# SIGN_IDENTITY="Developer ID Application: … (TEAMID)" signs with that identity and
# the hardened runtime instead. Only a Developer ID build can use the lid-closed
# helper: the helper and the app check each other's team before talking.
set -euo pipefail

config="${1:-release}"
case "$config" in debug|release) ;; *) echo "usage: $0 [debug|release]" >&2; exit 64 ;; esac

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

swift build -c "$config" --product caffeinate-meta-menubar
swift build -c "$config" --product caffeinate-metad
swift build -c "$config" --product caffeinate-meta
swift build -c "$config" --product caffeinate-meta-helper
bin="$(swift build -c "$config" --show-bin-path)"

app="$root/.build/app/$config/caffeinate-meta.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Library/LaunchDaemons"
cp App/Resources/Info.plist "$app/Contents/Info.plist"
for binary in caffeinate-meta-menubar caffeinate-metad caffeinate-meta caffeinate-meta-helper; do
  cp "$bin/$binary" "$app/Contents/MacOS/$binary"
done
# Release: drop debug symbols. They hold this machine's build paths and help nobody
# running the app (crash reports still symbolicate function names).
if [[ "$config" == release ]]; then
  for binary in "$app"/Contents/MacOS/*; do strip -S -x "$binary"; done
fi
# launchd job for the lid-closed helper. Registered only when the user picks
# "Set Up Lid-Closed Mode…" in a Developer ID build (SMAppService.daemon).
cp App/Resources/LaunchDaemons/*.plist "$app/Contents/Library/LaunchDaemons/"
cp -R Hooks "$app/Contents/Resources/Hooks"
plutil -lint -s "$app/Contents/Info.plist" "$app"/Contents/Library/LaunchDaemons/*.plist

# Sign inside-out: each executable with its own identifier (the helper's client
# rule names the app and the service), then the bundle.
identity="${SIGN_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then
  sign=(codesign --force --sign - --timestamp=none)
else
  sign=(codesign --force --sign "$identity" --options runtime --timestamp)
fi
id="io.github.aakash-kots.caffeinate-meta"
"${sign[@]}" --identifier "$id.service" "$app/Contents/MacOS/caffeinate-metad"
"${sign[@]}" --identifier "$id.cli" "$app/Contents/MacOS/caffeinate-meta"
"${sign[@]}" --identifier "$id.helper" "$app/Contents/MacOS/caffeinate-meta-helper"
"${sign[@]}" "$app"
codesign --verify --strict --deep "$app"

echo "$app"
