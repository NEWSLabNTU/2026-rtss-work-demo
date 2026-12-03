#!/usr/bin/env python3
"""The booth's fault injector: the laptop's SSv2 scenario presses its buttons.

  act_listener.py [--port 7470] [--allow 192.168.71.1] [--web http://127.0.0.1:8082]

Two-host counterpart of tools/eval/scenario.py's act daemon (one host, a unix
socket). SSv2 runs on the laptop; a scenario's CustomCommandAction runs
demo/carla/act_trigger.py with SAI_ACT_TRIGGER="... udp:192.168.71.2:7470",
which sends one datagram here. `booth.sh fault <verb>` sends the same datagram
from this host (127.0.0.1 is always allowed). Verbs, a fixed list:

  hpc-lost         S1, the main computer lost: freeze rtss-ego and
                   rtss-takeover (all of Autoware and the heartbeat). The
                   routers and the island gateway stay up: the vehicle network.
  planner-stuck    S3b: freeze the motion and behavior planning containers.
                   Control (the trajectory follower, vehicle_cmd_gate) and the
                   heartbeat keep running: the trajectory goes stale.
  planner-stuck-silent
                   S3b with Autoware's own topic monitors frozen too
                   (/system/component_state_monitor/container): only the
                   island can see the stale trajectory.
  clear            thaw everything above (booth.sh down runs it first)
  hpc-loss         the old encore: SIGSTOP the availability gate only
  hpc-restore      SIGCONT it

A freeze is the cgroup v2 freezer (cgroup.freeze): the processes stay alive
and hold their connections, as a hung process does. play_launch gives every
node and container its own group under rtss-ego.service; a target is found by
its node id (play_launch's web API -> pid -> /proc/<pid>/cgroup), not by the
group's name, which is not unique ("container", "container_2", ...).

Freezing is asynchronous. Each fault logs two stamps: the request, and the
moment cgroup.events reads "frozen 1" for every target group (the fault's t0
for the timing runs). Lines carry UTC wall and CLOCK_MONOTONIC stamps on
stdout (build/booth/act.log under booth.sh). The standard library only.
"""
import argparse
import datetime
import json
import os
import signal
import socket
import subprocess
import sys
import time
import urllib.request

PLANNING = [
    "container:/planning/scenario_planning/lane_driving/motion_planning/motion_planning_container",
    "container:/planning/scenario_planning/lane_driving/behavior_planning/behavior_planning_container",
]
MONITORS = ["container:/system/component_state_monitor/container"]
UNITS = ["rtss-ego", "rtss-takeover"]
frozen_groups = []  # what this process froze, for `clear`


def say(msg):
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%H:%M:%S.%f")[:-3]
    print(f"act_listener {now} mono={time.monotonic():.6f}: {msg}", flush=True)


def gate_pid():
    # gate-rt execs the binary, so its comm is availability_gate's (15 chars).
    out = subprocess.run(["pgrep", "-u", str(os.getuid()), "-x", "availability_ga"],
                         capture_output=True, text=True).stdout.split()
    return int(out[0]) if len(out) == 1 else None


def unit_group(unit):
    cg = subprocess.run(["systemctl", "--user", "show", "-p", "ControlGroup", "--value", unit],
                        capture_output=True, text=True).stdout.strip()
    if not cg:
        raise RuntimeError(f"{unit} has no control group (not running?)")
    return "/sys/fs/cgroup" + cg


def node_groups(web, ids):
    with urllib.request.urlopen(f"{web}/api/nodes", timeout=3) as r:
        nodes = {n["id"]: n for n in json.load(r)}
    groups = []
    for i in ids:
        pid = nodes.get(i, {}).get("pid")
        if not pid:
            raise RuntimeError(f"{i}: not running under play_launch")
        with open(f"/proc/{pid}/cgroup") as f:
            groups.append("/sys/fs/cgroup" + f.read().strip().split("::", 1)[1])
    return groups


def set_frozen(groups, on):
    for g in groups:
        with open(f"{g}/cgroup.freeze", "w") as f:
            f.write("1" if on else "0")


