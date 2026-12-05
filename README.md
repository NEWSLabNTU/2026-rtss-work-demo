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
| **laptop**: CARLA chase view | the car from behind, with a HUD: the takeover state and its countdown, the island's state with the board's LED colour, speed, control mode, pedals. Drag to orbit and tilt, scroll to zoom, right-click or R to reset the view |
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

All of them run on the same straight road in CARLA's Town01, one command each (see Usage).

- **`just booth odd-exit`: no driver.** The car leaves its ODD. The island raises a takeover
  request, the transition demand (amber blinking), with a 10 s window. Nobody answers, so the
  island starts a **comfortable stop** (amber steady): it lowers the velocity limit, and Autoware
  brakes the car gently to a standstill (red steady).
- **`just booth hpc-cutoff`: the main computer freezes.** While the car drives, all of Autoware
  and its availability heartbeat are frozen (SIGSTOP). The island misses the heartbeat within
  50 ms and takes an **emergency stop** on its own (red blinking, then red steady). Its braking
  commands reach the car through the vehicle's command gate.
- **`just booth planner-hang`: the planner hangs.** Only Autoware's planning is frozen; the
  heartbeat lives on. The island sees that the trajectory stops advancing (0.3 s) and takes the
  same emergency stop.
- **The driver takes over** (by hand): `just booth scenario`, then `just booth takeover` within
  the 10 s window. The car goes to manual control and drives on.

```mermaid
stateDiagram-v2
    [*] --> INIT: boot (blue)
    INIT --> NORMAL: Autoware's inputs established (green)
    NORMAL --> TAKEOVER_REQUESTED: ODD exit (amber blinking)
    TAKEOVER_REQUESTED --> NORMAL: the driver takes over
    TAKEOVER_REQUESTED --> COMFORTABLE_STOP: 10 s, no response (amber)
    NORMAL --> EMERGENCY_STOP: heartbeat lost, or trajectory stale (red blinking)
    COMFORTABLE_STOP --> SUCCEEDED: standstill (red)
    EMERGENCY_STOP --> SUCCEEDED: standstill (red)
    COMFORTABLE_STOP --> FAILED: (magenta blinking)
    EMERGENCY_STOP --> FAILED: (magenta blinking)
    SUCCEEDED --> [*]: latched until the board resets
```

## Architecture

Three machines on the desk, every command run from the Orin:

```mermaid
flowchart LR
    PWR(["power"]) -- "P27" --> NXP
    LAP["<b>Laptop</b> 192.168.71.1<br/>x86_64, RTX 4070<br/>CARLA 1.0, scensim, acb_bridge"]
    ORIN["<b>AGX Orin</b> 192.168.71.2<br/>JetPack 6.2<br/>Autoware 2.1.0, takeover nodes"]
    NXP["<b>NXP MR-CANHUBK344</b><br/>S32K344<br/>the safety island"]
    LAP <-- "direct Ethernet<br/>ROS 2 over rmw_zenoh" --> ORIN
    ORIN <-- "USB: FT232R serial, 921,600 Bd<br/>zenoh-pico link" --> NXP
    ORIN -- "USB: MCU-LINK (SWD)<br/>reset, flash, health check" --> NXP
    LAP --- LD[/"display :1<br/>CARLA chase view + HUD"/]
    ORIN --- OD[/"display :1<br/>RViz + booth overlay"/]
```

