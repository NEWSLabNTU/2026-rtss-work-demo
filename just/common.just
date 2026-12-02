# Variables every module shares (imported, so each module sees them).
ISLAND := "third-party/safety-island"
# The nano-ros tree the island pins (l3::island-qemu asks its CLI for QEMU).
NROS_ROOT := justfile_directory() / ISLAND / "third-party/nano-ros"
# RViz needs an X display; the demo box runs TurboVNC on :1 (`vncserver :1`).
VNC_DISPLAY := env("VNC_DISPLAY", ":1")
# The host overlay (demo packages + takeover_demo), built by l3::host-ws; carla sources it.
L3_HOST_WS := "build/l3-host-ws"
