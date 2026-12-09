#!/usr/bin/env bash
# demo.sh: the booth demo in one command, run on the AGX Orin (`just booth <recipe>`).
#
#   demo.sh odd-exit       the vehicle leaves its ODD; nobody answers the transition
#                          demand; the island invokes the comfortable stop (act b)
#   demo.sh hpc-cutoff     the main computer (all of Autoware and its heartbeat) freezes;
#                          the island alone brings the car to a stop (S1)
#   demo.sh planner-hang   Autoware's planning freezes while the rest runs on; the
#                          island sees the trajectory stop advancing and stops the car (S3b)
#   demo.sh loop [act...]  the acts one after another, round after round, no Enter between
#                          them (default: odd-exit hpc-cutoff planner-hang); each shows its
#                          stopped car for DEMO_LOOP_PAUSE s (default 15); Ctrl-C ends it
#   demo.sh prepare        everything up and checked, no act: the next act starts at once
#   demo.sh clean          stop everything on both hosts, end dangling processes
#   demo.sh board-check    the safety island's health: USB leads, firmware, the zenoh link
#
# An act runs every step itself:
#   1. preflight   the laptop answers, the board's two USB leads are on the Orin, the
#                  laptop's checkout matches this one, the displays exist, the clocks agree
#   2. clean       every rtss-* unit on both hosts stopped, frozen processes thawed,
#                  dangling processes ended, the demo's ports free. A running, healthy
#                  CARLA is kept (it answers RPC with Town01); anything else restarts.
#   3. bring-up    router, island (reset over SWD, /mrm_handler on the graph), Autoware,
#                  takeover nodes, RViz, the laptop's scenario side, acb (/clock), the view;
#                  on a failure: clean again (CARLA restarts only if unhealthy), try once more
#   4. the act     a fresh island and takeover nodes, the scenario on the laptop, and a
#                  cue line per phase with the time since the command
#   5. result      this run's measured reaction, then the scenario's verdict
# Steps 2-3 are skipped when `prepare` (or a bring-up) left the booth up, unused and healthy.
#
# Ctrl-C at any point stops everything on the laptop and the Orin except CARLA, and ends
# the dangling processes; the next act reuses that CARLA. Only `demo.sh clean` (just booth
# clean) stops CARLA too. After the act the booth stays up (the stopped car stays on the
# screens) until Ctrl-C or Enter; the next command starts from a clean state.
set -uo pipefail
BOOTH="$(dirname "$(readlink -f "$0")")/booth.sh"
# shellcheck source=booth.sh
. "$BOOTH"
cd "$REPO" || exit 1
FRESH="$REPO/build/booth/fresh"        # up, checked and no act run since
PAUSE="$REPO/build/engines.pause"      # TensorRT engine builds hold while it exists
T0=$(date +%s)
# DEMO_CUES=<file>: each cue also appended there as "<epoch> <text>" (the proof video's cuts)
cue() {
  local s=$(( $(date +%s) - T0 )); printf '[%d:%02d] %s\n' $((s / 60)) $((s % 60)) "$*"
  [ -n "${DEMO_CUES:-}" ] && printf '%s %s\n' "$(date +%s.%N)" "$*" >> "$DEMO_CUES"
  return 0
}
ORIN_UNITS="router island-gateway ego takeover rviz act"
LAPTOP_UNITS="carla-server router carla-sim acb"

# ---- Ctrl-C: everything down but CARLA ---------------------------------------------
TEARING=""
teardown() {
  [ -n "$TEARING" ] && return; TEARING=1
  trap '' INT TERM                      # a second Ctrl-C must not cut the teardown short
  echo; say "stopping everything on the laptop and the Orin but CARLA (about 30 s)"
  rm -f "$FRESH" "$PAUSE"
  alive orin act && { fault clear >/dev/null 2>&1; sleep 1; }
  pgrep -u "$USER" -x availability_ga >/dev/null && hpc_restore >/dev/null 2>&1
  bash "$REPO/tools/booth/reap.sh" >/dev/null   # thaw first: a frozen process cannot stop
  local p
  for p in scenario carla-view acb carla-sim router; do stop laptop "$p" >/dev/null 2>&1; done
  for p in act rviz takeover ego island-gateway router; do stop orin "$p" >/dev/null 2>&1; done
  reap_both
  say "stopped; CARLA keeps running for the next act (just booth clean stops it too)"
  exit 130
}
trap teardown INT TERM

