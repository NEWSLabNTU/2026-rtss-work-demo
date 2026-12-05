#!/usr/bin/env bash
# the laptop's small pane for the L4 proof video: the vehicle-side command gate (cmd_arbiter)
# and its last decisions; re-raises itself every second
while true; do
  d=$(ls -td ~/scensim-carla10/play_log/ego/*/ 2>/dev/null | head -1)
  printf '\033[8;7;48t\033[3;728;872t\033[5t\033[H\033[2J\033[1;36m%s\033[0m  the vehicle side\n' "$(date +%T)"
  printf '\033[1mcommand gate:\033[0m '
  if grep -q 'passing the island' "$d/node/cmd_arbiter/err" "$d/node/cmd_arbiter/out" 2>/dev/null; then
    printf '\033[1;31mthe ISLAND drives\033[0m\n'
  else
    printf '\033[1;32mAutoware drives\033[0m\n'
  fi
  cat "$d/node/cmd_arbiter/err" "$d/node/cmd_arbiter/out" 2>/dev/null | grep -F '[cmd_arbiter]' \
    | sed 's/^.*\[cmd_arbiter\]: //; s/ wall=.*$//' \
    | sed "s/passing Autoware's commands/Autoware drives/; s/armed: AUTONOMOUS with the island NORMAL/armed (autonomous)/; s/island EMERGENCY_STOP: passing the island's commands only (latched)/island: EMERGENCY STOP/; s/first island control_cmd forwarded:.* steer [-0-9.]*/island brake cmd -> car/; s/island MRM_SUCCEEDED: gear PARK/stopped, gear PARK/" \
    | tail -n 4 | cut -c1-46
  sleep 1
done
