# Running the booth

This page is for the operator. It assumes both hosts passed `./setup.sh <host> --check`
(docs/setup.md) and the board is flashed (below). Run every command **on the Orin**, from
`~/2026-rtss-work-demo`. `tools/booth/booth.sh` does the work. Each part of the demo runs as a
systemd user unit `rtss-<part>` on its host, and the laptop's parts are started over ssh. Nothing
needs a terminal left open.

## One command per act

```sh
just booth odd-exit | hpc-cutoff | planner-hang   # clean, bring up, run the act, print the result
just booth prepare                                # bring up ahead; the next act starts at once
just booth board-check                            # leads, flashed image, zenoh link
```

Each act cleans both hosts first (a healthy CARLA and its view are kept), and Ctrl-C stops everything but CARLA and its view (`just booth clean` stops them too). The
desk, the steps and the timings are in docs/booth.md. The rest of this page covers the parts
underneath.

## Start, check, stop

```sh
just booth up        # router, island, CARLA, Autoware, takeover nodes, RViz, acb, chase view
just booth status    # every rtss-* unit on both hosts, the ports, the island's nodes, /clock
just booth down      # everything, in reverse order, on both hosts
```

`just booth up` starts the parts in dependency order and waits for each one:

1. the zenoh router on the Orin (`:7447`);
2. the island gateway (serial link), then a hardware reset of the board, until
   `/mrm_handler` is on the ROS graph;
3. CARLA on the laptop (started early because it is slow);
4. Autoware on the Orin, until play_launch prints `Startup complete` (restarted up to three
   times if the planner misses the map), then the takeover nodes and RViz;
5. the laptop's router, the scenario side, then acb, until `/clock` is published;
6. the chase view on the laptop.

If a part fails, `just booth up` prints the tail of that part's log and stops. Fix the cause
and run `just booth up` again: parts that are already running are left alone.

## The acts

One scenario per ego start. Each `just booth scenario` restarts the takeover nodes and resets
the board, so no island state carries over, but the ego (Autoware and the CARLA side) must be
restarted between scenarios:

```sh
just booth autoware-down && just booth carla-down && just booth up
```

### Act a: the driver takes over

```sh
just booth scenario                  # default: demo/carla/scenarios/town01_island_takeover.xosc
```

The car drives itself along the Town01 straight. When it leaves the scenario's ODD (at x 240),
the island raises a takeover request: the LED blinks amber and the HUD counts down the 10 s
window. Within that window, give the driver's response:

```sh
just booth takeover                  # in a second terminal on the Orin
```

The car goes to MANUAL and a scripted driver in acb holds the lane to the route's goal. If
nobody answers within 10 s, the act turns into act b.

### Act b: no driver, comfortable stop

```sh
just booth scenario demo/carla/scenarios/town01_island_odd.xosc
```

Same road, same ODD. Nobody answers the takeover request. When the 10 s window expires the
island starts a comfortable stop (LED amber, steady): it lowers the velocity limit and
Autoware's planner brakes the car to a stop (LED red, steady).

### Encore: the main computer freezes

```sh
just booth scenario demo/carla/scenarios/town01_island_encore.xosc
```

No ODD this time. At x 285 the scenario itself "freezes" the main computer: the Orin's
availability gate, which publishes Autoware's availability heartbeat to the island, is stopped
with SIGSTOP. The island sees the heartbeat stop and takes an emergency stop on its own (LED red,
blinking, then red steady). The same fault by hand, while any scenario is driving:

```sh
just booth hpc-loss                  # SIGSTOP the availability gate
just booth hpc-restore               # SIGCONT it; the island stays latched until the board resets
```

The next `just booth scenario` resets the board, and `just booth down` resumes the gate before
it stops it.

### L4 acts: the main computer lost (S1), the planner stuck (S3b)

```sh
just booth scenario demo/carla/scenarios/town01_island_hpc_lost.xosc        # S1
just booth scenario demo/carla/scenarios/town01_island_planner_stuck.xosc   # S3b
```

No driver to ask. S1 freezes all of Autoware and its heartbeat; S3b freezes only the planner,
while the heartbeat lives on. Either way the island notices by itself and takes an emergency
stop, and the laptop's command gate passes the island's commands to the car. One act per
`booth up`. Design, faults by hand (`just booth fault ...`) and timing: docs/l4-scenarios.md.

## Profiles

```sh
just booth up                        # default: CARLA 1.0 (Town01_Opt) + Autoware 2.1.0 + scensim main
BOOTH_PROFILE=legacy just booth up   # fallback: CARLA 0.9.16 + Autoware 1.5.0 + scensim v0.2.1
```

Use the same `BOOTH_PROFILE` for every `just booth` command of a session (`scenario` included).
The profile sets `CARLA_VERSION`, `AUTOWARE_VERSION`, `VEHICLE_MODEL` and the Orin's scensim
directory; any of them set by hand wins. Both profiles use CenterPoint as the LiDAR detector when
its TensorRT engine is installed (`LIDAR_DETECTION_MODEL=clustering` for the older
clustering-based detector). Other settings read by booth.sh are listed in its header
(`BOOTH_LAPTOP`, `BOOTH_VIEW=0` for no chase view, `BOOTH_XOSC`, ...).

## Parts one at a time

```sh
just booth island-up       / just booth island-down     # gateway + board reset + island nodes check
just booth autoware-up     / just booth autoware-down   # router + Autoware + takeover nodes + RViz
just booth carla-up        / just booth carla-down      # laptop: CARLA, router, scenario side, acb, view
```

## Logs and results

| what | where |
| --- | --- |
| each part's output | `build/booth/<part>.log` on the host that runs it (the previous run's as `.1`) |
| read a log from the Orin | `just booth logs <part>`, or `just booth logs <part> -f` to follow |
| scenario results | on the laptop: `~/rtss-runs/<MMDD-HHMMSS>/` (SSv2's output; the junit verdict is under `scenario_test_runner/`) |

Parts on the Orin: `router island-gateway ego takeover rviz act`.
Parts on the laptop: `carla-server router carla-sim acb carla-view`.

## The board image (LEDs)

The LEDs and buttons are in the island's **booth image** (the gate image plus the snippet
`island-booth`: `CONFIG_ISLAND_LED=y`, `CONFIG_ISLAND_BUTTONS=y`). `just booth island-flash`
builds it if needed and flashes it; the gateway must be down, and nothing else may hold the probe:

```sh
just booth island-down
just booth island-flash
just booth island-up
```

`just island board-buttons` checks SW1/SW2 on a running booth image (Ctrl-C to stop; no act may
be running, it needs the probe). The buttons are read by the evaluation's act driver
(`RB_TRIGGER=board tools/eval/run-board.sh ...`, demo/carla/README.md section C6), not by
`just booth`: at the booth, the takeover is `just booth takeover`.

Never run `pyocd erase --chip`. If a flash fails with a FAULT ACK, see docs/booth.md.

## Something is wrong

docs/booth.md has the cables, the start order and a symptom table. The traps found while building
the demo, with their fixes, are numbered in demo/carla/README.md and demo/l3/README.md.