reap_both() {
  bash "$REPO/tools/booth/reap.sh"
  ssh -o BatchMode=yes -o ConnectTimeout=5 "$LAPTOP" bash -s < "$REPO/tools/booth/reap.sh"
}

# ---- 1. preflight ------------------------------------------------------------------
preflight() {
  ssh -o BatchMode=yes -o ConnectTimeout=5 "$LAPTOP" true 2>/dev/null \
    || die "the laptop ($LAPTOP) does not answer: is it on, and the Ethernet cable plugged in?"
  ls /dev/serial/by-id/ 2>/dev/null | grep -q FTDI \
    || die "no FT232R serial lead on the Orin: plug the board's P6 serial lead (FTDI) into the Orin"
  lsusb 2>/dev/null | grep -qi '1fc9:0143' \
    || die "no MCU-LINK on the Orin: plug the board's MCU-LINK lead (it resets the island before each act)"
  [ -S /tmp/.X11-unix/X1 ] || die "no X display :1 on the Orin (RViz): vncserver :1"
  on laptop "[ -S /tmp/.X11-unix/X1 ]" || say "WARNING: no X display :1 on the laptop: no CARLA view"
  laptop_sync
  local off; off=$(chronyc tracking 2>/dev/null | awk '/System time/ {print $4 * 1000}')
  [ -n "$off" ] && awk -v o="$off" 'BEGIN {exit !(o > 5)}' \
    && say "WARNING: the Orin's clock is ${off} ms off the laptop's (timing results mix both clocks)"
  cue "preflight passed"
}
# The laptop runs the scenario from its own checkout: bring it to this commit.
laptop_sync() {
  local mine theirs; mine=$(git rev-parse HEAD); theirs=$(on laptop "git rev-parse HEAD")
  [ "$mine" = "$theirs" ] && return 0
  if on laptop "git fetch -q origin && git merge -q --ff-only $mine" >/dev/null 2>&1; then
    say "laptop checkout brought to ${mine:0:7}"; return 0
  fi
  # not fast-forwardable (unpushed here, or local work there): the files the act uses must agree
  local f
  for f in demo/carla/scenarios/*.xosc tools/booth/laptop_scenario.sh demo/carla/act_trigger.py just/carla.just; do
    [ "$(sha1sum < "$f")" = "$(on laptop "sha1sum < $f" 2>/dev/null)" ] \
      || die "the laptop's $f differs from the Orin's, and its checkout cannot fast-forward to ${mine:0:7}: push, then retry"
  done
  say "WARNING: laptop checkout at ${theirs:0:7}, not ${mine:0:7}; the act's files agree"
}

# ---- 2. clean ------------------------------------------------------------------------
carla_healthy() {
  alive laptop carla-server || return 1
  on laptop "timeout 15 python3 -c \"import carla; c = carla.Client('localhost', 2000); c.set_timeout(10.0); assert 'Town01' in c.get_world().get_map().name\"" >/dev/null 2>&1
}
clean() {   # clean [keep-carla]
  local keep=""
  [ "${1:-}" = keep-carla ] && carla_healthy && keep=1
  rm -f "$FRESH"
  alive orin act && { fault clear >/dev/null 2>&1; sleep 1; }
  pgrep -u "$USER" -x availability_ga >/dev/null && hpc_restore >/dev/null 2>&1
  bash "$REPO/tools/booth/reap.sh" >/dev/null   # thaw first: a frozen process cannot stop
  local p
  for p in scenario carla-view acb carla-sim router; do stop laptop "$p" >/dev/null; done
  [ -n "$keep" ] || stop laptop carla-server >/dev/null
  for p in act rviz takeover ego island-gateway router; do stop orin "$p" >/dev/null; done
  reap_both
  local busy=""
  for p in 7447 7449 7470; do on orin "$(port_up $p)" && busy="$busy orin:$p"; done
  for p in 7447 5555 5560 8082 8084; do on laptop "$(port_up $p)" && busy="$busy laptop:$p"; done
  [ -n "$keep" ] || { on laptop "$(port_up 2000)" && busy="$busy laptop:2000"; }
  [ -z "$busy" ] || die "ports still taken after the clean:$busy (ss -ltnp on that host shows by what)"
  cue "clean: both hosts$([ -n "$keep" ] && echo ', CARLA kept (healthy, Town01)')"
}

# ---- 3. bring-up ---------------------------------------------------------------------
# unhealthy: what is missing ("" when healthy). A graph query can miss under load: callers retry.
unhealthy() {
  local p
  for p in $ORIN_UNITS; do alive orin "$p" || { echo "orin rtss-$p not running"; return; }; done
  for p in $LAPTOP_UNITS; do alive laptop "$p" || { echo "laptop rtss-$p not running"; return; }; done
  clock_ok || { echo "no /clock"; return; }
  board_nodes_ok || echo "no island nodes on the graph"
}
healthy() { [ -z "$(unhealthy)" ]; }
# up_healthy: up, then healthy within 3 checks 10 s apart (in a subshell: die ends only it)
up_healthy() {
  ( up ) || return 1
  local i why
  for i in 1 2 3; do
    why=$(unhealthy); [ -z "$why" ] && return 0
    say "not healthy yet: $why ($i/3)"; sleep 10
  done
  return 1
}
bringup() {
  cue "bring-up: router, island, Autoware, CARLA side (about 1.5 min)"
  if ! up_healthy; then
    say "bring-up failed: cleaning again (CARLA restarts only if unhealthy) and trying once more"
    clean keep-carla
    up_healthy || die "bring-up failed twice: see \`just booth status\` and \`just booth logs <part>\` (docs/booth.md, \"When something is wrong\")"
  fi
  touch "$FRESH"
  cue "booth up and healthy"
}
ready() {   # an act's steps 1-3
  preflight
  if [ -f "$FRESH" ] && healthy; then
    cue "booth prepared, unused and healthy: straight to the act"
  else
    clean keep-carla
    bringup
  fi
}

# ---- 4-5. the act ----------------------------------------------------------------------
arbiter() {  # the laptop command gate's lines of the newest ego run
  on laptop 'd=$(ls -td ~/scensim-carla10/play_log/ego/*/ | head -1); cat $d/node/cmd_arbiter/err $d/node/cmd_arbiter/out 2>/dev/null | grep -F "[cmd_arbiter]" | sed "s/^.*\[cmd_arbiter\]: //"'
}
SEEN=""
once() { case " $SEEN " in *" $1 "*) return 1 ;; esac; SEEN="$SEEN $1"; return 0; }
seen() { case " $SEEN " in *" $1 "*) return 0 ;; esac; return 1; }
wall() { grep -F -- "$1" "$2" | head -1 | grep -oE 'wall=[0-9.]+' | cut -d= -f2; }

