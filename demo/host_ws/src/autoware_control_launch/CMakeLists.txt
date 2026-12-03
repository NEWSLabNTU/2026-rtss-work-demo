cmake_minimum_required(VERSION 3.14)
# aw-2.1: overlay-shadow of Autoware 2.1.0's autoware_control_launch (the package 2.x
# renamed tier4_control_launch to): its launch/ copied from
# /opt/autoware/2.1.0/share/autoware_control_launch, identical except
# launch/command_gate/command_gate.launch.xml, where vehicle_cmd_gate's emergency hazard
# input reads the argument emergency_hazard_lights_cmd (default: island_restamp's
# /system/emergency/hazard_lights_cmd_restamped), as ../tier4_control_launch does on 1.5.0
# (phase9-W9). The whole launch/ is copied because find-pkg-share resolves to this
# package's share, so every file the package's launch files include must be here.
# Built only against 2.1.0 (just l3::host-ws skips it for 1.5.0).
project(autoware_control_launch)
find_package(ament_cmake REQUIRED)
install(DIRECTORY launch DESTINATION share/${PROJECT_NAME})
ament_package()
