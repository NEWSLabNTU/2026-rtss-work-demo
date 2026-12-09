#!/usr/bin/env bash
# The RTSS@Work booth: start, stop and inspect the demo across its three machines,
# from the AGX Orin.
#
#   laptop (192.168.71.1, ssh user@)   CARLA 1.0 (BOOTH_PROFILE=legacy: 0.9.16), its router, the scenario side,
#                                      acb_bridge + vehicle agent, the CARLA view
#   Orin   (192.168.71.2, this host)   the stock router :7447, Autoware 2.1.0 (legacy: 1.5.0),
#                                      takeover_demo, RViz, the island gateway
#   NXP MR-CANHUBK344 (USB on the Orin) the safety island: FT232R zenoh link
#                                      (ttyUSB0, 921,600) + MCU-LINK (flash, reset)
#
# Every long-running part is a systemd --user unit named rtss-<part> on its host:
# `stop` ends its whole process group (SIGINT, then SIGKILL after a timeout), logs
# go to build/booth/<part>.log on its host (`booth.sh logs <part>`), and nothing
# outlives `down`.
#
#   booth.sh up                 everything, in dependency order, each step waited for
#   booth.sh down               everything, in reverse
#   booth.sh status             every unit, port, the board and /clock
#   booth.sh carla-up|carla-down        laptop: CARLA + router + scenario side + acb + view
#   booth.sh autoware-up|autoware-down  Orin: router + Autoware + takeover + RViz
#   booth.sh island-up|island-down      Orin: island gateway + board reset + node check
#   booth.sh island-flash               build (if needed) and flash the gate image
#   booth.sh scenario [xosc]            one SSv2 scenario on the laptop (one per ego start)
#   booth.sh takeover                   the driver's takeover, once (SPACE / SW1 by script)
#   booth.sh fault <verb>               inject or clear a fault through rtss-act: hpc-lost (S1),
#                                       planner-stuck, planner-stuck-silent (S3b), clear
#   booth.sh hpc-loss|hpc-restore       SIGSTOP / SIGCONT the availability gate (the encore)
#   booth.sh logs <part> [-f]           build/booth/<part>.log (on its host)
set -uo pipefail

REPO="$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)"
ISLAND="$REPO/third-party/safety-island"
LAPTOP="${BOOTH_LAPTOP:-user@192.168.71.1}"
LAPTOP_REPO="${BOOTH_LAPTOP_REPO:-2026-rtss-work-demo}"   # relative to the laptop's home
ORIN_IP="${BOOTH_ORIN_IP:-192.168.71.2}"
DISPLAY_ORIN="${BOOTH_DISPLAY_ORIN:-:1}"
DISPLAY_LAPTOP="${BOOTH_DISPLAY_LAPTOP:-:1}"
# The act's scenario, a path in both checkouts. odd_monitor reads its ODD from it
# (IslandOddPolygon, IslandOddMaxSpeed); without one it bounds the speed only.
BOOTH_XOSC="${BOOTH_XOSC:-demo/carla/scenarios/town01_island_takeover.xosc}"
ACT_PORT="${BOOTH_ACT_PORT:-7470}"
# The platform is CARLA 1.0 + Autoware 2.1.0 (the recipes' defaults; the Orin's
# ~/scensim-carla10 and the laptop's hold scensim main with CARLA 1.0's vehicle model).
# BOOTH_PROFILE=legacy: CARLA 0.9.16 + Autoware 1.5.0 (v0.2.1's ~/scensim), the fallback;
# each variable set by hand still wins. (carla10 is accepted: it is the default.)
if [ "${BOOTH_PROFILE:-}" = legacy ]; then
  export CARLA_VERSION="${CARLA_VERSION:-0.9.16}" AUTOWARE_VERSION="${AUTOWARE_VERSION:-1.5.0}" \
         VEHICLE_MODEL="${VEHICLE_MODEL:-tesla_model3}" ORIN_SCENSIM_DIR="${ORIN_SCENSIM_DIR:-$HOME/scensim}"
elif [ -n "${BOOTH_PROFILE:-}" ] && [ "$BOOTH_PROFILE" != carla10 ]; then
  echo "booth: unknown BOOTH_PROFILE '$BOOTH_PROFILE' (legacy, or unset)" >&2; exit 2