act() {
  local name="$1" xosc
  case "$name" in
    odd-exit)     xosc=demo/carla/scenarios/town01_island_odd.xosc ;;
    hpc-cutoff)   xosc=demo/carla/scenarios/town01_island_hpc_lost.xosc ;;
    planner-hang) xosc=demo/carla/scenarios/town01_island_planner_stuck.xosc ;;
  esac
  ready
  rm -f "$FRESH"; touch "$PAUSE"
  local out="build/demo/$(date +%m%d-%H%M%S)-$name"; mkdir -p "$out"
  cue "act $name: fresh island and takeover nodes"
  scenario_prep "$xosc"
  local na; na=$(wc -l < build/booth/act.log)
  scenario_start "$xosc"
  cue "scenario started on the laptop: the ego spawns, Autoware plans (about 1 min)"

  local deadline=$(( $(date +%s) + 300 )) tk ac ab
  while [ "$(date +%s)" -lt "$deadline" ]; do
    tk=$(grep -hE 'first trajectory|-> AUTOPILOT|-> TOR_|island mrm_state' build/booth/takeover.log 2>/dev/null)
    ac=$(tail -n +$((na + 1)) build/booth/act.log 2>/dev/null)
    echo "$tk" | grep -q 'first trajectory' && once traj && cue "planner running: the car is about to drive   <- the demo screen"
    echo "$tk" | grep -q -- '-> AUTOPILOT' && once engage && cue "Autoware drives"
    case "$name" in
      odd-exit)
        echo "$tk" | grep -q -- '-> TOR_ACTIVE' && once tor && cue "ODD exit: transition demand, 10 s for the driver"
        echo "$tk" | grep -q -- '-> TOR_EXPIRED' && once exp && cue "no driver response"
        echo "$tk" | grep -q 'MRM_OPERATING' && once mrm && cue "island: minimum risk manoeuvre, comfortable stop"
        echo "$tk" | grep -q 'MRM_SUCCEEDED' && once stop && { cue "island: standstill"; break; } ;;
      *)
        echo "$ac" | grep -q 'frozen (t0)' && once fault && \
          cue "FAULT: $([ "$name" = hpc-cutoff ] && echo 'the main computer frozen (all of Autoware and its heartbeat)' || echo "Autoware's planning frozen; the rest runs on")"
        if seen fault; then
          ab=$(arbiter)
          echo "$ab" | grep -q 'first island control_cmd' && once brake && cue "island: emergency stop, its braking command passes to the car"
          echo "$ab" | grep -q 'MRM_SUCCEEDED' && once stop && { cue "island: standstill"; break; }
        fi ;;
    esac
    alive laptop scenario || { cue "the scenario ended before the stop"; break; }
    sleep 1
  done
  seen stop || [ "$(date +%s)" -lt "$deadline" ] || cue "no standstill within 5 min"

  # this run's evidence, as tools/eval/l4_run.sh keeps it
  tail -n +$((na + 1)) build/booth/act.log > "$out/act.log"
  grep -E 'trajectory_tick|takeover_hmi' build/booth/takeover.log | sed 's/^.*\]: //' > "$out/takeover.log"
  arbiter > "$out/arbiter.log"
  if [ "$name" = odd-exit ]; then
    local tor exp mrm st; tor=$(wall '-> TOR_ACTIVE' "$out/takeover.log"); exp=$(wall '-> TOR_EXPIRED' "$out/takeover.log")
    mrm=$(wall 'MRM_OPERATING' "$out/takeover.log"); st=$(wall 'MRM_SUCCEEDED' "$out/takeover.log")
    if [ -n "$tor" ] && [ -n "$mrm" ] && [ -n "$st" ]; then
      awk -v a="$tor" -v e="$exp" -v m="$mrm" -v s="$st" 'BEGIN {
        printf "result: the minimum risk manoeuvre began %.0f ms after the transition demand (window 10,000 ms, bound 10,149 ms; %.0f ms after the window closed); standstill %.1f s later\n", (m - a) * 1000, (m - e) * 1000, s - m }'
    else echo "result: incomplete (see $out)"; fi
  else
    python3 - "$out" <<'E'
