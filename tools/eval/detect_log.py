#!/usr/bin/env python3
"""CenterPoint against known parked cars, for the LiDAR channel-count choice.

Run beside an act of demo/carla/scenarios/town01_island_perception.xosc (four parked
cars in the opposite lane). It reads CenterPoint's objects (base_link frame) and the
ego's pose (map), places each detection in the map, and matches it to the parked cars
within --match m. Ctrl-C (SIGINT/SIGTERM) prints, per parked car: the range at which it
was first detected, and the share of CenterPoint frames that detected it while it was
within --near m of the ego. Also the frame rate and the false detections (not near a
parked car) per frame.

  detect_log.py [--out run.json] [--near 50] [--match 3.0]
Environment: the L3 host environment (demo/l3/container/bin/l3-env), domain 10.
"""
import argparse
import json
import math
import signal
import sys
import time

import rclpy
from rclpy.node import Node
from rclpy.qos import qos_profile_sensor_data
from autoware_perception_msgs.msg import DetectedObjects
from nav_msgs.msg import Odometry

TOPIC = '/perception/object_recognition/detection/centerpoint/objects'
PARKED = [(290.0, -133.5), (255.0, -133.5), (215.0, -133.5), (175.0, -133.5)]


class DetectLog(Node):
    def __init__(self, a):
        super().__init__('detect_log')
        self.a = a
        self.pose = None
        self.frames = 0
        self.false = 0
        self.t0 = None
        self.near_frames = [0] * len(PARKED)
        self.hit_frames = [0] * len(PARKED)
        self.first = [None] * len(PARKED)
        self.create_subscription(Odometry, '/localization/kinematic_state', self.on_pose, 10)
        self.create_subscription(DetectedObjects, TOPIC, self.on_objects, qos_profile_sensor_data)

    def on_pose(self, m):
        p, q = m.pose.pose.position, m.pose.pose.orientation
        yaw = math.atan2(2 * (q.w * q.z + q.x * q.y), 1 - 2 * (q.y * q.y + q.z * q.z))
        self.pose = (p.x, p.y, yaw)

    def on_objects(self, m):
        if self.pose is None:
            return
        self.t0 = self.t0 or time.monotonic()
        self.frames += 1
        ex, ey, yaw = self.pose
        c, s = math.cos(yaw), math.sin(yaw)
        seen = set()
        for o in m.objects:
            b = o.kinematics.pose_with_covariance.pose.position
            x, y = ex + c * b.x - s * b.y, ey + s * b.x + c * b.y
            k = min(range(len(PARKED)), key=lambda i: math.dist((x, y), PARKED[i]))
            if math.dist((x, y), PARKED[k]) <= self.a.match:
                seen.add(k)
            else:
                self.false += 1
        for i, pk in enumerate(PARKED):
            r = math.dist((ex, ey), pk)
            if r <= self.a.near:
                self.near_frames[i] += 1
                self.hit_frames[i] += i in seen
            if i in seen and self.first[i] is None:
                self.first[i] = round(r, 1)

    def summary(self):
        dt = (time.monotonic() - self.t0) if self.t0 else 0.0
        cars = [{'car': i, 'at': PARKED[i], 'first_detected_m': self.first[i],
                 'frames_within_near': self.near_frames[i],
                 'detected_share': round(self.hit_frames[i] / self.near_frames[i], 3) if self.near_frames[i] else None}
                for i in range(len(PARKED))]
        return {'frames': self.frames, 'hz': round(self.frames / dt, 2) if dt else None,
                'false_per_frame': round(self.false / self.frames, 3) if self.frames else None,
                'near_m': self.a.near, 'match_m': self.a.match, 'cars': cars}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default=None)
    ap.add_argument('--near', type=float, default=50.0)
    ap.add_argument('--match', type=float, default=3.0)
    a = ap.parse_args()
    rclpy.init()
    n = DetectLog(a)
    stop = []
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda *_: stop.append(1))
    while not stop:
        rclpy.spin_once(n, timeout_sec=0.2)
    out = n.summary()
    js = json.dumps(out, indent=1)
    print(js)
    if a.out:
        open(a.out, 'w').write(js + '\n')
    n.destroy_node()
    rclpy.try_shutdown()
    return 0


if __name__ == '__main__':
    sys.exit(main())
