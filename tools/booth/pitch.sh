#!/usr/bin/env bash
# pitch.sh: the RTSS@Work pitch's live act, in one command (`just booth pitch`).
#
# The booth must already be up (`just booth up`, ~2 min; do it before the
# session). This runs S1, the main computer lost
# (demo/carla/scenarios/town01_island_hpc_lost.xosc), on the demo screen and
# prints a cue line per phase with the time since the command, so the speaker
# knows when to turn to the screen, then this run's measured reaction:
#
#   [0:00] act started: takeover nodes restarted, island reset, ego spawning
#   [1:09] planner running: the car is about to drive      <- turn to the screen
#   [1:10] Autoware drives
#   [1:24] FAULT: the main computer frozen (all of Autoware and its heartbeat)
#   [1:24] island: EMERGENCY_STOP; first braking command to the car
#   [1:28] island: standstill, PARK
#   result: the island detected the loss 83 ms after the last heartbeat; ...
#
# From 22 runs: the car drives at 1:09-1:16, the fault comes at 1:23-1:31 and the
# car stands at 1:26-1:35; the scenario itself ends at ~2:35, in the background.
# Over ssh from the presenter's laptop:
#   ssh -t jetson@192.168.71.2 'cd 2026-rtss-work-demo && just booth pitch'
set -uo pipefail
REPO="$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)"; cd "$REPO"
LAPTOP="${BOOTH_LAPTOP:-user@192.168.71.1}"
XOSC="${PITCH_XOSC:-demo/carla/scenarios/town01_island_hpc_lost.xosc}"
OUT="build/pitch/$(date +%m%d-%H%M%S)"; mkdir -p "$OUT"
t0=$(date +%s)
cue() { local s=$(( $(date +%s) - t0 )); printf '[%d:%02d] %s\n' $((s / 60)) $((s % 60)) "$*"; }

for u in rtss-ego rtss-takeover rtss-act rtss-island-gateway; do
  systemctl --user is-active --quiet "$u" || { echo "pitch: $u is not running: run 'just booth up' first"; exit 1; }
done
ssh -o ConnectTimeout=5 "$LAPTOP" 'systemctl --user is-active --quiet rtss-acb' \
  || { echo "pitch: acb is not running on the laptop: run 'just booth up' first"; exit 1; }

na=$(wc -l < build/booth/act.log)
tools/booth/booth.sh scenario "$XOSC" > "$OUT/scenario.log" 2>&1 &
sc=$!
cue "act started: takeover nodes restarted, island reset, ego spawning"

arbiter() {  # the laptop command gate's lines of the newest ego run
  ssh -o ConnectTimeout=5 "$LAPTOP" 'd=$(ls -td ~/scensim-carla10/play_log/ego/*/ | head -1); cat $d/node/cmd_arbiter/err $d/node/cmd_arbiter/out 2>/dev/null | grep -F "[cmd_arbiter]" | sed "s/^.*\[cmd_arbiter\]: //"'
}
seen=""
once() { case " $seen " in *" $1 "*) return 1 ;; esac; seen="$seen $1"; return 0; }
deadline=$((t0 + 240))
while [ "$(date +%s)" -lt $deadline ]; do
  tk=$(grep -hE 'first trajectory|-> AUTOPILOT' build/booth/takeover.log 2>/dev/null)
  ac=$(tail -n +$((na + 1)) build/booth/act.log 2>/dev/null)
  if echo "$tk" | grep -q 'first trajectory' && once traj; then
    cue "planner running: the car is about to drive  <- turn to the demo screen"; fi
  if echo "$tk" | grep -q 'AUTOPILOT' && once engage; then cue "Autoware drives"; fi
  if echo "$ac" | grep -q 'frozen (t0)' && once fault; then
    cue "FAULT: the main computer frozen (all of Autoware and its heartbeat)"; fi
  case " $seen " in *" fault "*)
    ab=$(arbiter)
    if echo "$ab" | grep -q 'first island control_cmd' && once brake; then
      cue "island: EMERGENCY_STOP, its braking command passes to the car"; fi
    if echo "$ab" | grep -q 'MRM_SUCCEEDED' && once stop; then
      cue "island: standstill, PARK"; break; fi ;;
  esac
  kill -0 $sc 2>/dev/null || { cue "the scenario ended before the stop (see $OUT/scenario.log)"; break; }
  sleep 1
done

# This run's numbers, as tools/eval/l4_run.sh keeps them.
tail -n +$((na + 1)) build/booth/act.log > "$OUT/act.log"
grep -E 'trajectory_tick|takeover_hmi' build/booth/takeover.log | sed 's/^.*\]: //' > "$OUT/takeover.log"
arbiter > "$OUT/arbiter.log"
python3 - "$OUT" <<'E'
import sys
sys.path.insert(0, 'tools/eval')
import l4_timing as t
r = t.run(sys.argv[1])
d, b = t.ms(r, 'ref', 'detect'), t.ms(r, 'ref', 'brake')
if d is None or b is None:
    print(f'result: incomplete (see {sys.argv[1]})')
else:
    print(f'result: the island detected the loss {d:.0f} ms after the last heartbeat; '
          f'its first braking command reached the car {b:.0f} ms after it')
E
echo "(the scenario runs on to its end in the background; the island stays latched until the next act)"
