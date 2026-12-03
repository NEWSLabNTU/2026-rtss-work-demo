#!/usr/bin/env python3
"""Read-only log of every vehicle in CARLA, once per period: role_name, blueprint, and the pose
in both frames (CARLA's, and the Autoware map's: x, -y, -yaw; Town01 has no map_origin.yaml,
so no offset). One JSON line per vehicle per sample, plus one per sample with the count.

`just carla::actors` runs it on the laptop. It spawns nothing, applies nothing, and never
touches the world's settings: CARLA runs synchronous under scensim's world server, so this
waits for the server's ticks (wait_for_tick) and reads each sample from that tick's snapshot.
A client that has seen no tick yet reads an empty actor list, which is why a bare
`world.get_actors()` right after connecting prints nothing; between scenarios nobody ticks,
and this prints {"ticking": false} instead.

Usage: actor_log.py [--host localhost] [--port 2000] [--period 1.0] [--all]
  --all: every actor, not only vehicles (sensors, walkers, props).
"""
import argparse
import json
import math
import sys
import time

import carla


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="localhost")
    ap.add_argument("--port", type=int, default=2000)
    ap.add_argument("--period", type=float, default=1.0)
    ap.add_argument("--all", action="store_true")
    a = ap.parse_args()
    client = carla.Client(a.host, a.port)
    client.set_timeout(10.0)
    world = None
    last = 0.0
    while True:
        # Every call may time out: between scenarios nobody ticks, and a booth cycle restarts
        # the server under us. Either way: say so, reconnect, go on.
        try:
            if world is None:
                world = client.get_world()  # a scenario may have loaded another episode
            snap = world.wait_for_tick(2.0)
        except RuntimeError:
            print(json.dumps({"wall": round(time.time(), 3), "ticking": False}), flush=True)
            world = None
            continue
        if time.monotonic() - last < a.period:
            continue
        last = time.monotonic()
        try:
            actors = world.get_actors()
            if not a.all:
                actors = actors.filter("vehicle.*")
            town = world.get_map().name.split("/")[-1]
        except RuntimeError:
            print(json.dumps({"wall": round(time.time(), 3), "ticking": False}), flush=True)
            world = None
            continue
        n = 0
        for act in actors:
            s = snap.find(act.id)
            if s is None:
                continue
            tf = s.get_transform()
            v = s.get_velocity()
            n += 1
            print(json.dumps({
                "frame": snap.frame, "sim_t": round(snap.timestamp.elapsed_seconds, 2),
                "id": act.id, "type": act.type_id, "role": act.attributes.get("role_name", ""),
                "parent": act.parent.id if act.parent else None,
                "carla": [round(tf.location.x, 2), round(tf.location.y, 2), round(tf.location.z, 2),
                          round(tf.rotation.yaw, 1)],
                "map": [round(tf.location.x, 2), round(-tf.location.y, 2), round(-tf.rotation.yaw, 1)],
                "speed": round(math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z), 2),
            }), flush=True)
        print(json.dumps({"frame": snap.frame, "sim_t": round(snap.timestamp.elapsed_seconds, 2),
                          "count": n, "map": town}), flush=True)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
