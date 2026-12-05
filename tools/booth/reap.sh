#!/usr/bin/env bash
# reap.sh: the demo's dangling processes on this host, ended. Run by demo.sh on the
# Orin and (over ssh, `bash -s`) on the laptop, so it needs nothing of the checkout.
#
# 1. Thaws every stopped process inside the rtss-* units: a fault injection
#    SIGSTOPs Autoware or the gate, and a stopped process cannot exit.
# 2. Ends the demo's processes that run outside the units (an ssh session cut
#    mid-command, a part started by hand): SIGCONT, SIGTERM, then SIGKILL after 5 s.
#    The units are left to systemd (`systemctl --user stop`), and nothing else is
#    matched: only the commands below, and never this script's own ancestors.
set -uo pipefail
PAT='rmw_zenohd|play_launch|rviz2|/opt/autoware/|scensim|acb_bridge|vehicle_agent|CarlaUnreal|act_listener|pyocd|component_container|availability_gate|takeover_demo|island_gaps|led_readout|ros2 (run|launch|topic|node|service|param|daemon)|_ros2_daemon|just (l3|carla) '

mine=" $$ "; p=$$
while [ "$p" -gt 1 ] 2>/dev/null; do p=$(ps -o ppid= -p "$p" | tr -d ' '); [ -n "$p" ] || break; mine="$mine$p "; done

thawed=0 strays=""
for p in $(pgrep -u "$USER"); do
  cg=$(cat /proc/"$p"/cgroup 2>/dev/null) || continue
  case "$mine" in *" $p "*) continue ;; esac
  case "$cg" in
    *rtss-*) [ "$(ps -o stat= -p "$p" 2>/dev/null | cut -c1)" = T ] && { kill -CONT "$p" 2>/dev/null; thawed=$((thawed + 1)); } ;;
    *) tr '\0' ' ' < /proc/"$p"/cmdline 2>/dev/null | grep -qE "$PAT" && strays="$strays $p" ;;
  esac
done
[ "$thawed" -gt 0 ] && echo "reap $(hostname): thawed $thawed stopped process(es) in the units"
[ -z "$strays" ] && exit 0
for p in $strays; do echo "reap $(hostname): ending $p $(tr '\0' ' ' < /proc/"$p"/cmdline 2>/dev/null | cut -c1-100)"; done
kill -CONT $strays 2>/dev/null; kill -TERM $strays 2>/dev/null
for _ in 1 2 3 4 5; do sleep 1; left=""; for p in $strays; do kill -0 "$p" 2>/dev/null && left="$left $p"; done; [ -z "$left" ] && exit 0; done
kill -KILL $left 2>/dev/null; echo "reap $(hostname): killed$left"
exit 0
