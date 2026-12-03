#!/usr/bin/env bash
# RViz for the booth (just carla rviz): Autoware's theme (qt5ct + autoware.qss,
# setup.sh autoware-theme), then the window maximized once it appears, when
# wmctrl is installed: RViz restores its saved window state over the config's size.
#   demo/carla/rviz/booth-rviz.sh <config.rviz> <vehicle_info.param.yaml>
export QT_QPA_PLATFORMTHEME=qt5ct
rviz2 -d "$1" --ros-args -p use_sim_time:=true --params-file "$2" &
r=$!
trap 'kill -INT $r 2>/dev/null' INT TERM
if command -v wmctrl >/dev/null; then
    for _ in $(seq 60); do
        sleep 1
        wmctrl -r RViz -b add,maximized_vert,maximized_horz 2>/dev/null && break
    done
fi
wait $r; wait $r
