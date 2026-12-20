#!/usr/bin/env bash
# End-to-end test of the menu-bar app: launches the real caffeinate-meta.app,
# drives its real status-item menu against the real service it starts, and
# checks the IOKit assertion with `pmset -g assertions`.
#
# Usage: scripts/e2e-app.sh [debug|release]   (default: debug; SKIP_BUILD=1 reuses the bundle)
#
# Needs a logged-in GUI session (the status item has to exist). Isolated and
# reversible like scripts/e2e.sh: its own socket, config and log in a temp
# directory, no built-in agents, a temporary HOME for agent hook settings,
# file-backed fakes for the login item and the lid-closed helper's registration,
# never sudo or pmset settings. Checks that the real agent settings are unchanged. Screenshots and the self-test report go to .context/e2e-app/.
set -euo pipefail

config="${1:-debug}"
case "$config" in debug|release) ;; *) echo "usage: $0 [debug|release]" >&2; exit 64 ;; esac
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
if [[ "${SKIP_BUILD:-}" == 1 ]]; then
  app="$root/.build/app/$config/caffeinate-meta.app"
else
  app="$(scripts/build-app.sh "$config" | tail -1)"
fi
menubar="$app/Contents/MacOS/caffeinate-meta-menubar"
daemon="$app/Contents/MacOS/caffeinate-metad"
cli="$app/Contents/MacOS/caffeinate-meta"
artifacts="$root/.context/e2e-app"

tmp="$(mktemp -d /tmp/cm-app.XXXXXX)"
export CAFFEINATE_META_SOCKET="$tmp/s.sock"
export CAFFEINATE_META_CONFIG="$tmp/config.json"
export CAFFEINATE_META_LOG="$tmp/service.log"
cat > "$CAFFEINATE_META_CONFIG" <<'EOF'
{ "includeBuiltInAgents": false, "scanIntervalSeconds": 0.5, "idleGraceSeconds": 2 }
EOF

# Agent settings and macOS registrations the self-test may click: all fakes.
fake_home="$tmp/home"
mkdir -p "$fake_home/.claude" "$fake_home/.gemini"
printf '{\n  "model": "opus"\n}\n' > "$fake_home/.claude/settings.json"
printf '// not plain JSON\n{}\n' > "$fake_home/.gemini/settings.json"
fake_login="$tmp/login-item"
fake_helper="$tmp/helper.json"
echo '{"teamID": "ABCDE12345", "status": "notRegistered"}' > "$fake_helper"

# Fingerprints of the real files nothing here may touch.
real_settings() {
  for f in "$HOME/.claude/settings.json" "$HOME/.codex/hooks.json" "$HOME/.gemini/settings.json"; do
    if [[ -e "$f" ]]; then printf '%s %s\n' "$(shasum -a 256 < "$f" | cut -c1-16)" "$f"; else echo "absent $f"; fi
  done
}
real_before="$(real_settings)"
# `env` execs the app, so $! is the app's own pid (a shell function would be a subshell).
isolated=(env HOME="$fake_home" CAFFEINATE_META_FAKE_LOGIN_ITEM="$fake_login" CAFFEINATE_META_FAKE_HELPER="$fake_helper")

pids=()   # everything this script started, directly or through the app
passed=0
failed=0
cleanup() {
  for pid in "${pids[@]:-}"; do [[ -n "$pid" ]] && kill -KILL "$pid" 2>/dev/null || true; done
  rm -rf "$tmp"
}
trap cleanup EXIT

