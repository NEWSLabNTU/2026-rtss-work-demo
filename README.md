# A Safety Island That Keeps Its Timing Contract for Software-Defined Vehicles

Demo 02 at RTSS@Work 2026. Hsiang-Jui Lin and Chi-Sheng Shih, National Taiwan University.

An automated car needs a fallback that still works when its main computer does not. This demo
shows one: a **safety island**, a small microcontroller board (NXP MR-CANHUBK344, S32K344) that
runs Autoware's own minimal-risk-maneuver (MRM) nodes, ported to Zephyr with
[nano-ros](https://github.com/NEWSLabNTU/nano-ros). The island watches the main computer, an
NVIDIA AGX Orin running Autoware 2.1.0, while that computer drives a car in the CARLA simulator.

- When the car leaves its operational design domain (ODD), the island asks the driver to take
  over.
- When nobody answers, or when the main computer stops responding, the island brings the car to
  a stop by itself, within the deadline its timing contract states.

This is an L3 system: a human driver is the first fallback, and the island is the last.

## What happens in the demo

Each scenario runs on the same straight road in CARLA's Town01:

| scenario | what goes wrong | what the island does | measured |
| --- | --- | --- | --- |
| **ODD exit, no driver** | the car leaves its ODD and nobody takes over | raises a takeover request with a 10 s window, then makes a **comfortable stop**: it lowers the velocity limit and Autoware brakes gently | the stop began 10,134 ms after the request (bound 10,149 ms) |
| **Main computer frozen** | all of Autoware and its heartbeat stop | misses the 100 Hz heartbeat and makes an **emergency stop** on its own; its braking commands reach the car directly | fault detected 73 to 80 ms after the last heartbeat |
| **Planner hang** | only Autoware's planning stops; the heartbeat lives on | sees that the trajectory stops advancing and makes the same emergency stop | fault detected 329 ms after the last trajectory |
| **The driver takes over** | the car leaves its ODD | the driver answers within the 10 s window | the car goes to manual control and drives on |

The island's states, shown on the board's RGB LED:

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
| CAN LED0 frozen | - | the island's handler is stuck (it blinks at 1 Hz while the island runs) |

On screen, the laptop shows the car from behind with a heads-up display: the takeover state and
its countdown, the island's state and LED colour, speed and pedals. Drag to orbit, scroll to
zoom, right-click or R to reset the view. The Orin shows Autoware's RViz view with the ODD
boundary and the island's state.

## How it works

Three machines on one desk:

```mermaid
flowchart LR
    PWR(["power"]) -- "P27" --> NXP
    LAP["<b>Laptop</b><br/>x86_64, NVIDIA GPU<br/>CARLA 1.0, scenario runner, vehicle bridge"]
    ORIN["<b>AGX Orin</b><br/>JetPack 6.2<br/>Autoware 2.1.0, takeover nodes"]
    NXP["<b>NXP MR-CANHUBK344</b><br/>S32K344<br/>the safety island"]
    LAP <-- "direct Ethernet<br/>ROS 2 over rmw_zenoh" --> ORIN
    ORIN <-- "USB serial, 921,600 Bd<br/>zenoh-pico link" --> NXP
    ORIN -- "USB: MCU-LINK (SWD)<br/>reset, flash" --> NXP
```

What talks to what (one ROS 2 domain; the island's topics are fixed by its contract):

```mermaid
flowchart LR
    subgraph LAPTOP["Laptop"]
        CARLA["CARLA 1.0<br/>Town01"]
        SIM["scensim<br/>OpenSCENARIO scenario"]
        ACB["vehicle bridge<br/>sensors, /clock"]
        ARB["command gate<br/>of the vehicle"]
    end
    subgraph ORIN["AGX Orin"]
        AW["Autoware 2.1.0<br/>its own MRM nodes off"]
        TK["takeover nodes<br/>availability gate, ODD monitor,<br/>takeover HMI, trajectory tick"]
        ACT["fault injector"]
    end
    subgraph BOARD["NXP board"]
        SI["safety island<br/>Zephyr + nano-ros:<br/>mrm_handler, comfortable stop,<br/>emergency stop, LED"]
    end
    SIM -- "spawns, judges" --> CARLA
    CARLA <--> ACB
    ACB -- "sensors, /clock,<br/>vehicle status" --> AW
    AW -- "control commands" --> ARB
    ARB -- "commands that pass" --> ACB
    TK -- "availability heartbeat (100 Hz),<br/>trajectory tick" --> SI
    SI -- "comfortable stop:<br/>velocity limit" --> AW
    SI -- "MRM state,<br/>emergency commands" --> ARB
    SIM -. "fault trigger" .-> ACT
    ACT -. "freezes" .-> AW
```

- **The island is the only MRM path.** The demo's Autoware workspace starts Autoware without its
  own MRM handler and operators.
- **The island can stop a frozen car.** The vehicle's command gate passes Autoware's commands
  until the island reports an emergency stop, then only the island's.
- **No bridge to the board.** The island is a zenoh-pico client of a zenoh router on the Orin,
  over the serial link, so it joins Autoware's ROS 2 domain directly.
- **Localization: Autoware's own NDT.** The Autoware workspace also builds a GPU NDT,
  [cuda_ndt_matcher](https://github.com/NEWSLabNTU/cuda_ndt_matcher), with the same topics,
  services and parameters; `NDT_IMPL=cuda` before a `just booth` command runs it instead.

Design notes: [docs/design/carla-island-demo.md](docs/design/carla-island-demo.md). The island's
topic contract: `src/safety_island_bringup/launch/safety_island.contract.yaml` in
[2026-rtss-safety-island](https://github.com/NEWSLabNTU/2026-rtss-safety-island).

## Run it yourself

### What you need

| | laptop | Orin | board |
| --- | --- | --- | --- |
| hardware | x86_64, NVIDIA GPU with at least 8 GB (tested: RTX 4070 Laptop), 150 GB free | NVIDIA AGX Orin, 60 GB free (NVMe recommended) | NXP MR-CANHUBK344 with its DCD-LZ adapter (USB serial + MCU-LINK) |
| OS | Ubuntu 22.04 desktop | JetPack 6.2 with the desktop | Zephyr 4.4, built on the Orin |

Plus a direct Ethernet cable between the laptop and the Orin, and internet access during setup.
`setup.sh` installs everything else: ROS 2 Humble, Autoware, rmw_zenoh, CARLA, scensim,
play_launch, the Zephyr SDK and the island's toolchain. Manual prerequisites (NVIDIA driver,
BIOS power settings, GitHub login, cabling): [docs/setup.md](docs/setup.md).

### Set up the two hosts

`setup.sh` takes each host from a clean OS to a working demo host. Run it again after any
failure and it continues where it stopped. Set up the **laptop first**: the Orin copies the map
from it.

On the laptop:

```sh
sudo apt-get install -y git gh && gh auth login
git clone --recursive https://github.com/NEWSLabNTU/2026-rtss-work-demo.git ~/2026-rtss-work-demo
cd ~/2026-rtss-work-demo
./setup.sh laptop          # stops at `nvidia` if no driver is loaded: install one, reboot, run again
sudo reboot
./setup.sh laptop --check
```

On the Orin:

```sh
sudo apt-get install -y git gh && gh auth login
git clone --recursive https://github.com/NEWSLabNTU/2026-rtss-work-demo.git ~/2026-rtss-work-demo
cd ~/2026-rtss-work-demo
./setup.sh orin            # stops once at `ssh-laptop` and prints the command to run, then:
./setup.sh orin
sudo reboot
./setup.sh orin --check
just booth island-flash    # once: flash the island onto the board (asks first)
```

Setup takes about 2 to 3 hours on the laptop and 1.5 to 2.5 hours on the Orin. Every step, and
how to rerun one: [docs/setup.md](docs/setup.md).

### Run a scenario

Every command runs on the Orin, in `~/2026-rtss-work-demo`.

1. Connect the laptop and the Orin with the Ethernet cable. Log in on both desktops.
2. Power the board (**P27**), and plug both of its USB leads from **P6** into the Orin.
3. Check the board:
   ```sh
   just booth board-check     # prints "board: HEALTHY"
   ```
4. Run one scenario. Each command cleans up both hosts, brings everything up and runs the
   scenario, printing a line per phase and the measured result:
   ```sh
   just booth odd-exit        # the car leaves its ODD, nobody answers: comfortable stop
   just booth hpc-cutoff      # the main computer freezes: emergency stop
   just booth planner-hang    # Autoware's planning hangs: emergency stop
   just booth loop            # all three, round after round, until Ctrl-C
   ```
   ```
   [1:21] planner running: the car is about to drive
   [1:36] FAULT: Autoware's planning frozen; the rest runs on
   [1:36] island: emergency stop, its braking command passes to the car
   [1:39] island: standstill
   result: the island detected the fault 329 ms after the last good input; ...
   [1:52] scenario verdict: PASS
   ```
5. To see the island's messages as they happen, run `just booth island-watch` in a second
   terminal.
6. Ctrl-C stops everything except CARLA, which the next scenario reuses.
   `just booth clean` stops CARLA too.

A scenario takes about 3 minutes from the command to the stop. Each run's evidence goes to
`build/demo/<date-time>-<scenario>/`.

The full operator guide (each scenario step by step, the driver takeover by hand, the board
image, timings, a symptom table): [docs/usage.md](docs/usage.md) and
[docs/booth.md](docs/booth.md).

### Timed experiments

The scenarios also run as traced, timed experiments, with the island's own trace read from the
board afterwards: `tools/eval/run-board.sh`
([docs/demo-runbook.md](docs/demo-runbook.md), [tools/eval/README.md](tools/eval/README.md)).
The repository's checks:

```sh
just eval contract-check     # play_launch's contract check on every contract here
just eval selftest           # the evaluation tools' selftest
```

## Repository layout

| path | what |
| --- | --- |
| `setup.sh` | one-time setup of the laptop and the Orin |
| `justfile`, `just/` | the commands, as modules: `just booth`, `just carla`, `just l3`, `just eval`, `just island` (`just --list <module>`) |
| `tools/booth/` | runs the demo across the three machines |
| `demo/carla/` | the CARLA side: scenarios, chase view and HUD, RViz config |
| `demo/l3/` | the takeover nodes (`takeover_demo`) and their contracts |
| `tools/eval/` | the evaluation: traced runs on the board, timeline merge, analysis, plots |
| `tools/models/` | builds Autoware's TensorRT engines for the Orin |
| `third-party/safety-island/` | the safety island (submodule) |
| `third-party/autoware/` | the demo's Autoware workspace (submodule): Autoware's launch without its MRM, the availability gate, and the GPU NDT (off by default) |
| `docs/` | setup, usage, the desk checklist, design notes; `experiments/` holds recorded runs |

## Related repositories

| repository | role |
| --- | --- |
| [NEWSLabNTU/2026-rtss-safety-island](https://github.com/NEWSLabNTU/2026-rtss-safety-island) | the safety island: Autoware's MRM nodes ported to nano-ros on Zephyr |
| [NEWSLabNTU/2026-rtss-autoware](https://github.com/NEWSLabNTU/2026-rtss-autoware) | the demo's Autoware workspace |
| [NEWSLabNTU/nano-ros](https://github.com/NEWSLabNTU/nano-ros) | ROS 2 for microcontrollers, the island's runtime |
| [NEWSLabNTU/cuda_ndt_matcher](https://github.com/NEWSLabNTU/cuda_ndt_matcher) | NDT localization on the GPU (optional, `NDT_IMPL=cuda`) |
| [NEWSLabNTU/scensim](https://github.com/NEWSLabNTU/scensim) | runs OpenSCENARIO scenarios with Autoware in CARLA |
| [NEWSLabNTU/play_launch](https://github.com/NEWSLabNTU/play_launch) | the ROS 2 launcher and contract checker |
| [autowarefoundation/L4SafetyIsland_Implementation](https://github.com/autowarefoundation/L4SafetyIsland_Implementation) | the Autoware Foundation's L4 safety island design, whose scenarios this work runs next |
