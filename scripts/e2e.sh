#!/usr/bin/env bash
# End-to-end test of the service, CLI and hooks, using the real binaries, the
# real IOKit assertion and `pmset -g assertions` to check it.
#
# Usage: scripts/e2e.sh [debug|release]   (default: debug; builds first unless SKIP_BUILD=1)
#
# Isolated and reversible:
# - its own socket, config and log in a temp directory (never the user's service,
#   config, hooks or login items);
# - its own fake agents (scripts/fixtures/fake-agent.c); the config turns off the
#   built-in agents so real claude/codex sessions on this Mac don't count;
# - it only ever holds a PreventUserIdleSystemSleep assertion, which macOS drops
#   when the process exits. It never runs sudo or changes pmset settings, and it
#   checks that SleepDisabled is the same at the end as at the start.
set -euo pipefail

config="${1:-debug}"
case "$config" in debug|release) ;; *) echo "usage: $0 [debug|release]" >&2; exit 64 ;; esac
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
[[ "${SKIP_BUILD:-}" == 1 ]] || swift build -c "$config" >/dev/null
bin="$(swift build -c "$config" --show-bin-path)"
cli="$bin/caffeinate-meta"
daemon="$bin/caffeinate-metad"

tmp="$(mktemp -d /tmp/cm-e2e.XXXXXX)"
export CAFFEINATE_META_SOCKET="$tmp/s.sock"
export CAFFEINATE_META_CONFIG="$tmp/config.json"
log="$tmp/service.log"
daemon_pid=""
fixtures=()
daemons=()
passed=0
failed=0

