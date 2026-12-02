#!/usr/bin/env python3
"""Watch the CARLA world while a --sim carla act waits for the ego to drive.

  world_watch.py --out <file> [--carla-pgid <pg>] [--carla-log <log>]
                 [--csb-log <log>] [--ssv2-pid <pid>] [--junit <xml>] [--every 2]

run-board.sh --sim carla starts it beside the act (step 7). Every
--every seconds it checks what the act needs to be able to drive:

  - CARLA: its process group (just carla::server) has a live member;
  - the scenario side: just carla::sim's log has no `[node:/swb_carla_world]`
    or `[node:/scenario_world_bridge] Exited with code <n>` (play_launch's
    line; the world server exits 75 when CARLA went away or hung);
  - the SSv2 scenario (just carla::scenario) is still running.

The first time one fails it writes one line, every failure seen at that
check joined by "; ", to --out (written to a temporary name, then renamed,
so a reader never sees half a line) and exits 0. scenario.py reads
SCENARIO_WORLD_DOWN (that file) while it waits ENGAGE_SECS for the ego to
move: the act ends at once, exit 5, `FATAL: the world went down before the
ego drove: <line>`, and run-board.sh makes the run VOID with that reason
(it measures nothing of the island). Seen 2026-11-06/07 as a 300 s wait and
"no verdict": tcm-b2 (SSv2: Autoware stuck in INITIALIZING), tcm-b4 (CARLA
aborted, clmdep_msgpack type_error, at the world's Initialize), tcm-b5
(SSv2: clear_route failed; CARLA hung, the world server exited 75), swb-e3
(SSv2: spawning the ego failed).

After the ego drove the file is not read: the scenario ends on its own then.
The standard library only (python3 -I).
"""
import argparse
import os
import re
import sys
import time

EXITED = re.compile(r"\[node:/(swb_carla_world|scenario_world_bridge)\] Exited with code (-?\d+)")
ANSI = re.compile(r"\x1b\[[0-9;]*m")


def read(path):
    try:
        with open(path, errors="replace") as f:
            return ANSI.sub("", f.read())
    except OSError:
        return None


def state(pid):
    """A process's state letter (R, S, Z, ...), or None when it is gone."""
    t = read(f"/proc/{pid}/stat")
    if t is None:
        return None
    return t[t.rindex(")") + 2:].split()[0]


def group_alive(pg, proc="/proc"):
    """Whether process group `pg` has a member that is not a zombie."""
    for p in os.listdir(proc):
        if not p.isdigit():
            continue
        t = read(f"{proc}/{p}/stat")
        if t is None:
            continue
        f = t[t.rindex(")") + 2:].split()
        if len(f) > 2 and f[2] == str(pg) and f[0] != "Z":
            return True
    return False


def carla_why(log):
    """The line of carla.log that says how CARLA ended, if one does."""
    t = read(log) or ""
    for pat in (r"terminating with uncaught exception[^\n]*", r"Signal \d+ caught", r"Segmentation fault[^\n]*",
                r"Aborted[^\n]*", r"error: recipe `(?:carla-)?server`[^\n]*"):
        m = re.findall(pat, t)
        if m:
            return m[-1].split("CommonUnixCrashHandler")[0].strip()
    return ""


def bridge_exits(log):
    """play_launch's `Exited with code` lines of the scenario side, first one per node."""
    out = {}
    for node, code in EXITED.findall(read(log) or ""):
        out.setdefault(node, code)
    return [f"the scenario side's {n} exited with code {c}" for n, c in out.items()]


def junit_error(path):
    t = read(path) or ""
    m = re.search(r'<(?:error|failure)[^>]*message="([^"]*)"', t)
    if not m:
        return ""
    return m.group(1).replace("&quot;", '"').replace("&apos;", "'").replace("&lt;", "<") \
        .replace("&gt;", ">").replace("&amp;", "&")


