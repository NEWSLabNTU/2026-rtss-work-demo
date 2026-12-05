# Demo runbook - the board acts on a fresh machine

**Validated 2026-10-13 (phase9-W21)**, on the demo host, from a fresh
worktree to three passing acts (encore, a, b) on the MR-CANHUBK344; the
SUMMARY lines are under "Validation record" at the end. That validation ran
in the island repo before the phase-14 split; the commands below are the
same steps in this repo's layout. This is the path the RTSS demo runs: the
island on the board, its zenoh session over the serial link to a gateway
router on the host, Autoware 1.5.0 on rmw_zenoh_cpp in a container,
everything driven by `tools/eval/run-board.sh`.

The island is the submodule `third-party/safety-island`; `just
island <recipe>` runs its recipes inside it. Its own runbook,
third-party/safety-island/docs/demo-runbook.md, sets up and builds the
island and the board image (section 2 below). The measurements and the traps
behind each host setting are in demo/l3/README.md.

## 0. The one rule: a clean shell

This host's login shell is not a clean one. The island's `.envrc` (through
its `scripts/env.sh`) exports the Cyclone RMW, and a shell that ever sourced
a built copy of the demo overlay (third-party/autoware, the MRM nodes commented out)
carries it ahead of `/opt/autoware/1.5.0`. From such a shell an Autoware
contract check parses 163 scopes / 33 nodes / 2 manifests instead of
169 / 34 / 4 and every MRM hazard reads `hazard-unguarded`, with no message
saying why.

- Run the island's steps through
  `third-party/safety-island/scripts/ienv.sh '<command>'`: `env -i` with a
  minimal PATH, then the island's `scripts/env.sh`, in the island checkout.
- Run every Autoware check under `env -i` with only
  `/opt/ros/humble/setup.bash` and `/opt/autoware/1.5.0/setup.bash` sourced,
  never from a direnv shell. `just eval contract-check`, the `l3-*` recipes and
  run-board.sh already do this themselves (just/l3.just `_l3-host`, the
  justfile's `just eval contract-check`, demo/l3/container/bin/l3-env).
- The zenoh path's own overlay is `build/l3-host-ws` (section 3).

## 1. Prerequisites (machine level)

The island's (ROS 2 Humble, Autoware 1.5.0, just, uv, GNU parallel, pyocd,
the MCU-Link probe, the nros store) are in its runbook, section 1. The host
side adds:

| Thing | Where / check | Notes |
| --- | --- | --- |
| rmw_zenoh_cpp 0.1.11 | `dpkg-query -W ros-humble-rmw-zenoh-cpp ros-humble-zenoh-cpp-vendor` -> `0.1.11-*` (the version setup.sh pins) | from ROS apt **testing**, held (`apt-mark hold`): 0.1.9 loses wakeups (demo/l3/README.md trap 2a). The host runs the stock router, the island gateway and run-board.sh's gate, probe and scenario on it |
| Autoware 1.5.0 | `/opt/autoware/1.5.0` | `just l3 host-ws` and `just l3 rviz` build and run against it. Its own `setup.bash` exports the Cyclone RMW and a `CYCLONEDDS_URI` (trap 8); the `l3-*` scripts override both |
| Docker with BuildKit | `docker buildx version`; your user in `docker` | the Autoware image is 5.3 GB |
| pyserial | `python3 -c 'import serial'` | `just l3 peer` sets the FTDI low-latency flag with it (else 16 ms per frame) |
| DCD-LZ FTDI cable on lpuart2 | `ls /dev/serial/by-id/` | this host's is `usb-FTDI_FT232R_USB_UART_B001UCTE-if00-port0`; another machine exports `L3_PEER_TTY=/dev/serial/by-id/<its adapter>` (read by `just l3 peer` and run-board.sh) |
| an X display | `just island doctor` checks it | only for RViz and the buttons window; **`:1` on the demo host is a user's desktop session**, not a demo VNC (trap 12): use your own (`vncserver :N`, `VNC_DISPLAY=:N`) |

## 2. Clone and the island

