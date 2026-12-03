# The booth: laptop + AGX Orin + NXP board

Three machines, started and stopped from the **Orin** with `just booth-*`
(tools/booth/booth.sh). Each part is a systemd user unit `rtss-<part>` on its
host, so `just booth down` stops everything, logs go to `build/booth/<part>.log` on its host, and nothing
needs a terminal left open.

| host | runs | units |
| --- | --- | --- |
| laptop `192.168.71.1` (x86, RTX 4070) | CARLA 0.9.16, a zenoh router linked to the Orin's, scensim's scenario side (Cyclone domain 9), acb_bridge + vehicle agent, the CARLA view on `:1` | `carla-server router carla-sim acb carla-view` |
| AGX Orin `192.168.71.2` | the stock zenoh router `:7447`, Autoware 1.5.0 (`just carla ego-orin`), takeover_demo, RViz on `:1`, the island gateway (serial) | `router island-gateway ego takeover rviz act` |
| NXP MR-CANHUBK344 | the safety island (Zephyr + nano-ros), on the zenoh link | (firmware; reset over SWD) |

## Cables

1. Laptop and Orin on the direct Ethernet cable. The laptop is `192.168.71.1/24` (NM
   connection "rtss"), the Orin is `192.168.71.2/24` (`eno1`). chrony on the Orin
   follows the laptop.
2. NXP board power on **P27**.
3. NXP **P6 (DCD-LZ)** to the Orin, both leads: the **FT232R** serial cable
   (`/dev/serial/by-id/usb-FTDI_FT232R_USB_UART_B001UCTE-if00-port0`, the zenoh link at
   921,600) and the **MCU-LINK** (flash, reset, SWD readout).
4. Displays: the Orin's `:1` shows RViz, the laptop's `:1` shows the CARLA view.

Check: `ls /dev/serial/by-id/` on the Orin lists the FTDI and the MCU-LINK, and
`ping 192.168.71.1` answers.

## Run

```sh
cd ~/2026-rtss-work-demo
just booth up                 # router, island, CARLA, Autoware, takeover, RViz, acb, view
just booth scenario           # act a (town01_island_takeover); one scenario per ego start
just booth status
just booth down               # everything, in reverse
```

Parts alone (each waits for its own readiness):

```sh
just booth island-up / just booth island-down       # gateway + board reset + /mrm_handler on the graph
just booth autoware-up / just booth autoware-down   # router + Autoware ("Startup complete") + takeover + RViz
just booth carla-up / just booth carla-down         # laptop: CARLA (2000) + router + just carla sim (5560) + acb (/clock) + view
just booth island-flash                        # build if needed, flash the gate image (asks first; gateway must be down)
just booth logs ego -f                         # build/booth/<part>.log on its host (ego, takeover, island-gateway, acb, just carla sim, ...)
```

Between scenarios, restart the ego side: one scenario per ego start (scensim G64).

```sh
just booth autoware-down && just booth carla-down && just booth up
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
| pyocd: "No available debug probes" | the MCU-LINK lead; the udev rule (`./setup.sh --run udev-mculink`) |
| flash fails with a FAULT ACK | `pyocd erase -t s32k344 --sector 0x0041a000`, flash again. Never `pyocd erase --chip`. |
| no `/clock` | `just booth logs acb`, `just booth logs just carla sim`; the laptop router's link (`ss -tn | grep 192.168.71.2:7447` on the laptop) |
| Autoware never reaches `Startup complete` | `just booth logs ego`; `~/autoware_data` present (`./setup.sh --run autoware-data`) |

## A fresh machine

```sh
git clone https://github.com/NEWSLabNTU/2026-rtss-work-demo.git && cd 2026-rtss-work-demo
./setup.sh            # what is missing on this host (role from the CPU: aarch64 = orin, x86_64 = laptop)
./setup.sh --run      # install it (asks for sudo); log out and back in after the first run
```

The Orin also needs the laptop reachable (`ssh user@192.168.71.1` with a key) for the map copy
and for `booth-*`. Flash the board once: `just booth island-flash`.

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
- Orin: `./setup.sh --run scensim-main` (scensim main in ~/scensim-carla10: the 1.0 vehicle model),
  `autoware-fixes` (2.1.0's fix overlay), `autoware-engines` (CenterPoint's TensorRT engines).
- Laptop: CARLA 1.0 + AdditionalMaps in ~/carla-1.0 and scensim main built with
  `--features carla-10` in ~/scensim-carla10 (see demo/carla/README.md, "CARLA 1.0").
- GPU: CARLA 1.0 runs alone on the laptop's 8 GB (Medium 6.2 GB steady, 6.7 GB peak),
  booted straight into Town01_Opt (just carla server writes the per-user Engine.ini each start).
- LiDAR: 64 channels on 1.0 (128 misses the 50 ms step at p95; CenterPoint still finds a
  parked car at ~41 m in the tracker; tools/eval/detect_log.py, build/perception/).

Perception (both profiles): CenterPoint is the LiDAR detector when its engine exists
(`LIDAR_DETECTION_MODEL=clustering` for the old one).
