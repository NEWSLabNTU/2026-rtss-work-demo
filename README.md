# 2026-rtss-work-demo

The RTSS@Work 2026 demo and its evaluation, around the Autoware safety
island (NEWSLabNTU/simple-autoware-safety-island). The island itself -- the
MRM chain on Zephyr, its bringup and contract, the board entries and the
board tooling -- is the submodule `third-party/safety-island`, pinned to one
commit; this repo holds what runs around it:

| path | what |
|---|---|
| `demo/l3/` | the L3 takeover demo, HPC side: the Autoware 1.5.0 container on rmw_zenoh_cpp, the takeover nodes, the island gateway router, the demo contracts (`demo/l3/README.md`) |
| `demo/host_ws/` | the Autoware overlay the container and the host run carry (MRM-shadowed `tier4_system_launch`, the availability gate, the hazard restamp) |
| `demo/carla/` | the CARLA booth demo (`demo/carla/README.md`, design in `docs/design/carla-island-demo.md`) |
| `demo/fetch-map.sh` | the sample map, a pinned download (`just l3::map`) |
| `tools/eval/` | the acts and the timeline: `run-board.sh` (one traced act on the board or QEMU), merge, analysis, render, the live view (`tools/eval/README.md`) |
| `just/` | the recipes of the above (imported by `justfile`) |
| `docs/demo-l4/`, `docs/island-variants/` | contract variants the checker must accept or reject (`.github/check-contracts.sh`) |
| `docs/takeover-trace*`, `docs/roadmap/phase-6..10` | results and the plan of the demo phases |
| `experiments/` | recorded experiment runs (serial link, reaction trace) |
| `slides/`, `docs/writeup/`, `docs/design/rtss-work-2026/`, `docs/dx-ux-gaps-2026-10.md` | write-ups |

History: these paths came out of the island repo with their history
(`git filter-repo`, island phase 14); the island keeps its own.

## Clone

Only the submodules a task needs, never `--recursive` (nano-ros alone
carries dozens of its own):

```sh
git clone https://github.com/NEWSLabNTU/2026-rtss-work-demo.git
cd 2026-rtss-work-demo
git submodule update --init third-party/safety-island
```

That is enough for the contract check and the evaluation selftest (what CI
runs). Building the island (any board act) also needs the island's own
nano-ros submodule, initialised and set up the island's way:

```sh
git -C third-party/safety-island submodule update --init third-party/nano-ros
just island::setup        # one-time: play_launch, generated inputs (the island's README)
```

## The island from here

`just island::<recipe>` runs any island recipe inside the submodule
(`just --list island`); its build trees land there
(`third-party/safety-island/build-board`, `.../build/nros/models`), and the
tools here read them from there:

```sh
just island::doctor
just island::board-build          # -> third-party/safety-island/build-board/zephyr/zephyr.elf
just island::board-flash
```

The pin moves with `git -C third-party/safety-island checkout <rev>` and a
commit of the new gitlink here.

## One board act

The board (MR-CANHUBK344 with the MCU-Link on SWD and the DCD-LZ serial
adapter, `L3_PEER_TTY`) runs the island; the host runs Autoware in the L3
container, the stock zenoh router, the island gateway, the gate, the probe
and the act. Setup on a fresh host, every step: `docs/demo-runbook.md` (the
island and board side in third-party/safety-island/docs/demo-runbook.md).

```sh
just l3::container                 # once: the Autoware image (fetches the map)
just l3::host-ws                   # once: the host overlay the gate runs from
just island::board-build          # the island image
tools/eval/run-board.sh --dry-run b <id>     # the steps, nothing run
tools/eval/run-board.sh b <id>               # flash, link, Autoware, act, SWD readout
python3 tools/eval/render.py build/timeline/<id> --table
```

`run-board.sh` refuses before flashing (one `REFUSED <reason>` line, exit 3)
when the probe, the tty, the host overlay, the model or the load is not
ready. Acts: `a` (ODD exit), `b` (HPC loss), `encore`; `--sim carla` runs the
same act with the CARLA ego (`demo/carla/README.md`).

## Checks

```sh
just eval::contract-check     # play_launch check on every contract here, CI's pinned wheel
just eval::selftest           # tools/eval selftest (the island's board half first)
```

CI (`.github/workflows/check.yml`) runs both, with play_launch pinned to
the island's CI version.