```sh
git clone https://github.com/NEWSLabNTU/2026-rtss-work-demo.git
cd 2026-rtss-work-demo
git submodule update --init third-party/safety-island
git -C third-party/safety-island submodule update --init third-party/nano-ros
git -C third-party/safety-island/third-party/nano-ros submodule update --init \
    packages/cli/third-party/play_launch packages/rmw/zenoh/zpico-sys/zenoh-pico
```

Not `--recursive` (nano-ros carries PX4, NuttX, Cyclone, XRCE and QEMU
trees none of this reads). Then the island's runbook, sections 3-6, inside
the submodule: the nano-ros tools, play_launch and the doctor, the Zephyr
4.4 toolchain, the model and the board image, e.g.

```sh
third-party/safety-island/scripts/ienv.sh 'just doctor'
third-party/safety-island/scripts/ienv.sh 'just board-build'
```

The image lands at
`third-party/safety-island/build-board/zephyr/zephyr.elf`, the ELF
run-board.sh flashes.

On a host whose home directory is on a slow or busy disk, also make the
board tooling's venv (island issue #6), once per checkout:

```sh
third-party/safety-island/scripts/ienv.sh 'just board-venv'
```

run-board.sh then runs `pyocd` and the SWD scripts from
`third-party/safety-island/.venv-board` (preflight prints `board venv ...`);
without it they import pyocd from `~/.local` as before.

## 3. The host side

In this checkout, the island built by section 2:

```sh
just l3 host-ws        # build/l3-host-ws: overlay, takeover_demo, the C++ gate (~20 s)
just l3 container      # the Autoware image, sai-l3-autoware:1.5.0-c9-pl021
just eval contract-check    # the evaluation contracts, its CI job, under env -i
```

- `just l3 host-ws` is what run-board.sh's gate needs (its preflight refuses
  without it).
- `just l3 container` tags `sai-l3-autoware:1.5.0-c9-pl021` (main's overlay
  with phase9-C8's diagnostic graph timeout, play_launch 0.21.0; the tag
  before 2026-10-31 was `1.5.0-c8`, play_launch 0.12.0, deleted from the
  demo host 2026-11-01 with c8-p14, w9 and w24), the tag `just l3 autoware`,
  `demo/l3/container/run.sh` and run-board.sh all default to. A cold build is
  about 7.7 min (the 1.85 GiB localrepo download is most of it); cached, a
  few seconds. The bare `sai-l3-autoware:1.5.0` tag on the demo host is W3's
  old image (no rmw_zenoh 0.1.10, no rclcpp patch): do not run it.
- `just eval contract-check` ends `<n> contract(s) checked; every verdict as expected`,
  with the CI's pinned play_launch (0.23.0, rlm v0.3.2, since 2026-11-02:
  the contracts state the resume gap, `supervise: { resume: ... }`;
  0.22.1 before it; 0.21.0 since 2026-10-31: the takeover contracts state the island's
  supervised comfortable stop and floor, demo/l3/contracts/README.md). The
  15 verdicts are the same under both.
