#!/usr/bin/env python3
"""Read-only probe of the CARLA ego for a two-host act (`just carla::probe`).

Writes JSON lines (one object per line, `wall` = UTC wall clock, ISO 8601) to --out:

  {"kind": "hero",  ...}  every --period s of wall time: the hero's (role_name=hero)
                          map-frame pose (CARLA y negated), speed, CARLA frame and sim time,
                          or "present": false when there is no hero
  {"kind": "clock_gap", ...}  /clock (ROS, this process's RMW and domain) not received for
                          more than --gap-ms of wall time, with the sim-time step across it
  {"kind": "clock_back", ...} /clock going backwards (an episode change)

It never spawns an actor, never applies control and never changes world settings: it
only reads CARLA's actor list and the /clock topic. Ctrl-C ends it.
"""
import argparse
import datetime
import json
import math
import sys
import threading
import time

import carla
import rclpy
from rclpy.node import Node
from rclpy.qos import QoSProfile, ReliabilityPolicy, HistoryPolicy
from rosgraph_msgs.msg import Clock


def utc():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds")


class Out:
    def __init__(self, path):
        self.f = open(path, "a", buffering=1)
        self.lock = threading.Lock()

    def write(self, obj):
        obj = {"wall": utc(), **obj}
        with self.lock:
            self.f.write(json.dumps(obj) + "\n")


class ClockWatch(Node):
    def __init__(self, out, gap_ms):
        super().__init__("rtss_hero_probe")
        self.out, self.gap = out, gap_ms / 1000.0
        self.last_wall = None
        self.last_sim = None
        qos = QoSProfile(depth=10, history=HistoryPolicy.KEEP_LAST, reliability=ReliabilityPolicy.BEST_EFFORT)
        self.create_subscription(Clock, "/clock", self.on_clock, qos)
        self.create_timer(0.05, self.check_silence)
        self.silent_reported = False

    def on_clock(self, msg):
        now = time.monotonic()
        sim = msg.clock.sec + msg.clock.nanosec * 1e-9
        if self.last_wall is not None:
            dw = now - self.last_wall
            if dw > self.gap:
                self.out.write({"kind": "clock_gap", "wall_gap_ms": round(dw * 1000, 1),
                                "sim_before": round(self.last_sim, 3), "sim_after": round(sim, 3),
                                "sim_step_ms": round((sim - self.last_sim) * 1000, 1)})
            if sim < self.last_sim:
                self.out.write({"kind": "clock_back", "sim_before": round(self.last_sim, 3), "sim_after": round(sim, 3)})
        self.last_wall, self.last_sim = now, sim
        self.silent_reported = False

    def check_silence(self):
        # a gap that has not ended yet: report it once while it lasts, then again when it ends
        if self.last_wall is None or self.silent_reported:
            return
        dw = time.monotonic() - self.last_wall
        if dw > max(self.gap, 1.0):
            self.out.write({"kind": "clock_silent", "since_ms": round(dw * 1000, 1), "sim_last": round(self.last_sim, 3)})
            self.silent_reported = True


def poll_hero(out, host, port, period, role, stop, clock):
    client = carla.Client(host, port)
    client.set_timeout(10.0)
    while not stop.is_set():
        t0 = time.monotonic()
        try:
            world = client.get_world()
            snap = world.wait_for_tick(2.0)
            hero = None
            for a in world.get_actors().filter("vehicle.*"):
                if a.attributes.get("role_name") == role:
                    hero = a
                    break
            rec = {"kind": "hero", "frame": snap.frame, "sim": round(snap.timestamp.elapsed_seconds, 3),
                   "ros_clock": None if clock.last_sim is None else round(clock.last_sim, 3)}
            if hero is None:
                rec["present"] = False
            else:
                t = hero.get_transform()
                v = hero.get_velocity()
                c = hero.get_control()
                rec.update({"present": True, "id": hero.id,
                            "x": round(t.location.x, 2), "y": round(-t.location.y, 2),
                            "yaw": round(-t.rotation.yaw, 1),
                            "speed": round(math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z), 3),
                            "throttle": round(c.throttle, 3), "brake": round(c.brake, 3),
                            "steer": round(c.steer, 3), "hand_brake": c.hand_brake})
            out.write(rec)
        except RuntimeError as e:
            out.write({"kind": "hero", "ticking": False, "error": str(e)})
        stop.wait(max(0.0, period - (time.monotonic() - t0)))


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--out", required=True)
    p.add_argument("--host", default="localhost")
    p.add_argument("--port", type=int, default=2000)
    p.add_argument("--role", default="hero")
    p.add_argument("--period", type=float, default=1.0)
    p.add_argument("--gap-ms", type=float, default=200.0)
    args = p.parse_args()

    out = Out(args.out)
    out.write({"kind": "start", "period": args.period, "gap_ms": args.gap_ms})
    stop = threading.Event()
    rclpy.init()
    node = ClockWatch(out, args.gap_ms)
    th = threading.Thread(target=poll_hero, args=(out, args.host, args.port, args.period, args.role, stop, node), daemon=True)
    th.start()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
    finally:
        stop.set()
        out.write({"kind": "stop"})
        node.destroy_node()
        if rclpy.ok():
            rclpy.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