import sys
sys.path.insert(0, 'tools/eval')
import l4_timing as t
r = t.run(sys.argv[1])
d, b = t.ms(r, 'ref', 'detect'), t.ms(r, 'ref', 'brake')
print(f'result: incomplete (see {sys.argv[1]})' if d is None or b is None else
      f'result: the island detected the fault {d:.0f} ms after the last good input; '
      f'its first braking command reached the car {b:.0f} ms after it')
E
  fi
  rm -f "$PAUSE"
  say "the scenario runs to its end for its verdict (about ${BOOTH_END_HOLD:-10} s; Ctrl-C stops all but CARLA)"
  local t=0; while alive laptop scenario && [ $t -lt 150 ]; do sleep 3; t=$((t + 3)); done
  local rc; rc=$(on laptop "cat build/booth/scenario.rc 2>/dev/null")
  cue "scenario verdict: $([ "$rc" = 0 ] && echo PASS || echo "FAIL (exit ${rc:-none}; see just booth logs scenario)")"
  echo "evidence: $out"
  if [ -t 0 ] && [ "${DEMO_HOLD:-1}" != 0 ]; then   # DEMO_HOLD=0: return at once (recordings)
    echo "The booth stays up. Ctrl-C: stop all but CARLA.  Enter: leave it running (the next act cleans up)."
    read -r _ || true
  fi
}