fi
# Laptop-side settings passed to its units (unset: the defaults): LIDAR_CHANNELS (just carla acb),
# CARLA_HOST and WORLD_BIND (CARLA as a service, scensim issue 261), LAPTOP_SCENSIM_DIR
# (the laptop's SCENSIM_DIR, e.g. a scensim with world.bind; the Orin's stays as it is).
# CARLA_VERSION (0.9.16 or 1.0: the laptop's CARLA server, scensim build and bridge profile).
# Orin side: ORIN_SCENSIM_DIR (its SCENSIM_DIR, e.g. ~/scensim-main for CARLA 1.0's
# vehicle model). Both: VEHICLE_MODEL (tesla_model3, or tesla_model3_carla_1_0 for 1.0).
UNIT_PATH='$HOME/.local/bin:$HOME/.cargo/bin:/snap/bin:/usr/local/bin:/usr/bin:/bin'
PYOCD="$ISLAND/.venv-board/bin/pyocd"

say()  { printf '[booth] %s\n' "$*"; }
die()  { printf '[booth] ERROR: %s\n' "$*" >&2; exit 1; }

# ---- running a part as a unit, here or on the laptop --------------------------------
# on <host> <shell command>: run locally (orin) or over ssh (laptop), in the repo.
on() {
  local host="$1"; shift
  if [ "$host" = orin ]; then (cd "$REPO" && bash -c "$*")
  else ssh -o BatchMode=yes -o ConnectTimeout=5 "$LAPTOP" "cd $LAPTOP_REPO && $*"; fi
}
# start <host> <part> <display|-> <command...>: a transient user unit rtss-<part>.
# The command is resolved inside the unit (env PATH=...), not by systemd-run with the
# ssh session's PATH: a snap `just` runs in its own snap.* cgroup scope, outside the
# unit, and survives its stop (the laptop's orphans, 2026-12-03).
start() {
  local host="$1" part="$2" disp="$3"; shift 3
  if on "$host" "systemctl --user is-active --quiet rtss-$part"; then say "$host: rtss-$part already running"; return 0; fi
  # Logs go to build/booth/<part>.log on that host (the previous run's kept as .1):
  # the user journal is not persistent on every host (the Orin keeps none).
  on "$host" "systemctl --user reset-failed rtss-$part 2>/dev/null; mkdir -p build/booth; \
    [ -f build/booth/$part.log ] && mv -f build/booth/$part.log build/booth/$part.log.1; \
    systemd-run --user --quiet --collect --unit=rtss-$part --working-directory=\"\$PWD\" \
      -p KillMode=control-group -p KillSignal=SIGINT -p TimeoutStopSec=20 -p SendSIGKILL=yes \
      -p StandardOutput=append:\"\$PWD/build/booth/$part.log\" -p StandardError=append:\"\$PWD/build/booth/$part.log\" \
      -E PATH=$UNIT_PATH -E HOME=\"\$HOME\" -E USER=\"\$USER\" \
      $( [ "$host" = orin ] && echo "-E AUTOWARE_VERSION=${AUTOWARE_VERSION:-2.1.0}" ) \
      $( [ "$host" = orin ] && [ -n "${CARLA_VERSION:-}" ] && echo "-E CARLA_VERSION=$CARLA_VERSION" ) \
      $( [ "$host" = orin ] && [ -n "${NDT_IMPL:-}" ] && echo "-E NDT_IMPL=$NDT_IMPL" ) \
      $( [ "$host" = orin ] && [ -n "${ORIN_SCENSIM_DIR:-}" ] && echo "-E SCENSIM_DIR=$ORIN_SCENSIM_DIR" ) \
      $( [ -n "${VEHICLE_MODEL:-}" ] && echo "-E VEHICLE_MODEL=$VEHICLE_MODEL" ) \
      $( [ "$host" = laptop ] && for v in LIDAR_CHANNELS CARLA_HOST WORLD_BIND CARLA_VERSION; do \
           [ -n "${!v:-}" ] && printf -- '-E %s=%s ' "$v" "${!v}"; done ) \
      $( [ "$host" = laptop ] && [ -n "${LAPTOP_SCENSIM_DIR:-}" ] && echo "-E SCENSIM_DIR=$LAPTOP_SCENSIM_DIR" ) \
      $( [ "$disp" != - ] && echo "-E DISPLAY=$disp" ) \
      /usr/bin/env PATH=$UNIT_PATH $*" || die "$host: could not start rtss-$part"
  say "$host: rtss-$part started"
}
stop() {
  local host="$1" part="$2"
  if on "$host" "systemctl --user is-active --quiet rtss-$part"; then
    on "$host" "systemctl --user stop rtss-$part"; say "$host: rtss-$part stopped"
  fi
  on "$host" "systemctl --user reset-failed rtss-$part 2>/dev/null" || true
}
# alive <host> <part>: the unit is still running (it may have died while we waited).
alive() { on "$1" "systemctl --user is-active --quiet rtss-$2"; }

