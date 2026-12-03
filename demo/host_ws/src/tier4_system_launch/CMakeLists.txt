cmake_minimum_required(VERSION 3.14)
# Overlay-shadow of the installed tier4_system_launch: identical except the
# MRM operator/handler includes are removed (the safety island provides MRM).
#
# One system.launch.xml per Autoware release, installed as launch/system.launch.xml:
#   launch/system.launch.xml        Autoware 1.5.0 (the booth's)
#   launch-2.1.0/system.launch.xml  Autoware 2.1.0 (no service_log_checker; the
#                                   aggregator's and hazard_status_converter's 2.1.0
#                                   parameters)
# AUTOWARE_RELEASE (just l3::host-ws passes -DAUTOWARE_RELEASE=<AUTOWARE_VERSION>) picks
# one; unset (the L3 image's build), it is 2.1.0 when autoware_control_config (2.x only)
# is found, else 1.5.0.
project(tier4_system_launch)
find_package(ament_cmake REQUIRED)
if(NOT AUTOWARE_RELEASE)
  find_package(autoware_control_config QUIET)
  if(autoware_control_config_FOUND)
    set(AUTOWARE_RELEASE 2.1.0)
  else()
    set(AUTOWARE_RELEASE 1.5.0)
  endif()
endif()
if(AUTOWARE_RELEASE STREQUAL "1.5.0")
  install(DIRECTORY launch DESTINATION share/${PROJECT_NAME})
elseif(AUTOWARE_RELEASE STREQUAL "2.1.0")
  install(DIRECTORY launch-2.1.0/ DESTINATION share/${PROJECT_NAME}/launch)
else()
  message(FATAL_ERROR "tier4_system_launch: AUTOWARE_RELEASE is 1.5.0 or 2.1.0, not ${AUTOWARE_RELEASE}")
endif()
message(STATUS "tier4_system_launch: system.launch.xml for Autoware ${AUTOWARE_RELEASE}")
install(DIRECTORY config DESTINATION share/${PROJECT_NAME})
ament_package()
