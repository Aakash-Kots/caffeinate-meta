#!/usr/bin/env bash
# Builds caffeinate-meta.app: the menu-bar app with the service and CLI inside.
#
# Usage: scripts/build-app.sh [debug|release]      (default: release)
#
# Output: .build/app/<config>/caffeinate-meta.app, signed ad hoc (codesign -s -),
# which is enough to run it on this Mac. Distributing it needs a Developer ID
# signature and notarization; see App/README.md.
set -euo pipefail

config="${1:-release}"
case "$config" in debug|release) ;; *) echo "usage: $0 [debug|release]" >&2; exit 64 ;; esac

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

swift build -c "$config" --product caffeinate-meta-menubar
swift build -c "$config" --product caffeinate-metad
swift build -c "$config" --product caffeinate-meta
bin="$(swift build -c "$config" --show-bin-path)"

app="$root/.build/app/$config/caffeinate-meta.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp App/Resources/Info.plist "$app/Contents/Info.plist"
for binary in caffeinate-meta-menubar caffeinate-metad caffeinate-meta; do
  cp "$bin/$binary" "$app/Contents/MacOS/$binary"
done
cp -R Hooks "$app/Contents/Resources/Hooks"

# Sign the helpers first, then the bundle (inside-out). Ad hoc: no identity needed.
codesign --force --sign - --timestamp=none "$app/Contents/MacOS/caffeinate-metad"
codesign --force --sign - --timestamp=none "$app/Contents/MacOS/caffeinate-meta"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"

echo "$app"
