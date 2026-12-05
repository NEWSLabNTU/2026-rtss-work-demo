# L4 MRM scenarios: the main computer lost (S1) and the planner stuck (S3b)

Two booth acts for an L4 car with no driver to fall back on. They follow the L4 safety-island
design (autowarefoundation/L4SafetyIsland_Implementation, RFC v1.0: section 3.1 behaviours,
5.3 MRM ladder, 9.2 reaction budget), reviewed with the L4 design owner. L4 targets an S32Z2
on FreeRTOS; these acts exercise **our** island (MR-CANHUBK344, Zephyr + nano-ros) against
that design.

| Act | Fault | Who detects | L4 name |
|---|---|---|---|
| S1 | the whole main computer freezes: all of Autoware and its heartbeat | the island: no heartbeat | B4 via HPC loss (emergency stop, steering held) |
| S3b | only the planner freezes; control and the heartbeat keep running | the island: no new trajectory | HPC_COMMAND_INVALID (N2), then B4 |

Both trigger on the straight at x 285 of Town01 at cruise, because the emergency stop holds the
steering angle. A stop that follows the last valid trajectory (L4 B2, lane hold) needs lane
data the island does not have yet.

## Run them

```sh
just booth up
just booth scenario demo/carla/scenarios/town01_island_hpc_lost.xosc        # S1
just booth down && just booth up                                             # one act per start
just booth scenario demo/carla/scenarios/town01_island_planner_stuck.xosc   # S3b
```

`town01_island_planner_stuck_coop.xosc` is S3b with Autoware's own topic monitors left
running, to compare Autoware's own detection with the island's. The faults by hand, while a
scenario drives:

```sh
just booth fault hpc-lost              # S1
just booth fault planner-stuck-silent  # S3b (planner-stuck: the cooperative variant)
just booth fault clear                 # thaw; `just booth down` runs it first
```

After an MRM the island stays latched until the board resets (the next `booth up` or
`booth scenario` resets it), as an L4 car stays stopped until it is reset.

## How the faults are made

`rtss-act` (tools/booth/act_listener.py) is the fault injector. The scenario's
CustomCommandAction sends it one UDP datagram (demo/carla/act_trigger.py); it accepts a fixed
list of verbs, from the laptop and from the Orin itself only. A fault is the cgroup v2
freezer: the processes stay alive and hold their connections, as a hung process does.

- `hpc-lost` freezes the `rtss-ego` and `rtss-takeover` services. The zenoh routers and the
  island gateway stay up: they play the vehicle network.