# wait_for <seconds> <what> <host> <part|-> <check command>
wait_for() {
  local secs="$1" what="$2" host="$3" part="$4"; shift 4
  local t=0
  say "waiting for $what (up to ${secs}s)"
  until on "$host" "$*" >/dev/null 2>&1; do
    if [ "$part" != - ] && ! alive "$host" "$part"; then
      on "$host" "tail -n 25 build/booth/$part.log" >&2 || true
      die "rtss-$part on $host exited before $what"
    fi
    t=$((t + 3)); [ $t -ge "$secs" ] && die "timed out waiting for $what"
    sleep 3
  done
  say "ready: $what"
}
port_up() { echo "ss -ltn | awk '{print \$4}' | grep -qE '[:.]$1\$'"; }
# The domain-10 graph, as seen through the Orin's router.
ros10() {
  env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin bash -c \
    "source /opt/ros/humble/setup.bash; export ROS_DOMAIN_ID=10 RMW_IMPLEMENTATION=rmw_zenoh_cpp; $*"
}
board_nodes_ok() { ros10 "timeout --foreground 40 ros2 node list --no-daemon 2>/dev/null" | grep -qx /mrm_handler; }
clock_ok() { ros10 "timeout --foreground 30 ros2 topic info /clock --no-daemon 2>/dev/null" | grep -qE 'Publisher count: [1-9]'; }
board_reset() {
  [ -x "$PYOCD" ] || die "no pyocd at $PYOCD (setup.sh --run board-venv)"
  # -m hw: the reset that reboots this board (a halt/reset-halt/go sequence does not).
  timeout --foreground 120 "$PYOCD" reset -t s32k344 -m hw >/dev/null 2>&1 || die "pyocd reset failed (MCU-LINK plugged in? udev rule?)"
  say "board reset"
}

# ---- the parts -------------------------------------------------------------------
autoware_router_up() {
  start orin router - just l3 router
  wait_for 30 "the Orin router on 7447" orin router "$(port_up 7447)"
}
island_up() {
  alive orin router || autoware_router_up
  [ -e /dev/ttyUSB0 ] || die "no /dev/ttyUSB0: is the FT232R (DCD-LZ) cable plugged into the Orin?"
  # sg: the user manager may predate the dialout membership (it applies from the next login).
  start orin island-gateway - sg dialout -c "'just l3 peer'"
  wait_for 30 "the island gateway on 7449" orin island-gateway "$(port_up 7449)"
  board_reset
  local t=0; say "waiting for the island's nodes (up to 60s)"
  until board_nodes_ok; do t=$((t + 5)); [ $t -ge 60 ] && die "no /mrm_handler on the graph: check \`booth.sh logs island-gateway\` and the board power"; sleep 5; done
  say "ready: island nodes on the graph"
}
island_down() { stop orin island-gateway; }
island_flash() {
  # the booth image: the gate image plus the island-booth snippet (the LEDs)
  local elf="$ISLAND/build-board-booth/zephyr/zephyr.elf"
  [ -f "$elf" ] || (cd "$ISLAND" && scripts/ienv.sh 'just sync && just board-build-booth') || die "board build failed"
  # nothing may hold the probe or the port while flashing
  alive orin island-gateway && { say "stopping the island gateway for the flash"; island_down; }
  # A FAULT ACK on the first try is a known flake of this board (docs/board-facts.md):
  # erase the sector it names and flash once more. Never `erase --chip` (sBAF/HSE).
  if ! (cd "$ISLAND" && scripts/ienv.sh 'just BOARD_BUILD_DIR=build-board-booth board-flash'); then
    say "flash failed; erasing sector 0x0041a000 and flashing again (the FAULT ACK flake)"
    (cd "$ISLAND" && .venv-board/bin/pyocd erase -t s32k344 --sector 0x0041a000 >/dev/null) || die "sector erase failed"
    (cd "$ISLAND" && scripts/ienv.sh 'just BOARD_BUILD_DIR=build-board-booth board-flash') || die "flash failed twice"
  fi
  mkdir -p "$REPO/build/booth"
  printf '%s %s\n' "$(sha256sum "$elf" | cut -c1-12)" "$(date -Is)" > "$REPO/build/booth/flashed"
  say "flashed $(sha256sum "$elf" | cut -c1-12); check it with: just booth board-check"
}