def wait_frozen(groups, on, timeout=5.0):
    want = f"frozen {1 if on else 0}"
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if all(want in open(f"{g}/cgroup.events").read() for g in groups):
            return True
        time.sleep(0.0005)
    return False


def last_heartbeat():
    """The frozen availability gate's last publish: its /dev/shm count record
    ("<samples> <CLOCK_MONOTONIC ns>"), which the freeze leaves as it was."""
    pid = gate_pid()
    if pid is None:
        return None
    try:
        with open(f"/dev/shm/sai-availability-gate-{pid}.count") as f:
            return int(f.read().split()[1]) / 1e9
    except (OSError, IndexError, ValueError):
        return None


def freeze(verb, groups):
    say(f"{verb}: freeze requested ({len(groups)} group(s))")
    set_frozen(groups, True)
    frozen_groups.extend(g for g in groups if g not in frozen_groups)
    if wait_frozen(groups, True):
        say(f"{verb}: frozen (t0) {' '.join(os.path.basename(g) for g in groups)}")
    else:
        say(f"{verb}: NOT frozen within 5 s")


def clear():
    # Thaw what this process froze, and any target group that reads frozen
    # (a listener restarted mid-fault forgets its list).
    groups = list(frozen_groups)
    for u in UNITS:
        try:
            g = unit_group(u)
        except RuntimeError:
            continue
        for root, dirs, files in os.walk(g):
            if "cgroup.freeze" in files and open(f"{root}/cgroup.freeze").read().strip() == "1":
                groups.append(root)
    pid = gate_pid()  # the old encore's SIGSTOP, too
    if pid is not None:
        os.kill(pid, signal.SIGCONT)
    groups = sorted(set(groups), key=len, reverse=True)
    if not groups:
        say("clear: nothing frozen")
        return
    set_frozen(groups, False)
    frozen_groups.clear()
    say(f"clear: thawed {len(groups)} group(s)"
        + ("" if wait_frozen(groups, False) else " (some still read frozen)"))


def run(verb, web):
    if verb in ("hpc-loss", "hpc-restore"):
        pid = gate_pid()
        if pid is None:
            say(f"{verb}: no single availability gate running; nothing done")
            return
        sig = signal.SIGSTOP if verb == "hpc-loss" else signal.SIGCONT
        os.kill(pid, sig)
        say(f"{verb}: {sig.name} gate pid {pid}")
    elif verb == "hpc-lost":
        freeze(verb, [unit_group(u) for u in UNITS])
        hb = last_heartbeat()
        if hb is not None:
            # t_detect counts from here (L4: from the last heartbeat sent)
            wall_hb = time.time() - (time.monotonic() - hb)
            say(f"{verb}: last heartbeat published mono={hb:.6f} wall={wall_hb:.6f}")
    elif verb == "planner-stuck":
        freeze(verb, node_groups(web, PLANNING))
    elif verb == "planner-stuck-silent":
        freeze(verb, node_groups(web, PLANNING + MONITORS))
    elif verb == "clear":
        clear()
    else:
        say(f"unknown command {verb!r}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=7470)
    ap.add_argument("--allow", default="192.168.71.1")
    ap.add_argument("--web", default="http://127.0.0.1:8082", help="play_launch's web UI (the ego's)")
    a = ap.parse_args()
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("0.0.0.0", a.port))
    allowed = {a.allow, "127.0.0.1"}
    say(f"listening on udp {a.port}, from {' '.join(sorted(allowed))} only")
    while True:
        data, (host, _) = s.recvfrom(256)
        verb = data.decode(errors="replace").strip()
        if host not in allowed:
            say(f"ignored {verb!r} from {host}")
            continue
        try:
            run(verb, a.web)
        except (OSError, RuntimeError, ValueError) as e:
            say(f"{verb}: failed: {e}")


def stop(*_):
    clear()  # never leave the booth frozen
    sys.exit(0)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop)
    try:
        sys.exit(main())
    except KeyboardInterrupt:  # the unit's stop (KillSignal=SIGINT)
        stop()