- The image launches Autoware with its own play_launch (0.21.0, the
  Dockerfile's `PLAY_LAUNCH_VERSION`): a launcher only, and it reads no
  island contract. The checker of record is `just eval contract-check`'s pinned wheel
  in `build/l3-ci`. run-board.sh's budget table reads `play_launch check
  --explain` from the HOST's PATH (`PLAY_LAUNCH_CHECK` overrides), which
  must be >= 0.23.0 since phase 10 G4: the island contract states
  `supervise: { resume: ... }`, which 0.22.1 does not parse (and >= 0.22.1
  since island phase 16, for `early:`).

## 4. Real-time limits (optional, measured without)

The host availability gate (run-board.sh's default `RB_GATE`, through
`gate-rt`) runs SCHED_FIFO 20 with `mlockall` when the shell's rtprio limit
allows it, else SCHED_OTHER with `gate-rt: SCHED_FIFO 20 not permitted
(ulimit -r 0); running SCHED_OTHER` in `build/timeline/<id>/gate.stdout`.
Every round measured so far, this validation included, ran it SCHED_OTHER.
The container's copy needs nothing from the host: `run.sh` passes `--cap-add
SYS_NICE --ulimit rtprio=20 --ulimit memlock=-1`.

To give the host gate the real-time class, as root:

```sh
printf '%s\n' "$USER  -  rtprio   20" "$USER  -  memlock  unlimited" \
    > /etc/security/limits.d/90-$USER-rt.conf
```

and verify in the shell that will run run-board.sh (`just island doctor` prints
the same): `ulimit -r` -> `20`. The file is read by `pam_limits` at login, so
only a NEW session gets it, and only one whose PAM stack runs `pam_limits`:
on the demo host `login`, `sshd` and `gdm-password` do, while `xrdp-sesman`
and anything started by the systemd user manager (a `screen` from a user
service, this validation's shell) do not and keep `ulimit -r` at 0. There,
add `session required pam_limits.so` to `/etc/pam.d/common-session`, or set
`LimitRTPRIO=20` for `user@.service`.

## 5. Run the acts

Check that nothing else uses the board or the demo: `docker ps` shows no
`sai-l3*` container and `pgrep -af run-board` nothing (run-board.sh's
preflight refuses either, and takes the demo lock
`${XDG_RUNTIME_DIR:-/tmp}/sai-demo.lock` itself; do not wrap it in `flock`).

In this checkout:

```sh
tools/eval/run-board.sh encore w21-e1
tools/eval/run-board.sh a w21-a1
tools/eval/run-board.sh b w21-b1
```

Each run flashes `third-party/safety-island/build-board/zephyr/zephyr.elf`, starts the stock router
(7447) and the gateway (`just l3 peer`, the serial link at 921,600 baud),
resets the board, waits for the island to join, starts Autoware in the
container until `Startup complete`, then the gate and the probe, settles
15 s, runs the act, reads the trace and the violation record over SWD,
tears everything down and prints the table, the VERDICT and one SUMMARY
line. Everything lands in `build/timeline/<id>/` (`run.log`, `summary.txt`).
About 70-80 s per act on a warm host (validation: encore 71 s, a 79 s, b
81 s, flash to SUMMARY).

- encore: HPC loss (the gate SIGSTOPped), the island's emergency stop, then
  recovery; a: ODD exit, the driver takes over after 3 s; b: ODD exit,
  nobody answers, the comfortable stop to standstill.
- Exit 0 PASS, 1 FAIL, 3 REFUSED (a preflight finding, one line naming it,
  before anything is flashed, or at the act), 4 VOID (the probe or the gate
  did not run through the act; the scenario's own verdict is not evidence).
  With `--sim carla` a run is also VOID when its world went down before the
  ego drove (CARLA exited, the scenario side's world server or bridge
  exited, or the SSv2 scenario ended), named in the VOID reason, and REFUSED
  when CARLA did not answer RPC at its start (`RB_CARLA_TIMEOUT`, 360 s per
  start) even after one restart (`RB_CARLA_RESTARTS`, 1); see
  demo/carla/README.md trap 25.
- The preflight refuses above a 1-min load of 35 (`RB_LOAD_MAX`), after
  waiting up to 180 s (`RB_LOAD_WAIT`): an overloaded host makes Autoware
  withdraw availability and the island correctly escalates (phase9-C6).
- `--dry-run` prints every step; `--no-flash` keeps the image on the board
  (but still resets it; `--keep-boot` below does not);
  `--target qemu` runs the same act against the QEMU island
  (`just island trace-qemu-build` first). `tools/eval/run-board.sh --help` has
  every option and variable.

### Several acts on one boot (phase9-W2)

The acts above flash and reset the board each time. To run them back to
back on one boot (the booth), keep the island's link up between them and
re-arm the trace window instead:

```sh
tools/eval/run-board.sh --keep-link encore w2-e2
tools/eval/run-board.sh --keep-boot --keep-link a w2-a2
tools/eval/run-board.sh --keep-boot b w2-b2
```

- `--keep-link` leaves the gateway (and the router, if the run started it)
  up after the act, the island joined, and records their process groups in
  `build/timeline/link.state`. Autoware, the gate and the probe are still
  stopped, so the next act starts from a fresh Autoware as before.
- `--keep-boot` uses that link: no flash and no reset; at step 1 it re-arms
  the trace window (`readout.py --rearm-only`: `readout: re-armed: window 2
  since boot ...`), and the new window opens when this act's availability
  stream starts (third-party/safety-island/docs/tracing.md section 8, "Re-arming"). Its preflight
  refuses without a live kept link (`REFUSED no kept link ...`), when the
  tty is held by anything but the kept gateway, or when `--elf` is not the
  image the kept link's run flashed. Add `--keep-link` again for one more
  act; the last act without it tears the link down.
- `run-board.sh --link-down` stops a kept link by hand (after an
  interrupted chain). A plain run refuses while a kept link holds the tty
  and says so.
- The SUMMARY of a re-armed act reads `trace-check PASS (window <n> of the
  boot)`; its `stored` count is the boot's (the violation record is never
  drained).
- Why the link is kept and not restarted: the island rejoined a restarted
  gateway, without a reset, only after 107 s (zenoh-pico's reconnect), so
  each act would wait out most of 2 minutes at step 4.

`--late-join` (phase9-W12) holds the island's core halted from step 1 and
resets it only after Autoware, the gate and the probe are up (step 6b): the
island joins a running Autoware.

### The floor acts (island phase 15, S4; phase 16)

The emergency stop is supervised to standstill (island route 3: the
handler's emergency call + 4485 + 136 ms) and, since island phase 16, its
response is checked first (route 4: the call + 1319 + 136 ms, the vehicle
must have shed 0.25 m/s or stopped). Its three failures are injected
on a test image of their own, built beside the gate image (the gate image
carries none of the hooks):

```sh
third-party/safety-island/scripts/ienv.sh 'just board-build-floor-inject'
tools/eval/run-board.sh floor-drop  s4-fd1   # the emergency operate request is not sent
tools/eval/run-board.sh floor-stall s4-fs1   # the operator's tick stops once OPERATING
tools/eval/run-board.sh floor-hold  s4-fh1   # the island sees 1000 mm/s (RB_FLOOR_HOLD_MM_S)
```

Each is the encore (HPC loss) with its word written over SWD
(`violations.py floor-inject`) once the vehicle drives, and flashes
`build-board-floor-inject/zephyr/zephyr.elf` unless `--elf` says otherwise.
Since island phase 16 every one of them is caught by route 4 at the
response bound, 1455 ms after the emergency call, not by route 3 at 4621:
drop and stall end at standstill on the supervisor's direct path, whose own
response check is met (no false early verdict); hold ends in the latched
vehicle-side fault at route 4's second verdict, one response span (1455 ms)
after the first, the braking command and hazard lights kept, and (island
phase 15, S7) mrm_state MRM_FAILED / EMERGENCY_STOP on the wire, which
Autoware's vehicle_cmd_gate treats as the emergency it already was. `tools/eval/floor_check.py` judges the record and the trace
(`<dir>/floor.txt`); the SUMMARY reads `floor-<kind> check PASS|FAIL`, and
the table adds `floor <n>/<m> PASS`. Flash the gate image (a plain act)
afterwards: the floor image is not the demo's.

`floor-stall-after` (island phase 15, S6) is the encore with the
handler's fault tick overrun (`RB_FLOOR_OVERRUN_MS`, default 300), so route
0 latches and the direct path brakes; the emergency operator takes the
command over on its first OPERATING tick and then stalls. The direct path
must resume the operator's slot after three of its periods (99 ms) and stop
the vehicle, with no route-3 or route-4 miss and no vehicle-side fault.
`floor_check.py stall-after` judges the record (`resumed_1`,
`resume_silent_ms_1`, `vehicle_fault`) and the probe's braking commands
(the longest gap after the stall, standstill). It replaced S4's act b
observation, which the goal ended before route 2's due.

The presenter's manual path (one terminal per part: `just l3 router`,
`just l3 autoware`, `just l3 takeover`, `just l3 peer` then reset the board, `just l3 run`,
`just l3 rviz`, `just l3 button`) is in demo/l3/README.md, "Run it". It uses the same
image and the same `L3_PEER_TTY`; run-board.sh is the path that records
evidence.

## 6. Host traps

Each of these cost a session on the demo host:

- `:1` is a user's desktop, not the demo's VNC (demo/l3/README.md trap 12).
- `ros2 topic echo` without `--no-daemon` answers for the wrong RMW: a daemon
  started under Cyclone answers for itself ("does not appear to be
  published" for a topic at 10 Hz; trap 9). Use `--no-daemon` or `just
  l3 nodes`.
- `/opt/autoware/1.5.0/setup.bash` itself exports `RMW_IMPLEMENTATION=
  rmw_cyclonedds_cpp` and a `CYCLONEDDS_URI`, not only `autoware-env.bash`
  (trap 8); `l3-env` sets the zenoh RMW after sourcing it.
- A shared domain is a shared namespace. The demo runs on domain 10. On
  Cyclone, two stacks on one domain leave no participant creatable and every
  host node dies with `rcl node's rmw handle is invalid`;
  on zenoh, a second stack on one host needs its own router port and domain
  (demo/l3/README.md, "Run it": `just l3 router 7461`).
- `pkill -f play_launch` (or any name pattern) hits every project on the
  box, and kills the shell running it when the pattern is in its own command
  line (trap 11). run-board.sh tears down only its own process groups.
- The host overlay shadow above (section 0).

## Validation record

2026-10-13, phase9-W21, the demo host (load 5-8), a fresh worktree of `main`
at `13ff8e5` (nano-ros `43fc1c2f7`), every step above in order through
`scripts/ienv.sh`, in the island repo before the split (the commands then
ran there; section 2 is their place now). The submodule clone used `--reference` to a local
nano-ros clone (a plain one from GitHub had not finished in 20 min). The
image: `just board-build` exit 0, ELF sha256 `0ebd641254a98cf0...`, the
region table of the island runbook's section 6; `sai-l3-autoware:1.5.0-c8` rebuilt fully cached
(the same image id, `412a94ab5a40...`); `just eval contract-check` 14/14. The host
gate ran SCHED_OTHER (`ulimit -r` 0 in this shell, section 4).

```
SUMMARY w21-e1 encore: PASS; load 5.33 at act; table 8/8 PASS, total 3522.30 of 4909.67 ms; trace-check PASS; stored 1 (silence-runtime x1); serial in act 0/0 (overruns/bad frames); heap peak 66184 of 107008 B
SUMMARY w21-a1 a: PASS; load 7.89 at act; table 6/6 PASS; trace-check PASS; stored 1 (silence-runtime x1); serial in act 0/0 (overruns/bad frames); heap peak 66184 of 107008 B
SUMMARY w21-b1 b: PASS; load 7.94 at act; table 15/15 PASS, total 15350.55 of 20450.67 ms; trace-check PASS; stored 1 (silence-runtime x1); serial in act 0/0 (overruns/bad frames); heap peak 66232 of 107008 B
```

"stored 1 (silence-runtime x1)" is the known
`silence-runtime /mrm_handler/operation_mode_availability` verdict at
arming (phase-9 open items, W3); every act has it.

2026-10-13, phase9-W2, the same worktree on branch `phase9-w2-w12` (ELF
sha256 `cc55cfcc7a4a4cfd...`), three acts on one boot with section 5's
"Several acts on one boot" commands:

```
SUMMARY w2-e2 encore: PASS; load 16.10 at act; table 8/8 PASS, total 3472.83 of 4909.67 ms; trace-check PASS; stored 1 (silence-runtime x1); serial in act 0/0 (overruns/bad frames); heap peak 66432 of 107008 B
SUMMARY w2-a2 a: PASS; load 20.93 at act; table 6/6 PASS; trace-check PASS (window 2 of the boot); stored 1 (silence-runtime x1); serial in act 0/0 (overruns/bad frames); heap peak 66432 of 107008 B
SUMMARY w2-b2 b: PASS; load 29.62 at act; table 15/15 PASS, total 15698.33 of 20450.67 ms; trace-check PASS (window 3 of the boot); stored 1 (silence-runtime x1); serial in act 0/0 (overruns/bad frames); heap peak 66432 of 107008 B
```
