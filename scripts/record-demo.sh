#!/usr/bin/env bash
# Records the real menu-bar app working, as an H.264 MP4 with no audio.
#
# Usage: scripts/record-demo.sh [debug|release] [output.mp4]
#        (default: release, .context/recordings/menu-bar.mp4; SKIP_BUILD=1 reuses the bundle)
#
# The app records itself (`--record-demo`): frames come from its own status-item
# and menu windows, so this needs no Screen Recording permission and captures
# nothing else on screen. Isolated like scripts/e2e-app.sh: temporary socket,
# config, log and HOME, a stand-in agent, fakes for the login item and helper,
# never sudo or pmset settings. Needs ffmpeg (with libx264) and a GUI session.
set -euo pipefail

config="${1:-release}"
case "$config" in debug|release) ;; *) echo "usage: $0 [debug|release] [output.mp4]" >&2; exit 64 ;; esac
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
out="${2:-$root/.context/recordings/menu-bar.mp4}"
command -v ffmpeg >/dev/null || { echo "needs ffmpeg (brew install ffmpeg)" >&2; exit 69; }
if [[ "${SKIP_BUILD:-}" == 1 ]]; then
  app="$root/.build/app/$config/caffeinate-meta.app"
else
  app="$(scripts/build-app.sh "$config" | tail -1)"
fi

tmp="$(mktemp -d /tmp/cm-rec.XXXXXX)"
app_pid=""
cleanup() {
  [[ -n "$app_pid" ]] && kill -KILL "$app_pid" 2>/dev/null || true
  pkill -f "$tmp/cm-demo-agent" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

export CAFFEINATE_META_SOCKET="$tmp/s.sock"
export CAFFEINATE_META_CONFIG="$tmp/config.json"
export CAFFEINATE_META_LOG="$tmp/service.log"
cat > "$CAFFEINATE_META_CONFIG" <<'EOF'
{
  "includeBuiltInAgents": false,
  "scanIntervalSeconds": 0.5,
  "idleGraceSeconds": 2,
  "busyCPUPercent": 5,
  "extraAgents": [ { "id": "demo-agent", "displayName": "Demo agent", "names": ["cm-demo-agent"] } ]
}
EOF
mkdir -p "$tmp/home" "$tmp/frames"
cc -O0 -o "$tmp/cm-demo-agent" scripts/fixtures/fake-agent.c

env HOME="$tmp/home" \
  CAFFEINATE_META_FAKE_LOGIN_ITEM="$tmp/login-item" \
  CAFFEINATE_META_FAKE_HELPER="$tmp/helper.json" \
  CAFFEINATE_META_DEMO_AGENT="$tmp/cm-demo-agent" \
  "$app/Contents/MacOS/caffeinate-meta-menubar" --record-demo "$tmp/frames" &
app_pid=$!
for _ in $(seq 1 300); do kill -0 "$app_pid" 2>/dev/null || break; sleep 0.5; done
if kill -0 "$app_pid" 2>/dev/null; then echo "the app didn't finish in 150s" >&2; exit 1; fi
wait "$app_pid" || true
app_pid=""

# Each frame lasts until the next one was captured, so the video plays in real time.
python3 - "$tmp/frames" <<'PY' || { echo "recording had problems; see above" >&2; exit 1; }
import json, os, sys
folder = sys.argv[1]
r = json.load(open(os.path.join(folder, "recording.json")))
print("\n".join(r["events"]))
print(f'{r["frames"]} frames over {r["frameTimes"][-1]:.1f}s; problems: {r["failures"] or "none"}')
if r["failures"] or r["frames"] < 50:
    sys.exit(1)
times = r["frameTimes"]
with open(os.path.join(folder, "frames.ffconcat"), "w") as f:
    f.write("ffconcat version 1.0\n")
    for i, t in enumerate(times):
        nxt = times[i + 1] if i + 1 < len(times) else t + 1.5
        f.write(f"file frame-{i + 1:05d}.png\nduration {nxt - t:.3f}\n")
    f.write(f"file frame-{len(times):05d}.png\n")
PY

mkdir -p "$(dirname "$out")"
ffmpeg -loglevel error -y -f concat -i "$tmp/frames/frames.ffconcat" -vf "fps=30" \
  -c:v libx264 -preset slow -crf 18 -pix_fmt yuv420p -an -movflags +faststart "$out"

# Nothing left behind: no service, no stand-in agent, no assertion from either.
sleep 1
if pgrep -f "$tmp/" >/dev/null || pmset -g assertions | grep -q "caffeinate-meta: coding agents are working"; then
  echo "something was left running" >&2; exit 1
fi
echo "$out"