pass() { passed=$((passed + 1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { failed=$((failed + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -f "$CAFFEINATE_META_LOG" ]] && sed 's/^/        log: /' "$CAFFEINATE_META_LOG" | tail -5; }
check() { local name="$1"; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }
section() { printf '\n%s\n' "$1"; }

alive() { kill -0 "$1" 2>/dev/null; }
dead() { ! alive "$1"; }
wait_until() {  # wait_until <seconds> <command...>
  local deadline=$((SECONDS + $1)); shift
  while ((SECONDS < deadline)); do "$@" && return 0; sleep 0.2; done
  "$@"
}
our_assertion() {
  pmset -g assertions | grep "pid $1(" | grep PreventUserIdleSystemSleep | grep -q "caffeinate-meta: coding agents are working"
}
no_assertion() { ! our_assertion "$1"; }
service_pid() { "$cli" status --json 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("servicePID", ""))'; }
service_up() { "$cli" status --json >/dev/null 2>&1; }
service_down() { ! service_up; }
sleep_disabled() { pmset -g | awk '/SleepDisabled/ { print $2 }'; }
children_named() { pgrep -P "$1" -x "$2" || true; }

sleep_disabled_before="$(sleep_disabled)"
echo "App:      $app ($config)"
echo "Scratch:  $tmp"
echo "SleepDisabled before: ${sleep_disabled_before:-unknown}"
check "bundle is signed and valid" codesign --verify --strict "$app"
check "bundle is a menu-bar-only app (LSUIElement)" bash -c '[[ "$(/usr/libexec/PlistBuddy -c "Print :LSUIElement" "$0/Contents/Info.plist")" == true ]]' "$app"

# ---------------------------------------------------------------------------
section "Self-test: drive the real menu, then quit from it"
rm -rf "$artifacts"; mkdir -p "$artifacts"
"${isolated[@]}" "$menubar" --self-test "$artifacts" 2>"$tmp/app.log" &
app_pid=$!; pids+=("$app_pid")
wait_until 120 dead "$app_pid" || true
if alive "$app_pid"; then
  fail "self-test finished within 120s"; kill -KILL "$app_pid" 2>/dev/null || true
fi
wait "$app_pid" 2>/dev/null || true
grep '^\[self-test\]' "$tmp/app.log" | sed 's/^/        /' | tail -3 || true
report="$artifacts/report.json"
check "self-test wrote its report" test -s "$report"
python3 -I - "$report" <<'EOF' || true
import json, sys
r = json.load(open(sys.argv[1]))
for s in r["steps"]:
    print(f"        {'ok  ' if s['passed'] else 'FAIL'} {s['name']}" + (f" — {s['detail']}" if s.get('detail') else ""))
EOF
check "every self-test step passed" python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(0 if r["passed"] and r["steps"] else 1)' "$report"
service_pids=$(python3 -I -c 'import json,sys; print(" ".join(str(p) for p in json.load(open(sys.argv[1]))["servicePIDs"]))' "$report" 2>/dev/null || true)
pids+=($service_pids)
check "the app started (and restarted) its own service: pids $service_pids" bash -c '[[ $(wc -w <<<"$0") -ge 2 ]]' "$service_pids"
for pid in $service_pids; do
  check "quit: service $pid has exited" wait_until 5 dead "$pid"
  check "quit: no assertion from $pid" no_assertion "$pid"
done
check "quit: the service removed its socket" wait_until 3 test ! -e "$CAFFEINATE_META_SOCKET"
check "quit: the service logged a clean stop" grep -q "stopped" "$CAFFEINATE_META_LOG"
cp "$CAFFEINATE_META_LOG" "$artifacts/service.log"
cp "$tmp/app.log" "$artifacts/app.log"

# ---------------------------------------------------------------------------
section "App crash: the service it started must not outlive it"
: > "$CAFFEINATE_META_LOG"
"${isolated[@]}" "$menubar" 2>>"$tmp/app.log" &
app_pid=$!; pids+=("$app_pid")
check "the app starts the service" wait_until 15 service_up
svc="$(service_pid)"; pids+=("$svc")
check "the service ($svc) is the app's child" bash -c '[[ "$(ps -o ppid= -p "$0" | tr -d " ")" == "$1" ]]' "$svc" "$app_pid"
"$cli" hold e2e-crash --ttl 1h --reason "app crash test" >/dev/null
check "a hold through the app's service takes the assertion" our_assertion "$svc"
pmset -g assertions | grep "pid $svc(" | sed 's/^ */        pmset: /'
kill -KILL "$app_pid"; wait "$app_pid" 2>/dev/null || true
check "after kill -9 of the app, its service exits within 3s" wait_until 3 dead "$svc"
check "the assertion went with it" no_assertion "$svc"
check "the service said why it stopped" grep -q "the app that started this service (pid $app_pid) exited; stopping" "$CAFFEINATE_META_LOG"
check "nothing answers on the socket" service_down

# ---------------------------------------------------------------------------
section "A service the app didn't start (brew services, a dev copy)"
: > "$CAFFEINATE_META_LOG"
"$daemon" 2>>"$CAFFEINATE_META_LOG" &
external=$!; pids+=("$external")
check "external service is up" wait_until 10 service_up
"${isolated[@]}" "$menubar" 2>>"$tmp/app.log" &
app_pid=$!; pids+=("$app_pid")
sleep 5
check "the app uses it instead of starting another" bash -c '[[ -z "$(pgrep -P "$0" -x caffeinate-metad)" && "$1" == "$2" ]]' "$app_pid" "$(service_pid)" "$external"
kill -TERM "$app_pid"; wait "$app_pid" 2>/dev/null || true
sleep 1
check "quitting the app leaves the external service running" alive "$external"
kill -TERM "$external"; wait "$external" 2>/dev/null || true
check "the external service stops cleanly" grep -q "stopped" "$CAFFEINATE_META_LOG"

# ---------------------------------------------------------------------------
section "Nothing left behind"
none_alive() { local p; for p in "$@"; do [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && return 1; done; return 0; }
check "none of the ${#pids[@]} processes this test started is running" none_alive "${pids[@]}"
check "no caffeinate-meta assertion left anywhere" bash -c '! pmset -g assertions | grep -q "caffeinate-meta: coding agents are working"'
check "the real Claude Code, Codex and Gemini settings are unchanged" bash -c '[[ "$0" == "$1" ]]' "$real_before" "$(real_settings)"
check "the temporary Claude settings are back to what they were" python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])) == {"model": "opus"} else 1)' "$fake_home/.claude/settings.json"
check "the Gemini file that isn't plain JSON was left alone" grep -q "not plain JSON" "$fake_home/.gemini/settings.json"
check "SleepDisabled is what it was at the start" bash -c '[[ "$(pmset -g | awk "/SleepDisabled/ { print \$2 }")" == "$0" ]]' "$sleep_disabled_before"

echo
echo "Screenshots and report: $artifacts"
ls "$artifacts" | sed 's/^/        /'
printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