# ---- board ---------------------------------------------------------------------------
board_check() {
  local ok=1 elf="$ISLAND/build-board-booth/zephyr/zephyr.elf"
  if ls /dev/serial/by-id/ 2>/dev/null | grep -q FTDI; then say "serial lead (FT232R): present"
  else say "serial lead (FT232R): MISSING"; ok=0; fi
  if lsusb 2>/dev/null | grep -qi '1fc9:0143'; then say "MCU-LINK: present"
  else say "MCU-LINK: MISSING"; ok=0; fi
  [ -f "$REPO/build/booth/flashed" ] && say "last flashed from this checkout: $(cat "$REPO/build/booth/flashed")"
  [ -f "$elf" ] && say "booth image here: $(sha256sum "$elf" | cut -c1-12)"
  if [ $ok = 1 ] && [ -f "$elf" ]; then
    # the board's flash against the booth image, over SWD, attached (not halted, not reset)
    local r; r=$("$ISLAND/.venv-board/bin/python" tools/booth/board_image.py "$elf" 2>&1 | tail -1)
    if [ "${r#*flash matches}" != "$r" ]; then say "firmware: the booth image ($r)"
    else say "firmware: NOT the booth image: $r (power on P27? reflash: just booth board-flash)"; ok=0; fi
  fi
  if [ $ok = 1 ]; then
    local own=""
    if ! alive orin island-gateway; then   # a short link test: router + gateway, reset, nodes
      own=1; alive orin router || autoware_router_up >/dev/null
      start orin island-gateway - sg dialout -c "'just l3 peer'" >/dev/null
      wait_for 30 "the island gateway" orin island-gateway "$(port_up 7449)" >/dev/null
      board_reset >/dev/null
    fi
    local t=0; until board_nodes_ok; do t=$((t + 5)); [ $t -ge 60 ] && break; sleep 5; done
    if board_nodes_ok; then say "zenoh link: the island's /mrm_handler is on the graph"
    else say "zenoh link: no island nodes (just booth logs island-gateway)"; ok=0; fi
    [ -n "$own" ] && { stop orin island-gateway >/dev/null; stop orin router >/dev/null; }
  fi
  [ $ok = 1 ] && say "board: HEALTHY" || { say "board: NOT READY"; return 1; }
}

# loop [act...]: each act as its own demo.sh (its own state, clean-up and Ctrl-C
# teardown); Ctrl-C reaches the running act, which tears down, and the loop ends with it.
loop() {
  local acts=("$@") round=0 a rc stopping=""
  [ ${#acts[@]} -gt 0 ] || acts=(odd-exit hpc-cutoff planner-hang)
  for a in "${acts[@]}"; do
    case "$a" in odd-exit|hpc-cutoff|planner-hang) ;; *) die "loop: no act '$a' (odd-exit hpc-cutoff planner-hang)" ;; esac
  done
  trap 'stopping=1' INT TERM   # the act in front does the teardown
  while :; do
    round=$((round + 1))
    for a in "${acts[@]}"; do
      say "loop round $round: $a"
      DEMO_HOLD=0 bash "$0" "$a" < /dev/null; rc=$?
      [ -n "$stopping" ] || [ $rc = 130 ] && { say "loop stopped"; exit 130; }
      [ $rc = 0 ] || say "loop: $a exited $rc; going on"
      local t=0; while [ $t -lt "${DEMO_LOOP_PAUSE:-15}" ] && [ -z "$stopping" ]; do sleep 1; t=$((t + 1)); done
      [ -z "$stopping" ] || { teardown; }
    done
  done
}

case "${1:-}" in
  odd-exit|hpc-cutoff|planner-hang) act "$1" ;;
  loop) shift; loop "$@" ;;
  prepare) preflight; clean keep-carla; bringup; say "prepared: the next act starts at once" ;;
  clean) clean; say "clean" ;;
  board-check) board_check ;;
  *) sed -n '2,/^set -uo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
