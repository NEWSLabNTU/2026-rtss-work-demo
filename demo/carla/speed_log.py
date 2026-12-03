#!/usr/bin/env python3
"""Read-only: the ego's speed as the vehicle reports it to Autoware (acb_bridge's
/vehicle/status/velocity_status), one JSON line per message batch, with wall and ROS stamps.
For the peak speed of each act (the spec-physics overshoot check). Runs on the ego's domain
(rmw_zenoh_cpp 10 through the laptop's router, as `just carla::probe`).

Usage: speed_log.py <out.jsonl> [--every 0.25]
"""
import argparse
import json
import time

import rclpy
from autoware_vehicle_msgs.msg import VelocityReport
from rclpy.node import Node
from rclpy.qos import qos_profile_sensor_data


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--every", type=float, default=0.25, help="seconds between written samples")
    a = ap.parse_args()
    rclpy.init()
    node = Node("rtss_speed_log")
    out = open(a.out, "a", buffering=1)
    last = [0.0]

    def on_msg(m):
        now = time.time()
        if now - last[0] < a.every:
            return
        last[0] = now
        out.write(json.dumps({"wall": round(now, 3),
                              "stamp": m.header.stamp.sec + m.header.stamp.nanosec * 1e-9,
                              "v": round(m.longitudinal_velocity, 3)}) + "\n")

    node.create_subscription(VelocityReport, "/vehicle/status/velocity_status", on_msg,
                             qos_profile_sensor_data)
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
