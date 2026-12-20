#!/usr/bin/env bash
# Packages caffeinate-meta.app into a drag-to-install disk image and checks it.
#
# Usage: scripts/package-dmg.sh            (SKIP_BUILD=1 reuses .build/app/release)
#
# Output: .build/dist/caffeinate-meta-<version>.dmg with the app, an Applications
# shortcut and a short README. Then it verifies the image: checksum, mounts it
# read-only (hidden from Finder, at a temporary mount point), checks the app's
# signature and contents, scans every file for things that must never ship
# (keys, tokens, .env files, git or Conductor folders), and unmounts it.
#
# Signed ad hoc unless SIGN_IDENTITY is set (see scripts/build-app.sh). An ad hoc
# image is for this Mac and machines you copy it to yourself; sharing it widely
# needs a Developer ID signature and notarization (App/README.md).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
if [[ "${SKIP_BUILD:-}" == 1 ]]; then
  app="$root/.build/app/release/caffeinate-meta.app"
else
  app="$(scripts/build-app.sh release | tail -1)"
fi
version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")"
dist="$root/.build/dist"
dmg="$dist/caffeinate-meta-$version.dmg"
tmp="$(mktemp -d /tmp/cm-dmg.XXXXXX)"
mount="$tmp/mount"
mounted=""
cleanup() {
  [[ -n "$mounted" ]] && hdiutil detach -quiet "$mount" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

failed=0
pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { failed=$((failed + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check() { local name="$1"; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }

# --- Build the image -----------------------------------------------------------
stage="$tmp/stage"
mkdir -p "$stage" "$dist"
ditto "$app" "$stage/caffeinate-meta.app"
ln -s /Applications "$stage/Applications"
signature="$(codesign -dv "$app" 2>&1 | awk -F= '/^Signature=/ { print $2 }')"
cat > "$stage/README.txt" <<EOF
caffeinate-meta $version

Keeps your Mac awake while coding agents (Claude Code, Codex, Gemini CLI, ...)
are working, and lets it sleep when they're done.

Install: drag caffeinate-meta.app onto Applications, then open it. A cup
appears in the menu bar. Use "Agent Hooks" in its menu to connect your agents,
and "Start at Login" to keep it running.

This copy is signed ${signature:-ad hoc}. If macOS says it can't check the app
for malicious software, Control-click it in Applications, choose Open, then
Open again. The command-line tool is inside the app at
caffeinate-meta.app/Contents/MacOS/caffeinate-meta.

More: https://github.com/Aakash-Kots/caffeinate-meta
EOF
rm -f "$dmg"
hdiutil create -quiet -volname "caffeinate-meta $version" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$dmg"
echo "Image: $dmg"

# --- Check it -------------------------------------------------------------------
check "checksum verifies" hdiutil verify -quiet "$dmg"
mkdir -p "$mount"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$dmg"
mounted=1
check "contains the app, an Applications link and a README" bash -c '
  [[ -d "$0/caffeinate-meta.app" && -L "$0/Applications" && "$(readlink "$0/Applications")" == /Applications && -f "$0/README.txt" ]]' "$mount"
check "nothing else at the top level" bash -c '[[ "$(ls -A "$0" | grep -v "^\.fseventsd$" | LC_ALL=C sort | tr "\n" " ")" == "Applications README.txt caffeinate-meta.app " ]]' "$mount"
mapp="$mount/caffeinate-meta.app"
check "the app's signature is intact (codesign --verify --strict --deep)" codesign --verify --strict --deep "$mapp"
for binary in caffeinate-meta-menubar caffeinate-metad caffeinate-meta caffeinate-meta-helper; do
  check "has Contents/MacOS/$binary (arm64 executable)" bash -c '[[ -x "$0" ]] && file "$0" | grep -q "Mach-O.*executable.*arm64"' "$mapp/Contents/MacOS/$binary"
done
check "has the helper's launchd plist" plutil -lint -s "$mapp/Contents/Library/LaunchDaemons/io.github.aakash-kots.caffeinate-meta.helper.plist"
check "has the hook snippets" test -f "$mapp/Contents/Resources/Hooks/README.md"
check "the bundled CLI runs" bash -c '[[ "$("$0" --version)" == "$1" ]]' "$mapp/Contents/MacOS/caffeinate-meta" "$version"
check "no debug builds inside (release only)" bash -c '[[ "$("$0" --check | awk "/^build:/ { print \$2 }")" == release ]]' "$mapp/Contents/MacOS/caffeinate-meta-helper"

# Nothing private may ship: no secrets folders or files, no key or token
# material anywhere (binaries included), no build-machine home paths.
forbidden="$(find "$mount" \( -name '.env*' -o -name '.git' -o -name '.context' -o -name '*.pem' -o -name '*.p12' \
  -o -name '*.key' -o -name 'id_rsa*' -o -name 'id_ed25519*' -o -name 'credentials*' -o -name '*.mobileprovision' \
  -o -name '.DS_Store' -o -name '*.swiftmodule' -o -name '*.dSYM' \) -print 2>/dev/null || true)"
check "no secret, git, Conductor, debug-symbol or Finder files" bash -c '[[ -z "$0" ]] || { echo "$0" | sed "s/^/        /"; false; }' "$forbidden"
patterns='-----BEGIN [A-Z ]*PRIVATE KEY-----|sk-ant-[A-Za-z0-9_-]{8}|ghp_[A-Za-z0-9]{20}|github_pat_[A-Za-z0-9_]{20}|AKIA[0-9A-Z]{16}|xox[abpr]-[A-Za-z0-9-]{10}|AIza[0-9A-Za-z_-]{30}'
hits="$(grep -rlaE -- "$patterns" "$mount" 2>/dev/null || true)"
check "no private keys or API tokens in any file" bash -c '[[ -z "$0" ]] || { echo "$0" | sed "s/^/        /"; false; }' "$hits"
home_hits="$(grep -rlaF -- "$HOME/" "$mount" 2>/dev/null || true)"
check "no paths from this Mac's home folder baked in" bash -c '[[ -z "$0" ]] || { echo "$0" | sed "s/^/        /"; false; }' "$home_hits"

hdiutil detach -quiet "$mount"; mounted=""
check "unmounted cleanly" bash -c '! mount | grep -q "$0"' "$mount"

size="$(du -h "$dmg" | cut -f1 | tr -d ' ')"
echo
echo "$dmg"
echo "  size $size · sha256 $(shasum -a 256 "$dmg" | cut -d' ' -f1)"
((failed == 0))
