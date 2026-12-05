cmake_minimum_required(VERSION 3.14)
# Overlay-shadow of the installed autoware_ndt_scan_matcher: Autoware's localization
# launch includes $(find-pkg-share autoware_ndt_scan_matcher)/launch/ndt_scan_matcher.launch.xml,
# and this overlay's copy (sourced after Autoware, so it wins) starts the GPU NDT of
# third-party/cuda_ndt_matcher (cuda_ndt_matcher, the same topics, services and
# parameters) in the stock node's place, under the stock node's name.
#
# NDT_IMPL=stock in the environment of the launch runs the stock node instead: its
# executable is linked here from the Autoware release (AUTOWARE_PREFIX) this overlay is
# built against, since launch_ros finds an executable under the package's own prefix.
project(autoware_ndt_scan_matcher)
find_package(ament_cmake REQUIRED)
if(NOT AUTOWARE_PREFIX)
  set(AUTOWARE_PREFIX "$ENV{AUTOWARE_PREFIX}")
endif()
if(NOT AUTOWARE_PREFIX)
  set(AUTOWARE_PREFIX "/opt/autoware/${AUTOWARE_RELEASE}")
endif()
set(STOCK "${AUTOWARE_PREFIX}/lib/autoware_ndt_scan_matcher/autoware_ndt_scan_matcher_node")
if(NOT EXISTS "${STOCK}")
  message(FATAL_ERROR "autoware_ndt_scan_matcher (shadow): no stock node at ${STOCK}")
endif()
install(CODE "
  file(MAKE_DIRECTORY \"\${CMAKE_INSTALL_PREFIX}/lib/${PROJECT_NAME}\")
  execute_process(COMMAND \${CMAKE_COMMAND} -E create_symlink \"${STOCK}\"
    \"\${CMAKE_INSTALL_PREFIX}/lib/${PROJECT_NAME}/autoware_ndt_scan_matcher_node\")
")
install(DIRECTORY launch DESTINATION share/${PROJECT_NAME})
message(STATUS "autoware_ndt_scan_matcher (shadow): cuda_ndt_matcher; NDT_IMPL=stock -> ${STOCK}")
ament_package()