def check(a):
    """Every failure seen now (an empty list: the world is up)."""
    why = []
    if a.carla_pgid and not group_alive(a.carla_pgid):
        c = carla_why(a.carla_log) if a.carla_log else ""
        why.append("CARLA exited" + (f" ({c})" if c else ""))
    if a.csb_log:
        why += bridge_exits(a.csb_log)
    if a.ssv2_pid:
        s = state(a.ssv2_pid)
        if s is None or s == "Z":
            j = junit_error(a.junit) if a.junit else ""
            why.append("the SSv2 scenario ended" + (f" (junit: {j})" if j else ""))
    return why


def write(out, line):
    tmp = out + ".tmp"
    with open(tmp, "w") as f:
        f.write(line + "\n")
    os.replace(tmp, out)


def selftest(chk):
    """bridge_exits / junit_error / carla_why on captured log lines (tools/eval/selftest.py)."""
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        p = os.path.join(d, "csb.log")
        with open(p, "w") as f:  # tcm-b5's csb.log
            f.write("2026-11-07T01:15:40.675299Z  INFO Startup complete: all nodes ready (nodes 3/3)\n"
                    "2026-11-07T01:18:00.814808Z \x1b[31mERROR\x1b[0m [node:/swb_carla_world] Exited with code 75\n"
                    "2026-11-07T01:19:01.889518Z ERROR [node:/scenario_world_bridge] Exited with code 75\n"
                    "2026-11-07T01:20:01.889518Z ERROR [node:/swb_carla_world] Exited with code 75\n")
        got = bridge_exits(p)
        chk(f"world_watch: the bridge's exits from csb.log: {got}",
            got == ["the scenario side's swb_carla_world exited with code 75",
                    "the scenario side's scenario_world_bridge exited with code 75"])
        with open(p, "w") as f:
            f.write("INFO Startup complete\n")
        chk("world_watch: a running bridge is no failure", bridge_exits(p) == [])
        j = os.path.join(d, "result.junit.xml")
        with open(j, "w") as f:  # tcm-b5's junit
            f.write('<testsuites failures="0" errors="1" tests="1"><testsuite><testcase>\n'
                    '<error type="AutowareError" message="Requested the service &quot;/api/routing/clear_route&quot;'
                    ' 10 times, but was not successful." /></testcase></testsuite></testsuites>\n')
        got = junit_error(j)
        chk(f"world_watch: the junit's error message: {got}",
            got == 'Requested the service "/api/routing/clear_route" 10 times, but was not successful.')
        c = os.path.join(d, "carla.log")
        with open(c, "w") as f:  # tcm-b4's carla.log
            f.write("terminating with uncaught exception of type clmdep_msgpack::v1::type_error: std::bad_cast"
                    "CommonUnixCrashHandler: Signal=6\nSignal 6 caught.\nAborted (core dumped)\n"
                    "error: recipe `server` failed with exit code 134\n")
        got = carla_why(c)
        chk(f"world_watch: how CARLA ended: {got}",
            got == "terminating with uncaught exception of type clmdep_msgpack::v1::type_error: std::bad_cast")
        a = argparse.Namespace(carla_pgid=os.getpgrp(), carla_log=c, csb_log=None, ssv2_pid=os.getpid(), junit=j)
        chk("world_watch: this process's own group and pid read as up", check(a) == [])
        a.ssv2_pid = 2 ** 22 + 1  # above pid_max's default: no such process
        got = check(a)
        chk(f"world_watch: a gone scenario with its junit error: {got}",
            got == ['the SSv2 scenario ended (junit: Requested the service "/api/routing/clear_route" 10 times,'
                    ' but was not successful.)'])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--carla-pgid", type=int)
    ap.add_argument("--carla-log")
    ap.add_argument("--csb-log")
    ap.add_argument("--ssv2-pid", type=int)
    ap.add_argument("--junit")
    ap.add_argument("--every", type=float, default=2.0)
    a = ap.parse_args()
    while True:
        why = check(a)
        if why:
            # the junit lands a moment after SSv2's own exit
            if a.junit and any(w.startswith("the SSv2 scenario ended") for w in why) and not junit_error(a.junit):
                time.sleep(3)
                why = check(a)
            line = "; ".join(why)
            write(a.out, line)
            print(f"world_watch: {time.strftime('%H:%M:%S')} {line}", flush=True)
            return 0
        time.sleep(a.every)


if __name__ == "__main__":
    sys.exit(main())
