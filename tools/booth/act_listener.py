#!/usr/bin/env python3
"""The booth's act buttons over the link: the laptop's SSv2 scenario presses them.

  act_listener.py [--port 7470] [--allow 192.168.71.1]

Two-host counterpart of tools/eval/scenario.py's act daemon (one host, a unix
socket). SSv2 runs on the laptop; the encore's CustomCommandAction runs
demo/carla/act_trigger.py with SAI_ACT_TRIGGER="... udp:192.168.71.2:7470",
which sends one datagram here. Commands, as the act daemon's buttons:

  hpc-loss      SIGSTOP the availability gate: the stream to the island stops
                and the island alone detects it (its 0.5 s timeout)
  hpc-restore   SIGCONT it

Only datagrams from --allow are taken. Each press is one line with UTC wall
and CLOCK_MONOTONIC stamps on stdout (build/booth/act.log under booth.sh).
The standard library only.
"""
import argparse
import datetime
import os
import signal
import socket
import subprocess
import sys
import time


def gate_pid():
    # gate-rt execs the binary, so its comm is availability_gate's (15 chars).
    out = subprocess.run(["pgrep", "-u", str(os.getuid()), "-x", "availability_ga"],
                         capture_output=True, text=True).stdout.split()
    return int(out[0]) if len(out) == 1 else None


def say(msg):
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%H:%M:%S.%f")[:-3]
    print(f"act_listener {now} mono={time.monotonic():.3f}: {msg}", flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=7470)
    ap.add_argument("--allow", default="192.168.71.1")
    a = ap.parse_args()
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("0.0.0.0", a.port))
    say(f"listening on udp {a.port}, from {a.allow} only")
    sigs = {"hpc-loss": signal.SIGSTOP, "hpc-restore": signal.SIGCONT}
    while True:
        data, (host, _) = s.recvfrom(256)
        cmd = data.decode(errors="replace").strip()
        if host != a.allow:
            say(f"ignored {cmd!r} from {host}")
            continue
        if cmd not in sigs:
            say(f"unknown command {cmd!r} from {host}")
            continue
        pid = gate_pid()
        if pid is None:
            say(f"{cmd}: no single availability gate running; nothing done")
            continue
        os.kill(pid, sigs[cmd])
        say(f"{cmd}: {sigs[cmd].name} gate pid {pid}")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        sys.exit(main())
    except KeyboardInterrupt:  # the unit's stop (KillSignal=SIGINT)
        sys.exit(0)