carla_up() {
  start laptop carla-server - env -u DISPLAY just carla server
  wait_for 120 "CARLA on the laptop (2000)" laptop carla-server "$(port_up 2000)"
  start laptop router - just carla router-laptop
  wait_for 30 "the laptop router linked to the Orin" laptop router "ss -tn | grep -q '$ORIN_IP:7447'"
  start laptop carla-sim - just carla sim
  wait_for 180 "the scenario side's agent relay (5560)" laptop carla-sim "$(port_up 5560)"
  start laptop acb - just carla acb
  local t=0; say "waiting for /clock from acb (up to 180s)"
  until clock_ok; do
    alive laptop acb || { on laptop "tail -n 25 build/booth/acb.log" >&2; die "rtss-acb exited"; }
    t=$((t + 5)); [ $t -ge 180 ] && die "no /clock publisher after 180s"; sleep 5
  done
  say "ready: /clock from acb"
  # BOOTH_VIEW=0: no CARLA window (the view's client once flooded CARLA's log
  # after a scenario's despawn, 2026-12-03).
  if [ "${BOOTH_VIEW:-1}" = 0 ]; then say "laptop: BOOTH_VIEW=0, no CARLA window"
  elif on laptop "just --show carla::view >/dev/null 2>&1"; then start laptop carla-view "$DISPLAY_LAPTOP" just carla view
  else say "laptop: no just carla view recipe yet; skipping the CARLA window"; fi
}
carla_down() { for p in scenario carla-view acb carla-sim router carla-server; do stop laptop "$p"; done; }

# The gate's real scheduling, every thread: just carla takeover runs it under
# play_launch --sched (SCHED_FIFO 20 through the capped RT helper).
gate_rt_check() {
  local pid t=0
  until pid=$(pgrep -u "$USER" -x availability_ga); do
    t=$((t + 1)); [ $t -ge 30 ] && { say "WARNING: no availability gate after 30 s"; return; }; sleep 1
  done
  sleep 2  # the helper applies after the spawn
  if ps -L -o cls=,rtprio= -p "$pid" | awk '$1 != "FF" || $2 != 20 {bad=1} END {exit bad}'; then
    say "gate pid $pid: SCHED_FIFO 20 on all $(ps -L -o tid= -p "$pid" | wc -l) threads"
  else
    say "WARNING: gate pid $pid is not SCHED_FIFO 20 on every thread ($(ps -L -o cls=,rtprio= -p "$pid" | sort | uniq -c | xargs)). Grant the RT helper: play_launch setcap"
  fi
}
map_ok() {
  local f t=0
  while [ $t -lt 30 ]; do
    f=$(ls -td "$REPO"/build/carla-ego-orin/*/2026*/node/manual_lane_change_handler/err 2>/dev/null | head -1)
    [ -n "$f" ] && grep -q 'setMap()' "$f" && return 0
    sleep 3; t=$((t + 3))
  done
  return 1
}
autoware_up() {
  alive orin router || autoware_router_up
  local try
  for try in 1 2 3; do
    start orin ego - just carla ego-orin
    wait_for 300 "Autoware startup" orin ego "grep -q 'Startup complete' build/booth/ego.log"
    # rmw_zenoh can miss the latched /map/vector_map for one subscriber. The
    # mission planner's manual_lane_change_handler then dies on the first route
    # (no exit code) and Autoware never becomes engageable (act b, 2026-12-02).
    # Its route_handler logs setMap() when the map arrives: wait for it, else restart.
    if map_ok; then break; fi
    say "WARNING: manual_lane_change_handler has no map (latched /map/vector_map missed): restarting Autoware ($try/3)"
    stop orin ego
    [ $try = 3 ] && die "Autoware's planner never got the map in 3 starts"
  done
  start orin takeover - just carla takeover "scenario_file:=$REPO/$BOOTH_XOSC"
  gate_rt_check
  start orin rviz "$DISPLAY_ORIN" just carla rviz
  # The fault injector (act_listener.py): the scenario presses it over UDP.
  start orin act - python3 -u tools/booth/act_listener.py --port "$ACT_PORT" --allow "${LAPTOP#*@}"
}
autoware_down() {
  # Thaw first: a frozen process cannot stop. rtss-act also clears on its own stop.
  if alive orin act; then fault clear; sleep 1; fi
  alive orin takeover && hpc_restore >/dev/null 2>&1  # a SIGSTOPped gate cannot stop
  for p in act rviz takeover ego; do stop orin "$p"; done
}

