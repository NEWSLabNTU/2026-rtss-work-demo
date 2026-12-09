# The booth: laptop + AGX Orin + NXP board

Three machines, started and stopped from the **Orin** with `just booth <recipe>`
(tools/booth/booth.sh). Each part is a systemd user unit `rtss-<part>` on its
host, so `just booth down` stops everything, logs go to `build/booth/<part>.log` on its host, and nothing
needs a terminal left open.

| host | runs | units |
| --- | --- | --- |
| laptop `192.168.71.1` (x86, RTX 4070) | CARLA 1.0 (legacy profile: 0.9.16), a zenoh router linked to the Orin's, scensim's scenario side (Cyclone domain 9), acb_bridge + vehicle agent, the CARLA view on `:1` | `carla-server router carla-sim acb carla-view` |
| AGX Orin `192.168.71.2` | the stock zenoh router `:7447`, Autoware 2.1.0 (legacy profile: 1.5.0; `just carla ego-orin`), takeover_demo, RViz on `:1`, the island gateway (serial) | `router island-gateway ego takeover rviz act` |
| NXP MR-CANHUBK344 | the safety island (Zephyr + nano-ros), on the zenoh link | (firmware; reset over SWD) |

## Preparing the desk

![The booth table](figures/booth_table.jpg)

Left to right: the laptop (CARLA), the Orin's screen with RViz (Autoware), the keyboard,
the Orin, and the NXP board beside it. The board is flashed beforehand and keeps its image
across power cycles; it needs no command to start.

1. **Network.** The laptop and the Orin on the direct Ethernet cable. The laptop is
   `192.168.71.1/24` (NM connection "rtss"), the Orin `192.168.71.2/24` (`eno1`). chrony on
   the Orin follows the laptop.
2. **Board power** on **P27**. The island boots and waits for the zenoh router.
3. **Board to Orin, two USB leads** from the board's **P6 (DCD-LZ)**, both into the Orin:
   - the **FT232R** serial lead: the zenoh link at 921,600 Bd (`/dev/ttyUSB0`);
   - the **MCU-LINK**: the hardware reset before each act (after an MRM the island stays
     latched until it reboots), the flash and the health check.
4. **Displays.** The Orin's `:1` (TurboVNC) shows RViz, the laptop's `:1` shows the CARLA
   chase view. Both machines logged in.
5. **Check:** `just booth board-check` on the Orin. It reports the two leads, compares the
   board's flash with the booth image over SWD (attached: the island is not halted or
   reset), and checks that the island's `/mrm_handler` appears on the ROS graph:

   ```
   [booth] serial lead (FT232R): present
   [booth] MCU-LINK: present
   [booth] booth image here: 18b3c34ecf4e
   [booth] firmware: the booth image (board_image: flash matches zephyr.elf ...)
   [booth] zenoh link: the island's /mrm_handler is on the graph
   [booth] board: HEALTHY
   ```

   If the firmware is not the booth image: `just booth board-flash` (asks first; it stops the
   island gateway itself, builds the image if needed and retries the known FAULT ACK flake).

## Running the demo

Every command runs on the **Orin**, in `~/2026-rtss-work-demo` (or over
`ssh -t jetson@192.168.71.2 'cd 2026-rtss-work-demo && just booth <act>'`). One command per act:

```sh
just booth odd-exit       # the vehicle leaves its ODD, nobody answers: the island's comfortable stop
just booth hpc-cutoff     # the main computer freezes: the island stops the car (also: just booth pitch)
just booth planner-hang   # Autoware's planning hangs: the island stops the car
just booth loop           # the three in turn, round after round, no Enter between (Ctrl-C ends it)
just booth loop odd-exit  # one act, over and over
```

The loop shows each stopped car for 15 s (`DEMO_LOOP_PAUSE`), then cleans up and starts the next
act. Each act's scenario ends 10 s (simulated) after the car stops (`BOOTH_END_HOLD`), so the verdict
follows the stop.

Each runs every step (tools/booth/demo.sh):

1. **Preflight.** The laptop answers. Both board leads are on the Orin. The laptop's checkout is
   fast-forwarded to the Orin's commit. The displays exist, and the clocks agree.
2. **Clean.** Every `rtss-*` unit on both hosts is stopped, and frozen processes are thawed.
   Dangling demo processes outside the units are ended (tools/booth/reap.sh), and the demo's
   ports are free. A running CARLA is kept if it answers RPC with Town01; otherwise it
   restarts too.
3. **Bring-up.** The router comes up, then the island (reset, `/mrm_handler`), Autoware, the
   takeover nodes and RViz. On the laptop, the scenario side, acb (`/clock`) and the chase view
   follow. In the chase view, drag to orbit and tilt, scroll to zoom, and right-click or press R
   to reset the view. A failed bring-up cleans again (CARLA restarts only if it is unhealthy) and retries once.
4. **The act.** The island is reset and the takeover nodes are fresh. The scenario then runs on
   the laptop, and a cue line marks each phase, timed from the command:
   ```
   [1:21] planner running: the car is about to drive   <- the demo screen
   [1:36] FAULT: Autoware's planning frozen; the rest runs on
   [1:36] island: emergency stop, its braking command passes to the car
   [1:39] island: standstill
   result: the island detected the fault 329 ms after the last good input; ...
   [2:47] scenario verdict: PASS
   ```
