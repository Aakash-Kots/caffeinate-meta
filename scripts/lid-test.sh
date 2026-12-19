#!/usr/bin/env bash
# Measures whether the Mac keeps running with the lid closed under one sleep-prevention mode.
#
# Usage: scripts/lid-test.sh <none|idle|system|disablesleep> [minutes]
#
#   none          no assertion (baseline)
#   idle          caffeinate -i   (what stage 1 holds)
#   system        caffeinate -s   (ignored on battery)
#   disablesleep  sudo pmset -a disablesleep 1, always reset to 0 on exit
#
# Start it, close the lid within 10 seconds, wait, open the lid. It writes a
# timestamp every second and reports any gap longer than 5 seconds: a gap means
# the Mac slept. Run each mode once on battery and once plugged in.
set -euo pipefail

mode="${1:-}"
minutes="${2:-3}"
case "$mode" in
  none|idle|system|disablesleep) ;;
  *) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 64 ;;
esac

log="$(mktemp -t lid-test)"
power="$(pmset -g batt | head -1 | sed "s/.*'\(.*\)'.*/\1/")"

case "$mode" in
  idle)   caffeinate -i -w $$ & ;;
  system) caffeinate -s -w $$ & ;;
  disablesleep)
    sudo -v
    trap 'sudo pmset -a disablesleep 0; echo "disablesleep reset to 0"' EXIT
    sudo pmset -a disablesleep 1
    ;;
esac

echo "Mode: $mode · Power: $power · Duration: ${minutes}m"
echo "Close the lid now. Open it again after ${minutes} minutes."
sleep 10

end=$(( $(date +%s) + minutes * 60 ))
while (( $(date +%s) < end )); do
  date +%s >> "$log"
  sleep 1
done
date +%s >> "$log"

gaps="$(awk -v start="$(head -1 "$log")" \
  'NR > 1 && $1 - prev > 5 { printf "  slept %ds, starting %ds into the test\n", $1 - prev, prev - start } { prev = $1 }' "$log")"

echo
echo "Result for $mode on $power:"
if [[ -z "$gaps" ]]; then
  echo "  stayed awake the whole time"
else
  echo "$gaps"
fi
rm -f "$log"
