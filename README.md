# A safety island for automated driving (RTSS@Work 2026 demo)

An automated car needs a fallback that still works when its main computer does not. This demo
shows one: a **safety island**, a small microcontroller board (NXP MR-CANHUBK344, S32K344) that
runs Autoware's own minimal-risk-maneuver (MRM) nodes, ported to Zephyr with
[nano-ros](https://github.com/NEWSLabNTU/nano-ros). It watches the main computer, an NVIDIA AGX
Orin running Autoware 2.1.0 with CenterPoint LiDAR perception, while that computer drives a car
in the CARLA 1.0 simulator on a laptop. When the car leaves its operational design domain (ODD),
the island asks the driver to take over. When nobody answers, or when the main computer stops
responding, the island brings the car to a stop by itself. This is an L3 system: a human driver
is the first fallback, and the island is the last.

The island itself is [NEWSLabNTU/2026-rtss-safety-island](https://github.com/NEWSLabNTU/2026-rtss-safety-island),
included here as the submodule `third-party/safety-island`. This repository holds everything
around it: the host setup, the Autoware overlay, the takeover nodes, the CARLA scenarios, the
booth scripts and the evaluation.

## What you see at the booth

| screen / device | shows |
| --- | --- |
| **laptop**: CARLA chase view | the car from behind, with a HUD: the takeover state and its countdown, the island's state with the board's LED colour, speed, control mode, pedals |
| **Orin**: RViz | Autoware's own view, plus the booth overlay: the ODD polygon, a state label, and the island's LED mirrored |
| **the board**: RGB LED | the island's state, read off the board itself (table below); the CAN LED0 blinks at 1 Hz while the island runs |

| LED | island state | meaning |
| --- | --- | --- |
| blue, steady | booting | starting |
| blue, blinking 1 Hz | INIT | waiting for Autoware's inputs |
| green, steady | NORMAL | the car drives itself, the island watches |
| amber, blinking 2.5 Hz | NORMAL, takeover requested | driver, take over |
| amber, steady | MRM: comfortable stop | stopping gently |
| red, blinking 2.5 Hz | MRM: emergency stop | emergency stop |
| red, steady | MRM succeeded | stopped, safe |
| magenta, blinking | MRM failed | the stop failed |
| CAN LED0 frozen | - | the island's handler is stuck |

The LEDs need the island's booth image, which `just booth island-flash` installs (docs/usage.md, "The board image").

## The acts

All three run on the same straight road in CARLA's Town01.

- **Act a: the driver takes over.** The car leaves its ODD. The island raises a takeover request
  (amber blinking) with a 10 s window. The driver answers, the car goes to manual control and
  drives on to its goal.
- **Act b: no driver.** Same road, same ODD exit, but nobody answers. When the 10 s window
  expires, the island starts a **comfortable stop** (amber steady): it lowers the velocity limit
  and Autoware brakes the car gently to a standstill (red steady).
- **Encore: the main computer freezes.** While the car drives, the process that sends the main
  computer's availability heartbeat to the island is frozen (SIGSTOP). Autoware still looks
  fine from the inside, but the island sees the heartbeat stop and takes an **emergency stop**
  on its own (red blinking, then red steady).

## Architecture

```
 laptop (x86_64, 192.168.71.1)                 AGX Orin (192.168.71.2)                        NXP MR-CANHUBK344
+-----------------------------------+        +---------------------------------------+      +-------------------------+
| CARLA 1.0 server (Town01_Opt)     |        | zenoh router :7447                    |      | safety island           |
| scensim: SSv2 scenario side       |        | Autoware 2.1.0 (CenterPoint LiDAR),   |      | Zephyr + nano-ros       |
| acb_bridge + vehicle agent        |        |   its stock MRM nodes disabled        |      | mrm_handler             |
|   (publishes /clock, sensors)     |Ethernet| takeover nodes: availability gate,    |serial| comfortable stop op.    |
| zenoh router (linked to Orin's)   |<------>|   ODD monitor, takeover HMI, viz      |<---->| emergency stop op.      |
| chase view + HUD on display :1    | rmw_   | island gateway router :7449           | zenoh| RGB LED, SW1/SW2        |
|                                   | zenoh  | RViz on display :1                    | -pico|                         |
+-----------------------------------+        +---------------------------------------+ 921600+-------------------------+
                                                                                  (FT232R on P6; MCU-LINK for flash/reset)
```

- **Laptop to Orin:** a direct Ethernet cable, static addresses `192.168.71.1` (laptop) and
  `192.168.71.2` (Orin). Autoware, the takeover nodes and the vehicle bridge talk ROS 2 over
  `rmw_zenoh_cpp` on domain 10, through the two linked zenoh routers. The scenario side stays on
  its own Cyclone DDS domain on the laptop.
- **Orin to board:** a serial link (FT232R, 921,600 baud). The island is a zenoh-pico client
  of a gateway router on the Orin, so it joins Autoware's domain 10 directly, with no bridge.
  The MCU-LINK probe on the same cable flashes and resets the board.
- The island is the only MRM path: the demo's Autoware overlay does not start Autoware's own
  `mrm_handler` and MRM operators.

Design: docs/design/carla-island-demo.md. Topic contract: the island's
`src/safety_island_bringup/launch/safety_island.contract.yaml`.

## Requirements

| | laptop | Orin | board |
| --- | --- | --- | --- |
| hardware | x86_64, NVIDIA GPU with at least 8 GB (tested: RTX 4070 Laptop), at least 150 GB free | NVIDIA AGX Orin, at least 60 GB free (NVMe recommended; the 64 GB eMMC is too small) | NXP MR-CANHUBK344, its DCD-LZ adapter (FT232R serial + MCU-LINK) |
| OS | Ubuntu 22.04 desktop | JetPack 6.2 (L4T R36.4/36.5, CUDA 12.6, TensorRT 10.3) with the desktop | Zephyr 4.4 (built on the Orin) |
| software (installed by `setup.sh`) | ROS 2 Humble, Autoware 2.1.0 and 1.5.0, rmw_zenoh_cpp 0.1.11, CARLA 1.0 and 0.9.16, scensim, play_launch | ROS 2 Humble, Autoware 2.1.0 and 1.5.0 (+ prebuilt TensorRT engines), rmw_zenoh_cpp 0.1.11, scensim, play_launch, nano-ros CLI, Zephyr SDK, pyocd 0.44.0 | nano-ros at the revision the island pins |

Plus a direct Ethernet cable between the two hosts, and internet access during setup. The full
list of manual prerequisites (NVIDIA driver, BIOS power settings, GitHub access, cabling) is in
docs/setup.md.

## Setup

`setup.sh` takes each host from a clean OS to a working booth host. It is idempotent: run it
again after any failure and it continues where it stopped. Do the **laptop first**, then the
**Orin** (the Orin copies the Town01 map from the laptop).

On the laptop, in a desktop terminal:

```sh
sudo apt-get install -y git gh && gh auth login
gh repo clone NEWSLabNTU/2026-rtss-work-demo ~/2026-rtss-work-demo
cd ~/2026-rtss-work-demo
./setup.sh laptop          # stops at `nvidia` if no driver is loaded: install one, reboot, run again
sudo reboot
# log in on the desktop, then:
./setup.sh laptop --check
```

On the Orin:

```sh
sudo apt-get install -y git gh && gh auth login
gh repo clone NEWSLabNTU/2026-rtss-work-demo ~/2026-rtss-work-demo
cd ~/2026-rtss-work-demo
./setup.sh orin            # stops once at `ssh-laptop` and prints the command to run:
ssh-copy-id user@192.168.71.1
./setup.sh orin            # continues from where it stopped
sudo reboot
# log in on the desktop, then:
./setup.sh orin --check
just booth island-flash    # once: flash the island onto the board (asks first)
```

`./setup.sh <host> --list` shows the steps, `./setup.sh <host> <step>` runs one, and
`--force <step>` reruns one whose check passes. Rough durations: about 2 to 3 h and 100 GB on
the laptop, 1.5 to 2.5 h and 40 GB on the Orin. Details, the display assumption (`:1`) and every
step: **docs/setup.md**.

## Usage

Everything runs from the Orin, in `~/2026-rtss-work-demo`:

```sh
just booth up                                                     # start the whole demo, waiting for each part
just booth scenario                                               # act a; answer the takeover request with:
just booth takeover                                               #   (within the 10 s window)
just booth scenario demo/carla/scenarios/town01_island_odd.xosc     # act b: nobody answers
just booth scenario demo/carla/scenarios/town01_island_encore.xosc  # encore: the main computer freezes
just booth status                                                 # units, ports, island nodes, /clock
just booth down                                                   # stop everything on both hosts
```

Run one scenario per ego start; between scenarios restart the ego with
`just booth autoware-down && just booth carla-down && just booth up`.

| profile | command | platform |
| --- | --- | --- |
| default | `just booth up` | CARLA 1.0 + Autoware 2.1.0 |
| legacy | `BOOTH_PROFILE=legacy just booth up` | CARLA 0.9.16 + Autoware 1.5.0 |

Logs: `build/booth/<part>.log` on the host that runs the part (`just booth logs <part> -f`).
Scenario results: `~/rtss-runs/<MMDD-HHMMSS>/` on the laptop. The full operator guide (each act
step by step, the manual fault `just booth hpc-loss`, parts one at a time, the board image):
**docs/usage.md**.

The LiDAR detector is CenterPoint. `setup.sh` also installs prebuilt TensorRT engines for every
other model Autoware ships (GitHub releases `engines-orin-jp62-aw1.5.0` and
`engines-orin-jp62-aw2.1.0`, built by `tools/models/build-engines.sh`). They are there for later
work; the booth does not use them.

## Measured runs and checks

The acts can also run as traced, timed experiments on the board, with the island's own trace
read over SWD afterwards: `tools/eval/run-board.sh` (docs/demo-runbook.md, tools/eval/README.md,
demo/carla/README.md sections C3 to C6). The repository's checks, which CI runs:

```sh
just eval contract-check     # play_launch's contract check on every contract here
just eval selftest           # the evaluation tools' selftest
```

## Repository layout

| path | what |
| --- | --- |
| `setup.sh` | one-time setup of the laptop and the Orin (docs/setup.md) |
| `justfile`, `just/` | the recipes, as modules: `just booth`, `just carla`, `just l3`, `just eval`, `just island` (`just --list <module>`) |
| `tools/booth/` | `booth.sh`: start, stop and inspect the booth across the three machines |
| `demo/carla/` | the CARLA side: scenarios, chase view and HUD, RViz config, recipes' helpers (demo/carla/README.md) |
| `demo/l3/` | the L3 takeover demo, main-computer side: the takeover nodes (`takeover_demo`), contracts, the earlier container setup (demo/l3/README.md) |
| `demo/host_ws/` | the Autoware overlay: `tier4_system_launch` without Autoware's MRM nodes, the availability gate, the hazard restamp |
| `tools/eval/` | the evaluation: one traced act on the board, timeline merge, analysis, rendering |
| `tools/models/` | builds and publishes Autoware's TensorRT engines |
| `third-party/safety-island/` | the safety island (submodule) |
| `docs/` | setup, usage, booth checklist, design, results; `experiments/` holds recorded runs, `slides/` the talk |

## Related repositories

| repository | role |
| --- | --- |
| [NEWSLabNTU/2026-rtss-safety-island](https://github.com/NEWSLabNTU/2026-rtss-safety-island) | the safety island: Autoware's MRM nodes ported to nano-ros on Zephyr |
| [NEWSLabNTU/nano-ros](https://github.com/NEWSLabNTU/nano-ros) | ROS 2 for microcontrollers, the island's runtime |
| [NEWSLabNTU/scensim](https://github.com/NEWSLabNTU/scensim) | runs OpenSCENARIO scenarios with Autoware in CARLA (includes the Autoware-CARLA bridge, acb) |
| [NEWSLabNTU/play_launch](https://github.com/NEWSLabNTU/play_launch) | the ROS 2 launcher used for Autoware and the takeover nodes, and the contract checker |
| [autowarefoundation/L4SafetyIsland_Implementation](https://github.com/autowarefoundation/L4SafetyIsland_Implementation) | next: the Autoware Foundation's L4 safety island design, whose scenarios this demo will run next |

## When something goes wrong

- docs/booth.md: cables, the start order and why, and a symptom table.
- docs/setup.md: `./setup.sh <host> --check` and the display assumption.
- demo/carla/README.md and demo/l3/README.md: numbered traps found while building the demo,
  each with its fix.

