#!/usr/bin/env bash
# laptop_scenario.sh <xosc> <orin-ip> <act-port> [end-hold-s]: one SSv2 scenario on the
# laptop, run by booth.sh as the unit rtss-scenario. The scenario's CustomCommandAction presses the
# Orin's fault injector (act_listener.py) through $SAI_ACT_TRIGGER. The exit code goes
# to build/booth/scenario.rc (a collected unit keeps none).
set -uo pipefail
x=$1 orin=$2 port=$3 hold=${4:-}
# end-hold-s: the scenario ends this many simulated seconds after the car stops, not the
# xosc's 60 (its success condition's delay="60", kept for tools/eval's readouts). The
# booth reads its evidence at the stop, so it runs a copy with the shorter hold.
if [ -n "$hold" ] && grep -q 'delay="60"' "$x"; then
  mkdir -p build/booth
  sed "s/delay=\"60\"/delay=\"$hold\"/g" "$x" > "build/booth/$(basename "$x")"
  x="build/booth/$(basename "$x")"
fi
export SAI_ACT_TRIGGER="python3 -I $PWD/demo/carla/act_trigger.py udp:$orin:$port"
export OUTPUT_DIR="$HOME/rtss-runs/$(date +%m%d-%H%M%S)"
mkdir -p build/booth; rm -f build/booth/scenario.rc
just carla scenario "$x"; rc=$?
echo "$rc" > build/booth/scenario.rc
exit "$rc"