5. **After.** The booth stays up, so the stopped car stays on the screens. Press **Enter** to
   leave it running; the next act cleans it up. Press **Ctrl-C** to stop everything but CARLA.

**Ctrl-C at any point** stops everything on the laptop and the Orin except CARLA, which the next
act reuses (`just booth clean` stops CARLA too). It thaws
any frozen process and ends dangling ones, and takes about 40 s. A second Ctrl-C does not cut
it short.

Measured on 2026-12-05:

| start state | to standstill | to verdict |
| --- | --- | --- |
| prepared (`just booth prepare` beforehand) | 1:39 | 2:47 |
| previous act's booth, CARLA kept | 3:05 | 4:10 |
| everything stopped | 2:58 | 4:06 |

For a timed slot, run `just booth prepare` (about 1.5 min) before the session. The act then
skips steps 2 and 3: the car drives at about 1:20, and the island stops it about 15 s later.
`just booth clean` stops everything without running an act. Evidence of each act goes to
`build/demo/<time>-<act>/`.

Parts alone, for diagnosis:

```sh
just booth status                              # every unit, the ports, the island's nodes, /clock
just booth logs ego -f                         # build/booth/<part>.log on its host (ego, takeover, island-gateway, acb, carla-sim, scenario, ...)
just booth up / just booth down                # everything, without an act
just booth island-up / autoware-up / carla-up  # one part, waiting for its readiness (and -down)
just booth scenario <xosc>                     # one scenario on the up booth (one per ego start)
```

## Order, and why

1. The Orin router `:7447`: the island gateway, Autoware and the laptop router all dial it.
2. The island gateway, then a **hardware reset** of the board (`pyocd reset -t s32k344 -m hw`):
   the board dials once at boot, so the router must be listening first.
3. CARLA on the laptop (slow to start; begun early).
4. Autoware on the Orin, until play_launch prints `Startup complete`; then takeover_demo and RViz.
5. The laptop router (linked to the Orin), the scenario side (relay 5560), then acb: `/clock` appears.
6. The CARLA view.

## When something is wrong

| symptom | look at |
| --- | --- |
| no `/mrm_handler` after island-up | `just booth logs island-gateway`; board power; nothing else holding `ttyUSB0`. Reflash with `just booth island-flash`. |
| `no /dev/ttyUSB0` | the FT232R lead on P6; replug; `dmesg | tail` |
| pyocd: "No available debug probes" | the MCU-LINK lead; the udev rule (`./setup.sh orin udev-mculink`) |
| flash fails with a FAULT ACK | `pyocd erase -t s32k344 --sector 0x0041a000`, flash again. Never `pyocd erase --chip`. |
| no `/clock` | `just booth logs acb`, `just booth logs carla-sim`; the laptop router's link (`ss -tn | grep 192.168.71.2:7447` on the laptop) |
| Autoware never reaches `Startup complete` | `just booth logs ego`; `~/autoware_data` present (`./setup.sh orin autoware-data`) |

## A fresh machine

docs/setup.md: prerequisites, then `./setup.sh laptop` on the laptop, `./setup.sh orin` on
the Orin, and `./setup.sh <host> --check` to verify. Flash the board once: `just booth island-flash`.

## Platform: CARLA 1.0 + Autoware 2.1.0 (the default), and the fallback

```sh
just booth up                                # CARLA 1.0 (Medium) + Autoware 2.1.0
BOOTH_PROFILE=legacy just booth up           # the fallback: CARLA 0.9.16 + Autoware 1.5.0
```

The recipes default to `CARLA_VERSION=1.0`, `AUTOWARE_VERSION=2.1.0`,
`VEHICLE_MODEL=tesla_model3_carla_1_0` (CARLA 1.0's body) and scensim main in
~/scensim-carla10 on both hosts. `BOOTH_PROFILE=legacy` switches all four back (v0.2.1's
~/scensim); any of them set by hand wins. All three acts and a proof run pass on the
platform (2026-12-03, `build/proof/1203-c10-aw21/`) and on the fallback (`build/proof/1203/`).

What the platform needs (the fallback needs the steps for 1.5.0, 0.9.16 and ~/scensim):
- Orin: `./setup.sh orin scensim-main` (scensim main in ~/scensim-carla10: the 1.0 vehicle model),
  `autoware-fixes` (2.1.0's fix overlay), `autoware-engines` (CenterPoint's TensorRT engines).
- Laptop: CARLA 1.0 + AdditionalMaps in ~/carla-1.0 and scensim main built with
  `--features carla-10` in ~/scensim-carla10 (see demo/carla/README.md, "CARLA 1.0").
- GPU: CARLA 1.0 runs alone on the laptop's 8 GB (Medium 6.2 GB steady, 6.7 GB peak),
  booted straight into Town01_Opt (just carla server writes the per-user Engine.ini each start).
- LiDAR: 64 channels on 1.0 (128 misses the 50 ms step at p95; CenterPoint still finds a
  parked car at ~41 m in the tracker; tools/eval/detect_log.py, build/perception/).

Perception (both profiles): CenterPoint is the LiDAR detector when its engine exists
(`LIDAR_DETECTION_MODEL=clustering` for the old one).
