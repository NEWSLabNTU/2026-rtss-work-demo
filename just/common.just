# Variables every module shares (imported, so each module sees them).
ISLAND := "third-party/safety-island"
# The nano-ros tree the island pins (just l3 island-qemu asks its CLI for QEMU).
NROS_ROOT := justfile_directory() / ISLAND / "third-party/nano-ros"
# RViz needs an X display; the demo box runs TurboVNC on :1 (`vncserver :1`).
VNC_DISPLAY := env("VNC_DISPLAY", ":1")
# The Autoware release the Orin side runs on: 2.1.0 (the platform, the default) or 1.5.0 (the fallback).
#   AUTOWARE_VERSION=2.1.0 just l3 host-ws          the overlay, built against 2.1.0
#   AUTOWARE_VERSION=2.1.0 just carla ego-orin      Autoware 2.1.0 (and just carla takeover)
# Each release has its own host overlay: the demo's launch shadows differ per release
# (tier4_control_launch on 1.5.0, autoware_control_launch on 2.1.0; tier4_system_launch's
# system.launch.xml per release, see its CMakeLists.txt).
AUTOWARE_VERSION := env("AUTOWARE_VERSION", "2.1.0")
AUTOWARE_PREFIX := if AUTOWARE_VERSION == "1.5.0" { "/opt/autoware/1.5.0" } else if AUTOWARE_VERSION == "2.1.0" { "/opt/autoware/2.1.0" } else { error("AUTOWARE_VERSION is 1.5.0 or 2.1.0, not " + AUTOWARE_VERSION) }
# The host overlay (demo packages + takeover_demo), built by just l3 host-ws; carla sources it.
# 1.5.0 keeps the booth's path; 2.1.0 builds into build/l3-host-ws-2.1.0.
L3_HOST_WS := if AUTOWARE_VERSION == "1.5.0" { "build/l3-host-ws" } else { "build/l3-host-ws-" + AUTOWARE_VERSION }
# The overlay's packages that belong to the other release (colcon --packages-skip).
L3_HOST_WS_SKIP := if AUTOWARE_VERSION == "1.5.0" { "autoware_control_launch" } else { "tier4_control_launch" }
# The GPU NDT's own workspace (just l3 cuda-ndt): install-<AUTOWARE_VERSION>/ in the submodule
CUDA_NDT := justfile_directory() / "third-party/cuda_ndt_matcher"