up() {
  # The router first: the island and both halves of the ego dial it. CARLA before
  # acb, the island before Autoware (the gate's inputs), Autoware before acb's /clock.
  autoware_router_up
  island_up
  start laptop carla-server - env -u DISPLAY just carla server
  autoware_up
  carla_up
  say "booth is up. Run a scenario: booth.sh scenario <xosc>   (one per ego start)"
}
down() {
  carla_down
  autoware_down
  island_down
  stop orin router
  for p in 7447 7449; do on orin "$(port_up $p)" && say "WARNING: port $p still listening on the Orin"; done
  for p in 2000 7447 5555 5560 8082 8084; do
    on laptop "$(port_up $p)" && say "WARNING: port $p still listening on the laptop (a process outside the units; see its cgroup)"
  done
  say "booth is down"
}
status() {
  say "orin:";   on orin   "systemctl --user list-units 'rtss-*' --all --no-legend --plain | sed 's/^/  /'"
  say "laptop:"; on laptop "systemctl --user list-units 'rtss-*' --all --no-legend --plain | sed 's/^/  /'"
  say "ports: orin 7447 $(on orin "$(port_up 7447)" && echo up || echo down), 7449 $(on orin "$(port_up 7449)" && echo up || echo down); laptop 2000 $(on laptop "$(port_up 2000)" && echo up || echo down)"
  say "board: $(board_nodes_ok && echo 'island nodes on the graph' || echo 'no island nodes')"
  say "/clock: $(clock_ok && echo published || echo 'no publisher')"
}
# logs <part> [-f]: build/booth/<part>.log on whichever host has it.
logs() {
  local part="${1:?part}"; shift
  local f="build/booth/$part.log" cmd="cat"; [ "${1:-}" = -f ] && cmd="tail -n 50 -f"
  if on orin "[ -f $f ]"; then on orin "$cmd $f"
  elif on laptop "[ -f $f ]"; then ssh -t "$LAPTOP" "cd $LAPTOP_REPO && $cmd $f"
  else die "no log for '$part' on either host (parts: router island-gateway ego takeover rviz act | carla-server router carla-sim acb carla-view)"; fi
}
# scenario [xosc]: the takeover nodes restarted on this act's ODD, then the act.
scenario() {
  local x="${1:-$BOOTH_XOSC}"
  # TensorRT engine builds (tools/models/build-engines.sh) hold while this file exists:
  # an act gets the Orin's GPU to itself. Removed on exit unless it was already there.
  local pause="$REPO/build/engines.pause" own=""
  [ -e "$pause" ] || { mkdir -p "$REPO/build"; touch "$pause"; own=1; }
  [ -n "$own" ] && trap 'rm -f "'"$pause"'"' RETURN EXIT
  scenario_prep "$x"
  scenario_start "$x"
  scenario_wait
}
# scenario_prep <xosc>: a fresh island and takeover nodes on this act's ODD.
scenario_prep() {
  local x="$1"
  [ -f "$REPO/$x" ] || die "no $x in the Orin's checkout (odd_monitor reads the ODD from it)"
  alive laptop acb || die "acb is not running (booth.sh carla-up)"
  # odd_monitor reads the ODD from the scenario when it declares one; the
  # encore declares none (its trigger is the HPC loss): the speed bound only.
  local odd=""
  grep -q 'name="IslandOdd' "$REPO/$x" && odd="scenario_file:=$REPO/$x"
  stop orin takeover
  # A fresh island per scenario: an earlier act's latch (the loss reaction holds
  # until reboot) must not carry over (demo/carla/README.md trap 28).
  board_reset
  local t=0; until board_nodes_ok; do t=$((t + 5)); [ $t -ge 60 ] && die "no island nodes after the reset"; sleep 5; done
  start orin takeover - just carla takeover $odd
  gate_rt_check
  sleep 5
  alive orin act || start orin act - python3 -u tools/booth/act_listener.py --port "$ACT_PORT" --allow "${LAPTOP#*@}"
}
# scenario_start <xosc>: the act on the laptop, as the unit rtss-scenario (so `down`
# stops it; an ssh session cut by Ctrl-C would leave it running). It gets the
# laptop-side settings as the other units do; laptop_scenario.sh sets the act's trigger
# ($SAI_ACT_TRIGGER: the encore's CustomCommandAction runs it) and writes the exit code.
scenario_start() {
  stop laptop scenario
  on laptop "rm -f build/booth/scenario.rc"
  start laptop scenario - bash tools/booth/laptop_scenario.sh "$1" "$ORIN_IP" "$ACT_PORT" "${BOOTH_END_HOLD:-10}"
}
# scenario_wait: until rtss-scenario ends; returns the scenario's exit code.
scenario_wait() {
  while alive laptop scenario; do sleep 3; done
  local rc; rc=$(on laptop "cat build/booth/scenario.rc 2>/dev/null")
  say "scenario ended: exit ${rc:-unknown}"
  [ "${rc:-1}" = 0 ]
}
# hpc-loss / hpc-restore by hand: SIGSTOP / SIGCONT the availability gate.
hpc_signal() {
  local pid; pid=$(pgrep -u "$USER" -x availability_ga) || die "no availability gate running"
  kill -"$1" "$pid" && say "gate pid $pid: SIG$1"
}
hpc_loss() { hpc_signal STOP; }
# fault <verb>: the same datagram the scenario sends, from this host; the result
# is in rtss-act's log (act_listener.py lists the verbs).
fault() {
  local v="${1:-}"
  case "$v" in hpc-lost|planner-stuck|planner-stuck-silent|clear) ;; *) die "fault: hpc-lost | planner-stuck | planner-stuck-silent | clear";; esac
  alive orin act || die "fault: rtss-act is not running (booth.sh up)"
  printf '%s' "$v" > "/dev/udp/127.0.0.1/$ACT_PORT" || die "fault: send failed"
  sleep 0.3; tail -n 3 "$REPO/build/booth/act.log" | grep -F "$v" || true
}
hpc_restore() { hpc_signal CONT; }
# takeover: the driver's response, once (what SPACE in `just l3 button` or SW1 sends).
takeover() { ros10 "timeout --foreground 20 ros2 topic pub --once /demo/driver/response std_msgs/msg/Empty '{}'" >/dev/null && say "driver takeover sent"; }

# Sourced (tools/booth/demo.sh): the functions only.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
case "${1:-}" in
  up) up ;; down) down ;; status) status ;;
  carla-up) carla_up ;; carla-down) carla_down ;;
  autoware-up) autoware_up ;; autoware-down) autoware_down; stop orin router ;;
  island-up) island_up ;; island-down) island_down ;; island-flash) island_flash ;;
  scenario) shift; scenario "$@" ;;
  takeover) takeover ;;
  hpc-loss) hpc_loss ;; hpc-restore) hpc_restore ;;
  fault) shift; fault "$@" ;;
  logs) shift; logs "$@" ;;
  *) sed -n '2,/^set -uo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
