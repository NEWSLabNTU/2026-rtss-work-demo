# ---- The booth: the whole demo across laptop, Orin and the NXP board ---------------
# Run on the AGX Orin. tools/booth/booth.sh does the work: each part is a systemd
# --user unit rtss-<part> on its host (the laptop over ssh), started in dependency
# order with each step waited for, and stopped in reverse. docs/booth.md is the
# booth checklist (cables, first start, recovery).
set working-directory := '..'
set default-list   # `just <module>` lists the module's recipes (the convention: justfile)

# ---- The demo, one command each (tools/booth/demo.sh) -------------------------------
# Each act: preflight, clean both hosts (a healthy CARLA is kept), bring-up, the act with
# cue lines, its result and verdict. Ctrl-C stops everything on the laptop and the Orin.

# The vehicle leaves its ODD; nobody answers; the island's comfortable stop.
odd-exit:
    tools/booth/demo.sh odd-exit

# The main computer freezes (Autoware and its heartbeat); the island stops the car.
hpc-cutoff:
    tools/booth/demo.sh hpc-cutoff

# Autoware's planning hangs while the rest runs on; the island stops the car.
planner-hang:
    tools/booth/demo.sh planner-hang

# The acts in a loop, no Enter between them (default: all three); Ctrl-C ends it.
loop *acts:
    tools/booth/demo.sh loop {{acts}}

# Everything up and checked, no act: the next act starts at once (before a session).
prepare:
    tools/booth/demo.sh prepare

# Stop everything on both hosts, CARLA included, and end dangling processes.
clean:
    tools/booth/demo.sh clean

# The safety island: USB leads, the flashed image against the booth ELF, the zenoh link.
board-check:
    tools/booth/demo.sh board-check

# Build (if needed) and flash the booth image; stops the island gateway first. Asks first.
[confirm("Flash the island booth image onto the MR-CANHUBK344?")]
board-flash:
    tools/booth/booth.sh island-flash

# The pitch's live act: the HPC cut-off.
pitch:
    tools/booth/demo.sh hpc-cutoff

# The safety island's messages, live, one line per change (subscribes only: safe beside an act).
island-watch:
    just l3 _host "source demo/l3/container/bin/l3-env; exec python3 -u tools/booth/island_watch.py"

# ---- The parts (tools/booth/booth.sh) ------------------------------------------------
# The whole demo: router, island, CARLA, Autoware, acb, views (waits for each).
up:
    tools/booth/booth.sh up

# Stop everything, in reverse order, on both hosts.
down:
    tools/booth/booth.sh down

# Units, ports, the island's nodes and /clock.
status:
    tools/booth/booth.sh status

# Laptop: CARLA, its router, the scenario side, acb + agent, the CARLA view.
carla-up:
    tools/booth/booth.sh carla-up

carla-down:
    tools/booth/booth.sh carla-down

# Orin: the router, Autoware (just carla ego-orin), takeover_demo, RViz.
autoware-up:
    tools/booth/booth.sh autoware-up

autoware-down:
    tools/booth/booth.sh autoware-down

# The board: the island gateway, a hardware reset, the island's nodes on the graph.
island-up:
    tools/booth/booth.sh island-up

island-down:
    tools/booth/booth.sh island-down

# Build (if needed) and flash the island's booth image (the gate image plus the LEDs). Asks first.
[confirm("Flash the island booth image onto the MR-CANHUBK344?")]
island-flash:
    tools/booth/booth.sh island-flash

# One SSv2 scenario (a path in both checkouts): the takeover nodes restarted on its ODD,
# then the act on the laptop. One per ego start.
scenario xosc="demo/carla/scenarios/town01_island_takeover.xosc":
    tools/booth/booth.sh scenario {{xosc}}

# HPC loss by hand: the availability gate stops (SIGSTOP); the island alone detects it.
hpc-loss:
    tools/booth/booth.sh hpc-loss

# The gate resumes (SIGCONT). The island's loss latch holds until the board resets.
hpc-restore:
    tools/booth/booth.sh hpc-restore

# Inject or clear a fault by hand, through rtss-act (the scenario's path):
# hpc-lost (S1: Autoware + heartbeat frozen), planner-stuck (S3b: the planning
# containers frozen), planner-stuck-silent (S3b with Autoware's topic monitors
# frozen too), clear (thaw all; `booth down` runs it first).
fault verb:
    tools/booth/booth.sh fault {{verb}}

# The driver takes over, once (the booth's takeover button; the board's SW1 is not wired in the booth).
takeover:
    tools/booth/booth.sh takeover

# The log of one part, e.g. `just booth logs ego -f`.
logs part *args:
    tools/booth/booth.sh logs {{part}} {{args}}