cleanup() {
  [[ -n "$daemon_pid" ]] && kill "$daemon_pid" 2>/dev/null || true
  for pid in "${fixtures[@]:-}"; do [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

pass() { passed=$((passed + 1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { failed=$((failed + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -f "$log" ]] && sed 's/^/        log: /' "$log" | tail -5; }
check() { local name="$1"; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }
section() { printf '\n%s\n' "$1"; }

write_config() {  # extra JSON for the "wake" object
  cat > "$CAFFEINATE_META_CONFIG" <<EOF
{
  "includeBuiltInAgents": false,
  "scanIntervalSeconds": 0.5,
  "idleGraceSeconds": 2,
  "busyCPUPercent": 5,
  "extraAgents": [
    { "id": "e2e-busy", "displayName": "E2E busy agent", "names": ["cm-e2e-busy"] },
    { "id": "e2e-idle", "displayName": "E2E idle agent", "names": ["cm-e2e-idle"] }
  ],
  "wake": { ${1:-} }
}
EOF
}

# Evaluates a Python expression against `caffeinate-meta status --json` (as `s`).
status_is() {
  local json
  json="$("$cli" status --json 2>/dev/null)" || return 1
  python3 -I -c 'import json,sys; s=json.loads(sys.argv[1]); sys.exit(0 if eval(sys.argv[2]) else 1)' "$json" "$1" 2>/dev/null
}
status_value() {
  python3 -I -c 'import json,sys; s=json.loads(sys.argv[1]); print(eval(sys.argv[2]))' "$("$cli" status --json)" "$1"
}
wait_for() {  # wait_for <seconds> <python expr>
  local deadline=$((SECONDS + $1))
  while ((SECONDS < deadline)); do status_is "$2" && return 0; sleep 0.2; done
  status_is "$2"
}

our_assertion() {  # our_assertion <pid>: is that pid holding our assertion?
  pmset -g assertions | grep "pid $1(" | grep PreventUserIdleSystemSleep | grep -q "caffeinate-meta: coding agents are working"
}
no_assertion() { ! our_assertion "$1"; }
sleep_disabled() { pmset -g | awk '/SleepDisabled/ { print $2 }'; }

start_daemon() {
  "$daemon" >>"$log" 2>&1 &
  daemon_pid=$!
  daemons+=("$daemon_pid")
  local deadline=$((SECONDS + 10))
  while ((SECONDS < deadline)); do status_is 'True' && return 0; sleep 0.1; done
  return 1
}
stop_daemon() {
  kill -TERM "$daemon_pid" 2>/dev/null || true
  wait "$daemon_pid" 2>/dev/null || true
  daemon_pid=""
}

fixture_pid=""
start_fixture() {  # start_fixture <name> <mode>; sets fixture_pid
  "$tmp/$1" "$2" 120 >/dev/null 2>&1 &
  fixture_pid=$!
  fixtures+=("$fixture_pid")
}

cc -O0 -o "$tmp/cm-e2e-busy" scripts/fixtures/fake-agent.c
cp "$tmp/cm-e2e-busy" "$tmp/cm-e2e-idle"
sleep_disabled_before="$(sleep_disabled)"
echo "Binaries: $bin ($config)"
echo "Scratch:  $tmp"
echo "SleepDisabled before: ${sleep_disabled_before:-unknown}"

# ---------------------------------------------------------------------------
section "Without a service"
echo '{ not json' > "$CAFFEINATE_META_CONFIG"
set +e; "$daemon" >"$tmp/bad.log" 2>&1; code=$?; set -e
check "a broken config stops the service with EX_CONFIG (78)" test "$code" = 78

write_config
set +e; out="$("$cli" status 2>&1)"; code=$?; set -e
check "status explains the service isn't running and exits 1" bash -c '[[ "$0" == 1 && "$1" == *"Can'"'"'t reach the service"* ]]' "$code" "$out"

start=$(python3 -I -c 'import time; print(time.time())')
out="$(echo '{"session_id":"e2e","hook_event_name":"UserPromptSubmit"}' | "$cli" hook claude)"; code=$?
elapsed=$(python3 -I -c "import time; print(time.time() - $start)")
check "hook with no service: exit 0, no output, under 1.5s (${elapsed%.*}s)" bash -c '[[ "$0" == 0 && -z "$1" ]] && python3 -I -c "import sys; sys.exit(0 if float(sys.argv[1]) < 1.5 else 1)" "$2"' "$code" "$out" "$elapsed"

# ---------------------------------------------------------------------------
section "Service start"
check "service starts and answers on the socket" start_daemon
check "status reports the service's own pid" status_is "s['servicePID'] == $daemon_pid"
check "nothing working: normal sleep, no assertion" status_is "not s['assertionHeld'] and s['decision']['reason'] == 'no agents working'"
check "pmset: no assertion from the service" no_assertion "$daemon_pid"
check "socket is private (0600)" bash -c '[[ "$(stat -f %Lp "$0")" == 600 ]]' "$CAFFEINATE_META_SOCKET"
set +e; "$daemon" >"$tmp/second.log" 2>&1; code=$?; set -e
check "a second service refuses to start" bash -c '[[ "$0" == 1 ]] && grep -q "already listening" "$1"' "$code" "$tmp/second.log"

# ---------------------------------------------------------------------------
section "Process detection"
start_fixture cm-e2e-idle idle; idle_pid=$fixture_pid
check "an open but idle agent is detected and counts as idle" wait_for 5 "any(a['agent'] == 'e2e-idle' and a['pid'] == $idle_pid and not a['isBusy'] and a.get('cpuPercent') is not None for a in s['agents'])"
check "an idle agent doesn't keep the Mac awake" status_is "not s['assertionHeld']"
check "pmset: still no assertion" no_assertion "$daemon_pid"

start_fixture cm-e2e-busy busy; busy_pid=$fixture_pid
check "a busy agent is detected as working" wait_for 5 "any(a['agent'] == 'e2e-busy' and a['isBusy'] for a in s['agents'])"
check "a working agent takes the assertion" wait_for 3 "s['assertionHeld'] and s['decision']['preventIdleSleep']"
check "pmset: the service holds PreventUserIdleSystemSleep" our_assertion "$daemon_pid"
pmset -g assertions | grep "pid $daemon_pid(" | sed 's/^ */        pmset: /'
scan="$("$cli" scan --interval 1)"
check "scan (no service) sees the busy agent as working" bash -c '[[ "$0" == *"e2e-busy"*"working"* ]]' "$scan"

kill "$busy_pid"; wait "$busy_pid" 2>/dev/null || true
check "the assertion is released after the idle grace period" wait_for 8 "not s['assertionHeld']"
check "pmset: assertion gone" no_assertion "$daemon_pid"
kill "$idle_pid"; wait "$idle_pid" 2>/dev/null || true
check "exited agents drop out of status" wait_for 5 "not s['agents']"

# ---------------------------------------------------------------------------
section "Holds (CLI)"
"$cli" hold e2e-build --ttl 2h --reason "long build" >/dev/null
check "hold takes the assertion" status_is "s['assertionHeld'] and s['leases'][0]['id'] == 'e2e-build' and s['leases'][0]['reason'] == 'long build'"
check "pmset: assertion held for the lease" our_assertion "$daemon_pid"
"$cli" release e2e-build >/dev/null
check "release lets go" status_is "not s['assertionHeld'] and not s['leases']"
check "pmset: assertion released" no_assertion "$daemon_pid"

"$cli" hold e2e-short --ttl 2s >/dev/null
check "a short hold is active" status_is "s['assertionHeld']"
check "it expires on its own" wait_for 6 "not s['assertionHeld'] and not s['leases']"
check "the log records the expiry" grep -q "lease expired: e2e-short" "$log"
check "pmset: assertion released after expiry" no_assertion "$daemon_pid"

"$cli" hold e2e-forever --ttl 24h >/dev/null
check "a hold can't last longer than 4h" status_is "abs(__import__('datetime').datetime.fromisoformat(s['leases'][0]['expiresAt'].replace('Z', '+00:00')).timestamp() - __import__('time').time() - 4 * 3600) < 60"
"$cli" release e2e-forever >/dev/null

set +e; out="$("$cli" hold x --ttl soon 2>&1)"; code=$?; set -e
check "a bad --ttl is rejected" bash -c '[[ "$0" != 0 && "$1" == *"can'"'"'t read --ttl"* ]]' "$code" "$out"

# ---------------------------------------------------------------------------
section "Claude Code hooks"
out="$(echo '{"session_id":"e2e-session","hook_event_name":"UserPromptSubmit"}' | "$cli" hook claude)"
check "UserPromptSubmit holds claude:<session> and prints nothing" bash -c '[[ -z "$0" ]]' "$out"
check "the session hold keeps the Mac awake" status_is "s['assertionHeld'] and [l['id'] for l in s['leases']] == ['claude:e2e-session']"
echo '{"session_id":"e2e-session","hook_event_name":"PostToolUse","tool_name":"Bash"}' | "$cli" hook claude
check "PostToolUse renews it" status_is "len(s['leases']) == 1"
out="$(echo '{"session_id":"e2e-session","hook_event_name":"Stop"}' | "$cli" hook claude)"
check "Stop releases it, silently" bash -c '[[ -z "$0" ]]' "$out"
check "nothing held after Stop" status_is "not s['assertionHeld'] and not s['leases']"
set +e; out="$(echo 'garbage' | "$cli" hook claude)"; code=$?; set -e
check "a malformed hook payload is ignored (exit 0, no output)" bash -c '[[ "$0" == 0 && -z "$1" ]]' "$code" "$out"

# ---------------------------------------------------------------------------
section "Pause and resume"
"$cli" hold e2e-pause --ttl 1h >/dev/null
out="$("$cli" pause 30m)"
check "pause lets the Mac sleep even with a hold" status_is "s['pausedUntil'] is not None and not s['assertionHeld'] and s['decision']['reason'].startswith('paused')"
check "pmset: assertion released while paused" no_assertion "$daemon_pid"
check "status says paused" bash -c '[[ "$("$0" status)" == Paused* ]]' "$cli"
"$cli" resume >/dev/null
check "resume brings the hold back" status_is "s.get('pausedUntil') is None and s['assertionHeld']"
check "pmset: assertion back after resume" our_assertion "$daemon_pid"
"$cli" pause 1s >/dev/null
check "a pause ends on its own" wait_for 5 "s.get('pausedUntil') is None and s['assertionHeld']"
"$cli" release e2e-pause >/dev/null

# ---------------------------------------------------------------------------
section "Protocol robustness"
reply="$(printf 'not json\n' | nc -U "$CAFFEINATE_META_SOCKET")"
check "malformed request gets an error reply" bash -c '[[ "$0" == *"\"ok\":false"* ]]' "$reply"
reply="$(printf '{"command":"hold"}\n' | nc -U "$CAFFEINATE_META_SOCKET")"
check "hold without an id is rejected" bash -c '[[ "$0" == *"hold needs an id"* ]]' "$reply"
reply="$(printf '{"command":"hold","id":"raw","ttlSeconds":60,"futureField":true}\n' | nc -U "$CAFFEINATE_META_SOCKET")"
check "unknown fields are ignored (forward compatible)" bash -c '[[ "$0" == *"\"ok\":true"* ]]' "$reply"
"$cli" release raw >/dev/null
check "service still healthy" status_is "not s['assertionHeld']"

# ---------------------------------------------------------------------------
section "Shutdown and crash"
"$cli" hold e2e-stop --ttl 1h >/dev/null
check "holding before SIGTERM" our_assertion "$daemon_pid"
pid="$daemon_pid"; stop_daemon
check "SIGTERM: assertion released" no_assertion "$pid"
check "SIGTERM: socket removed" test ! -e "$CAFFEINATE_META_SOCKET"
check "SIGTERM: logged" grep -q "stopped" "$log"

start_daemon
"$cli" hold e2e-crash --ttl 1h >/dev/null
check "holding before SIGKILL" our_assertion "$daemon_pid"
pid="$daemon_pid"; kill -KILL "$pid"; wait "$pid" 2>/dev/null || true; daemon_pid=""
sleep 0.3
check "SIGKILL: macOS dropped the assertion with the process" no_assertion "$pid"
check "SIGKILL leaves a stale socket file" test -S "$CAFFEINATE_META_SOCKET"
check "a new service starts over the stale socket" start_daemon
check "leases don't survive a crash (fail-safe)" status_is "not s['leases'] and not s['assertionHeld']"
stop_daemon

# ---------------------------------------------------------------------------
section "Battery and lid-closed rules"
on_battery=$(pmset -g batt | head -1 | grep -c "Battery Power" || true)
if [[ "$on_battery" == 1 ]]; then
  write_config '"minimumBatteryPercent": 100'
  start_daemon
  "$cli" hold e2e-battery --ttl 1h >/dev/null
  check "on battery below the floor: no assertion despite a hold" status_is "not s['assertionHeld'] and s['decision']['reason'].startswith('battery at')"
  check "pmset: no assertion below the battery floor" no_assertion "$daemon_pid"
  stop_daemon
else
  echo "  SKIP battery floor (on AC power; covered by WakePolicyTests)"
fi

write_config '"lidClosedMode": true, "lidClosedMinimumBatteryPercent": 0'
start_daemon
"$cli" hold e2e-lid --ttl 1h >/dev/null
check "lid-closed mode: the policy asks for disableSystemSleep" status_is "s['decision']['disableSystemSleep'] and s['assertionHeld']"
check "lid-closed mode: the service says it needs the helper" grep -q "needs the privileged helper" "$log"
check "lid-closed mode: pmset SleepDisabled unchanged (${sleep_disabled_before})" bash -c '[[ "$(pmset -g | awk "/SleepDisabled/ { print \$2 }")" == "$0" ]]' "$sleep_disabled_before"
lid="$(status_value "s['lid']")"
echo "        lid sensor reads: $lid (AppleClamshellState, read-only)"
check "lid sensor gives a valid reading" bash -c '[[ "$0" =~ ^(open|closed|noLid)$ ]]' "$lid"
stop_daemon

# ---------------------------------------------------------------------------
section "Doctor and cleanup"
doctor="$("$cli" doctor)"
check "doctor reports power, lid, thermal, config and service" bash -c '[[ "$0" == *"Power:"*"Lid:"*"Thermal:"*"Config:"*"Service:      not running"* ]]' "$doctor"
for pid in "${fixtures[@]:-}"; do [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true; done
wait 2>/dev/null || true
check "no fake agents left running" bash -c '! pgrep -f "$0/cm-e2e-" >/dev/null' "$tmp"
none_alive() { local p; for p in "$@"; do kill -0 "$p" 2>/dev/null && return 1; done; return 0; }
check "none of the ${#daemons[@]} services this test started is still running" none_alive "${daemons[@]}"
check "SleepDisabled is what it was at the start" bash -c '[[ "$(pmset -g | awk "/SleepDisabled/ { print \$2 }")" == "$0" ]]' "$sleep_disabled_before"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