- `planner-stuck-silent` freezes the motion and behavior planning containers and
  `/system/component_state_monitor/container` (Autoware's topic monitors). play_launch gives
  every container its own cgroup; the injector finds each by its node id (play_launch's web
  API, pid, `/proc/<pid>/cgroup`).

The injector logs the request and the moment `cgroup.events` reads `frozen 1` (the fault's
t0), and for `hpc-lost` the frozen heartbeat's last publish, read from its `/dev/shm` record.

## What reacts

**The island (2026-rtss-safety-island, mrm_handler):**

- S1: the availability stream (the heartbeat, 100 Hz from `availability_gate`, `period_ms` 10)
  is silent for `timeout_operation_mode_availability` (50 ms while Autoware drives: control
  and operation mode AUTONOMOUS and the planner started; `_idle`, 0.5 s, otherwise): emergency
  stop at once, no takeover request. The island's handler ticks at 100 Hz.
- S3b: `trajectory_tick_timeout` (0.3 s) with no new trajectory while AUTONOMOUS: the HPC's
  commands are invalid, emergency stop at once, latched. The full trajectory (~20 KB at
  10 Hz) does not fit the 921,600-baud link, so `trajectory_tick` (takeover_demo, in
  `rtss-takeover`) sends a `safety_island_msgs/HpcHeartbeat` per new trajectory on
  `/si/in/trajectory_tick`; only a sequence advance counts, and the island times the gaps on
  its own clock. While `/clock` is stalled for 0.1 s (a paused simulator) the relay keeps the
  sequence moving: a frozen world is not a stuck planner.
- Both: a takeover request is made only while the comfortable stop is available (a takeover
  window is safe only while the car can still drive); the standstill that ends the MRM is
  judged from the vehicle's `/vehicle/status/velocity_status`, not from localization.

**The vehicle side (the laptop):** the island's stop reaches CARLA through Autoware's
`vehicle_cmd_gate` on the Orin, which S1 freezes. `demo/carla/cmd_arbiter.py` stands in for
the vehicle's own command gate (L4 I1/I16) in front of acb_bridge: Autoware's commands pass
until, armed (AUTONOMOUS with the island NORMAL), the island reports an emergency stop; then
only the island's pass, latched for the run, with the hazard lights on and PARK at
standstill. acb_bridge's own stale-command stop (no command for 1.0 s, 2.5 m/s^2) is the last
resort (RFC 5.3 step 3c); it comes 0.5 s after the island's timeout, so the island wins.

## Timing

`tools/eval/l4_run.sh <xosc> <dir>` runs one act on a fresh booth and keeps its events;
`tools/eval/l4_timing.py <dir>...` prints the intervals (UTC wall clock; the Orin follows the
laptop by chrony, a few ms apart):

- ref: the last heartbeat published (S1; L4 times detection from it) or the last new
  trajectory (S3b)
- detect: the island's EMERGENCY_STOP at the laptop's gate; brake: the first island command
  the gate passes to the car; stop: the island's MRM_SUCCEEDED

### Measured

#### 100 Hz heartbeat (2026-12-04/05, 10 + 10 runs, 18 passed)

The current island: heartbeat 100 Hz, 50 ms while driving, the handler at 100 Hz, the planner
check at 0.3 s. Raw runs: build/l4runs/batch-1204-tight. Milliseconds over the 9 passing runs
of each act; median / p95 / max.

| | S1 (from the last heartbeat) | S3b (from the last new trajectory) |
|---|---|---|
| island detects (EMERGENCY_STOP at the gate) | 76.7 / 99.8 / 99.8 | 328.4 / 333.3 / 333.3 |
| first island command to the car | 92.0 / 107.0 / 107.0 | 350.2 / 355.9 / 355.9 |
| from the freeze (t0) to that command | 91.5 / 101.0 / 101.0 | 340.0 / 356.0 / 356.0 |
| that command to standstill (MRM_SUCCEEDED) | 3143 / 5793 / 5793 | 2747 / 2811 / 2811 |

The two failed runs:
- **s3b-08: the engagement blip.** The gate's log shows `availability.autonomous` true,
  false, true over 10 samples (100 ms). That is one false sample of Autoware's 10 Hz
  availability, which the 100 Hz island took as the current mode unavailable, so it
  stopped the car. Fixed after the batch:
  `mode_unavailable_debounce` (0.15 s), charged to odd_exit's detection in the contract.
- **s1-05: Autoware, not the island.** Autoware's availability went false for about 91 s
  mid-drive, the car never reached the fault point, and the scenario timed out.

Why 50 ms and not L4's 30 ms (3 missed beats): on the board, while driving, the heartbeat
arrived up to 36-46 ms apart (the UART's queueing; `tools/eval/island_gaps.py` reads the
island's own gap counters over SWD), and outside a drive up to ~200 ms (bring-up, the ego's
spawn). The contract's `max_age` stays 500 ms (`timeout_operation_mode_availability_idle`):
nano-ros's runtime monitor enforces it at all times, and 50 ms there latched the safe state
on bring-up gaps.

#### 10 Hz baseline (2026-12-04, 10 runs each, all passed)

The booth as shipped: CARLA 1.0 + Autoware 2.1.0 on the Orin (MAXN, the engine builds
paused), the island image of 2026-rtss-safety-island#24. Milliseconds; median / p95 / max.

| | S1 (from the last heartbeat) | S3b (from the last new trajectory) |
|---|---|---|
| island detects (EMERGENCY_STOP at the gate) | 541 / 599 / 599 | 1040 / 1105 / 1105 |
| first island command to the car | 547 / 601 / 601 | 1042 / 1106 / 1106 |
| from the freeze (t0) to that command | 506 / 579 / 579 | 1010 / 1098 / 1098 |
| that command to standstill (MRM_SUCCEEDED) | 2772 / 2824 / 2824 | 2785 / 2802 / 2802 |

Raw runs: build/l4runs/batch-1204-0300 (not in git); `tools/eval/l4_timing.py` reproduces the
table from them.

- **Against L4's budget (RFC 9.2: detect <= 30 ms, first brake <= 70 ms): outside it.** These
  are the baselines before any tightening: the heartbeat runs at 10 Hz with a 0.5 s timeout,
  the planner check at 1.0 s, and the island's handler ticks at 10 Hz (up to 100 ms more).
  The island always acted before acb's 1.0 s last-resort stop: the gate passed the island's
  command 506 ms (median) after the freeze.
- **The planner's timeout has room.** In the 20 drives no gap between two new trajectories
  exceeded 200 ms (trajectory_tick logs every gap over 200 ms), so 1.0 s can come down
  toward 0.3 s. One S3b run detected 931 ms after the relay's last trajectory, under the 1.0 s
  timeout: the island counts from the last tick it *received*, and the last tick or two of
  that run did not cross the serial link (the clocks agreed within 3 ms).
- **Next, to approach the budget:** the heartbeat at 100 Hz with 3 misses (30 ms), the
  handler's tick rate with it, the planner timeout from the measured gaps, then re-measure.
  Each step changes the island contract's derived budgets, so each is measured on the board.