What talks to what (ROS 2 domain 10; the island's topics are those of its contract):

```mermaid
flowchart LR
    subgraph LAPTOP["Laptop"]
        CARLA["CARLA 1.0<br/>Town01"]
        SIM["scensim<br/>OpenSCENARIO scenario"]
        ACB["acb_bridge + vehicle agent<br/>sensors, /clock"]
        ARB["cmd_arbiter<br/>the vehicle's command gate"]
    end
    subgraph ORIN["AGX Orin"]
        AW["Autoware 2.1.0<br/>its own MRM nodes off"]
        TK["takeover nodes<br/>availability gate, ODD monitor,<br/>takeover HMI, trajectory tick"]
        ACT["fault injector<br/>rtss-act"]
    end
    subgraph BOARD["NXP board"]
        SI["safety island<br/>Zephyr + nano-ros:<br/>mrm_handler, comfortable stop,<br/>emergency stop, LED"]
    end
    SIM -- "spawns, judges" --> CARLA
    CARLA <--> ACB
    ACB -- "sensors, /clock,<br/>vehicle status" --> AW
    AW -- "/control/command/*" --> ARB
    ARB -- "commands that pass" --> ACB
    TK -- "/system/operation_mode/availability (100 Hz),<br/>/si/in/trajectory_tick" --> SI
    SI -- "comfortable stop:<br/>velocity limit" --> AW
    SI -- "/system/fail_safe/mrm_state,<br/>/system/emergency/*" --> ARB
    SIM -. "fault trigger (UDP)" .-> ACT
    ACT -. "SIGSTOP" .-> AW
```

The command gate passes Autoware's commands until the island reports an emergency stop. From
then on, it passes only the island's, so the island can stop the car even when the Orin is frozen.

- **Laptop to Orin:** a direct Ethernet cable, static addresses `192.168.71.1` (laptop) and
  `192.168.71.2` (Orin). Autoware, the takeover nodes and the vehicle bridge talk ROS 2 over
  `rmw_zenoh_cpp` on domain 10, through the two linked zenoh routers. The scenario side stays on
  its own Cyclone DDS domain on the laptop.
- **Orin to board:** a serial link (FT232R, 921,600 baud). The island is a zenoh-pico client
  of a gateway router on the Orin, so it joins Autoware's domain 10 directly, with no bridge.
  The MCU-LINK probe on the same cable flashes and resets the board.
- The island is the only MRM path: the demo's Autoware overlay does not start Autoware's own
  `mrm_handler` and MRM operators.
- Localization runs on the Orin's GPU: the Autoware workspace's `autoware_ndt_scan_matcher` launch starts
  [cuda_ndt_matcher](https://github.com/NEWSLabNTU/cuda_ndt_matcher) (same topics, services and
  parameters) in place of Autoware's NDT. `NDT_IMPL=stock just carla ego-orin` runs the stock NDT
  instead.

Design: docs/design/carla-island-demo.md. Topic contract: the island's
`src/safety_island_bringup/launch/safety_island.contract.yaml`.

## Requirements

| | laptop | Orin | board |
| --- | --- | --- | --- |
| hardware | x86_64, NVIDIA GPU with at least 8 GB (tested: RTX 4070 Laptop), at least 150 GB free | NVIDIA AGX Orin, at least 60 GB free (NVMe recommended; the 64 GB eMMC is too small) | NXP MR-CANHUBK344, its DCD-LZ adapter (FT232R serial + MCU-LINK) |
| OS | Ubuntu 22.04 desktop | JetPack 6.2 (L4T R36.4/36.5, CUDA 12.6, TensorRT 10.3) with the desktop | Zephyr 4.4 (built on the Orin) |
| software (installed by `setup.sh`) | ROS 2 Humble, Autoware 2.1.0 and 1.5.0, rmw_zenoh_cpp 0.1.11, CARLA 1.0 and 0.9.16, scensim, play_launch | ROS 2 Humble, Autoware 2.1.0 and 1.5.0 (+ prebuilt TensorRT engines), the GPU NDT ([cuda_ndt_matcher](https://github.com/NEWSLabNTU/cuda_ndt_matcher), built from the submodule in place of Autoware's NDT), rmw_zenoh_cpp 0.1.11, scensim, play_launch, nano-ros CLI, Zephyr SDK, pyocd 0.44.0 | nano-ros at the revision the island pins |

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

Every command runs **on the Orin**, in `~/2026-rtss-work-demo`. The full desk guide, with a photo,
is in docs/booth.md.

### 1. Prepare the desk

1. Connect the laptop and the Orin with the direct Ethernet cable (laptop `192.168.71.1`, Orin
   `192.168.71.2`). Both are logged in on the desktop, with display `:1`: RViz on the Orin,
   the CARLA view on the laptop.
2. Plug the NXP board's power into **P27**. The board is flashed beforehand and boots on its own.
3. Plug **both** USB leads from the board's **P6** into the Orin:
   - the **FT232R** serial lead, the island's zenoh link;
   - the **MCU-LINK**, which resets the island before each act and is used to flash it.
4. Check the board (about 15 s):
   ```sh
   just booth board-check     # leads present, flash = booth image, island on the ROS graph -> "board: HEALTHY"
   ```
   If it reports the firmware is not the booth image, flash it. The command asks first and stops
   the island gateway itself:
   ```sh
   just booth board-flash
   ```
   After re-plugging the board, run `just booth board-check` again.

### 2. Run an act: one command each

```mermaid
flowchart TD
    CMD(["just booth odd-exit | hpc-cutoff | planner-hang"]) --> PRE["1 preflight<br/>laptop, both USB leads, displays,<br/>clocks, laptop checkout"]
    PRE --> FRESH{"booth prepared,<br/>unused, healthy?"}
    FRESH -- yes --> ACTN
    FRESH -- no --> CLEAN["2 clean<br/>stop every rtss-* unit on both hosts,<br/>thaw, end dangling processes;<br/>keep CARLA if healthy"]
    CLEAN --> UP["3 bring-up<br/>router, island, Autoware, takeover nodes,<br/>RViz, scenario side, acb, view"]
    UP -- "fails" --> RETRY["clean again (CARLA restarts<br/>only if unhealthy), bring up once more"]
    RETRY --> ACTN
    UP -- healthy --> ACTN["4 the act<br/>island reset, scenario on the laptop,<br/>a cue line per phase"]
    ACTN --> RES["5 result and verdict"]
    RES --> HOLD{"Enter or Ctrl-C"}
    HOLD -- Enter --> LEAVE(["booth stays up;<br/>the next act cleans it"])
    HOLD -- Ctrl-C --> DOWN(["everything stopped on both hosts<br/>except CARLA, kept for the next act"])
```

Ctrl-C at any step goes straight to "everything stopped except CARLA".

```sh
just booth odd-exit        # the vehicle leaves its ODD, nobody answers: the island's comfortable stop
just booth hpc-cutoff      # the main computer freezes (Autoware + heartbeat): the island stops the car
just booth planner-hang    # Autoware's planning hangs, the heartbeat lives on: the island stops the car
```

Each command runs every step. It runs a preflight on the laptop, the leads, the displays and the
clocks. It cleans both hosts: stops all demo services and ends dangling processes, but keeps
CARLA if it is healthy. It brings up the island, Autoware and the CARLA side, retrying once on
failure. Then it runs the act, printing a cue line per phase, followed by the measured reaction
and the scenario's verdict:

```
[1:21] planner running: the car is about to drive   <- the demo screen
[1:36] FAULT: Autoware's planning frozen; the rest runs on
[1:36] island: emergency stop, its braking command passes to the car
[1:39] island: standstill
result: the island detected the fault 329 ms after the last good input; ...
[2:47] scenario verdict: PASS
```

- **The island's messages, live:** run `just booth island-watch` in a second terminal on the
  Orin. It prints one line per change, with the time: the island's state, the takeover
  request, its MRM operators, the velocity limit, its emergency commands, and the heartbeat it
  watches (`SILENT for 1 s` when the heartbeat stops). It only subscribes, so it is safe beside
  an act.
- **Ctrl-C** at any point stops everything on the laptop and the Orin **except CARLA** (about
  30 s). The next act reuses that CARLA. Only `just booth clean` stops CARLA too.
- After the act, the booth stays up with the stopped car on screen. Press **Enter** to leave it;
  the next act cleans up first.
- Run the acts in any order, one after another. Each starts from a clean state.

### 3. For a timed slot (the 5-minute pitch)

```sh
just booth prepare         # before the session: everything up and checked (about 1.5 min)
just booth pitch           # on stage: the hpc-cutoff act; the car drives at ~1:20, stops ~15 s later
```

Without `prepare`, an act takes about 3 minutes to the stop. From the presenter's laptop:
`ssh -t jetson@192.168.71.2 'cd 2026-rtss-work-demo && just booth pitch'`.

### 4. Afterwards

```sh
just booth clean           # stop everything on both hosts, CARLA included
just booth status          # what is running: units, ports, island nodes, /clock
```

Each act's evidence goes to `build/demo/<MMDD-HHMMSS>-<act>/` on the Orin. The scenario's results
go to `~/rtss-runs/` on the laptop, and the logs to `build/booth/<part>.log` on each host
(`just booth logs <part> -f`).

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
| `tools/eval/` | the evaluation: one traced act on the board, timeline merge, analysis, rendering |
| `tools/models/` | builds and publishes Autoware's TensorRT engines |
| `third-party/safety-island/` | the safety island (submodule) |
| `third-party/autoware/` | the demo's Autoware workspace (submodule, [2026-rtss-autoware](https://github.com/NEWSLabNTU/2026-rtss-autoware)): `tier4_system_launch` without Autoware's MRM nodes, the availability gate, the hazard restamp, and `autoware_ndt_scan_matcher` starting the GPU NDT ([cuda_ndt_matcher](https://github.com/NEWSLabNTU/cuda_ndt_matcher), its submodule). `just l3 host-ws` builds it, then the takeover nodes on top |
| `docs/` | setup, usage, booth checklist, design, results; `experiments/` holds recorded runs (the talk's slides and videos are in the lab SVN) |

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

