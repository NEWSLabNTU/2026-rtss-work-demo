#!/usr/bin/env bash
# l4_run.sh <xosc> <out-dir> [--no-restart]: one L4 MRM scenario run on the booth, with
# the events its timing needs, into <out-dir>:
#   act.log       rtss-act's lines (the fault's request, t0 = frozen, the last heartbeat)
#   takeover.log  the takeover nodes' lines of the run (trajectory_tick, takeover_hmi)
#   gate.log      the availability gate's transitions (autonomous true/false, stalls)
#   arbiter.log   the laptop command gate's lines (armed, island EMERGENCY_STOP, first
#                 island command forwarded, MRM_SUCCEEDED)
#   junit.txt     the scenario's verdict counts
#   clock.txt     chrony's offset of the Orin to the laptop (its NTP source) at the end
# Then tools/eval/l4_timing.py <out-dir> prints the intervals. The booth is restarted
# first (one scenario per ego start) unless --no-restart.
set -uo pipefail
xosc=$1; out=$2; restart=1; [ "${3:-}" = --no-restart ] && restart=0
REPO="$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)"; cd "$REPO"
L=user@192.168.71.1
mkdir -p "$out"
if [ $restart = 1 ]; then
  just booth down > "$out/booth.log" 2>&1
  just booth up >> "$out/booth.log" 2>&1 || { echo "l4_run: booth up failed (see $out/booth.log)"; exit 1; }
fi
na=$(wc -l < build/booth/act.log)  # takeover.log is rewritten by the scenario (rtss-takeover restarts)
timeout 480 just booth scenario "$xosc" > "$out/scenario.log" 2>&1; rc=$?
tail -n +$((na + 1)) build/booth/act.log > "$out/act.log"
grep -E 'trajectory_tick|takeover_hmi' build/booth/takeover.log | sed 's/^.*\]: //' > "$out/takeover.log"
grep -E 'gate-rt.*gate:' build/booth/takeover.log | sed 's/^.*gate: //' > "$out/gate.log"   # the availability's own transitions
ssh $L 'd=$(ls -td ~/scensim-carla10/play_log/ego/*/ | head -1); cat $d/node/cmd_arbiter/err $d/node/cmd_arbiter/out 2>/dev/null | grep -F "[cmd_arbiter]" | sed "s/^.*\[cmd_arbiter\]: //"' > "$out/arbiter.log"
ssh $L 'd=$(ls -td ~/rtss-runs/* | head -1); find $d -name "*.junit.xml" -exec grep -oE "(tests|failures|errors)=\"[0-9]+\"" {} \; | sort -u | tr "\n" " "' > "$out/junit.txt"
chronyc tracking 2>/dev/null | grep -E 'Reference ID|System time' > "$out/clock.txt"
echo "l4_run: scenario rc=$rc junit: $(cat "$out/junit.txt")"
