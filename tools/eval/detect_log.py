#!/usr/bin/env python3
"""CenterPoint against known parked cars, for the LiDAR channel-count choice.

Run beside an act of demo/carla/scenarios/town01_island_perception.xosc (four parked
cars in the opposite lane). Two sources are scored the same way:

  centerpoint  /perception/object_recognition/detection/centerpoint/objects
               (DetectedObjects, base_link): placed in the map with the ego's pose at
               the message's own stamp (a pose history, not the latest pose)
  tracked      /perception/object_recognition/objects (PredictedObjects, map frame)

The parked cars are MiscObjects (a controller-less Vehicle is driven away by SSv2 as a
lane-following NPC); their positions are box centres. Map (x, y) = CARLA (x, -y), no
offset on Town01.

Per source and car: the range at the first match (<= --match m), the share of frames
matching it while it is within --near m of the ego, and the mean offset (dx, dy) of the
nearest object within 10 m (a systematic shift shows there). Plus frame rate and
unmatched objects per frame. SIGINT/SIGTERM prints the summary (and --out writes it).

  detect_log.py [--out run.json] [--near 50] [--match 3.0]
Environment: the L3 host environment (demo/l3/container/bin/l3-env), domain 10.
"""
import argparse
import bisect
import json
import math
import signal
import sys
import time

import rclpy
from rclpy.node import Node
from rclpy.qos import qos_profile_sensor_data
from autoware_perception_msgs.msg import DetectedObjects, PredictedObjects
from nav_msgs.msg import Odometry

# The scenario's MiscObjects: their positions are box centres (map frame).
PARKED = [(291.4, -133.5), (256.4, -133.5), (216.4, -133.5), (176.4, -133.5)]


def stamp(h):
    return h.stamp.sec + h.stamp.nanosec * 1e-9


class Score:
    def __init__(self, a):
        self.a = a
        self.frames = 0
        self.unmatched = 0
        self.t0 = None
        self.near = [0] * len(PARKED)
        self.hit = [0] * len(PARKED)
        self.first = [None] * len(PARKED)
        self.offs = [[] for _ in PARKED]

    def frame(self, ego, pts):
        self.t0 = self.t0 or time.monotonic()
        self.frames += 1
        seen = set()
        for p in pts:
            k = min(range(len(PARKED)), key=lambda i: math.dist(p, PARKED[i]))
            if math.dist(p, PARKED[k]) <= self.a.match:
                seen.add(k)
            else:
                self.unmatched += 1
        for i, pk in enumerate(PARKED):
            r = math.dist(ego, pk)
            if r <= self.a.near:
                self.near[i] += 1
                self.hit[i] += i in seen
            if i in seen and self.first[i] is None:
                self.first[i] = round(r, 1)
            if pts and r <= self.a.near:
                q = min(pts, key=lambda p: math.dist(p, pk))
                if math.dist(q, pk) <= 10.0:
                    self.offs[i].append((q[0] - pk[0], q[1] - pk[1]))

    def summary(self):
        dt = (time.monotonic() - self.t0) if self.t0 else 0.0
        cars = []
        for i in range(len(PARKED)):
            o = self.offs[i]
            cars.append({
                'car': i, 'centre': PARKED[i], 'first_match_m': self.first[i],
                'frames_within_near': self.near[i],
                'match_share': round(self.hit[i] / self.near[i], 3) if self.near[i] else None,
                'nearest_within_10m_frames': len(o),
                'mean_offset_dx_dy': [round(sum(v[0] for v in o) / len(o), 2),
                                      round(sum(v[1] for v in o) / len(o), 2)] if o else None})
        return {'frames': self.frames, 'hz': round(self.frames / dt, 2) if dt else None,
                'unmatched_per_frame': round(self.unmatched / self.frames, 3) if self.frames else None,
                'cars': cars}


class DetectLog(Node):
    def __init__(self, a):
        super().__init__('detect_log')
        self.a = a
        self.ts, self.poses = [], []  # pose history, sim time
        self.cp, self.tr = Score(a), Score(a)
        self.lag = []  # centerpoint: newest pose stamp - message stamp (s)
        self.create_subscription(Odometry, '/localization/kinematic_state', self.on_pose, 50)
        self.create_subscription(DetectedObjects, '/perception/object_recognition/detection/centerpoint/objects',
                                 self.on_cp, qos_profile_sensor_data)
        self.create_subscription(PredictedObjects, '/perception/object_recognition/objects', self.on_tr, 10)

    def on_pose(self, m):
        p, q = m.pose.pose.position, m.pose.pose.orientation
        yaw = math.atan2(2 * (q.w * q.z + q.x * q.y), 1 - 2 * (q.y * q.y + q.z * q.z))
        self.ts.append(stamp(m.header))
        self.poses.append((p.x, p.y, yaw))
        if len(self.ts) > 2000:
            del self.ts[:1000], self.poses[:1000]

    def pose_at(self, t):
        if not self.ts:
            return None
        i = bisect.bisect_left(self.ts, t)
        if i == 0:
            return self.poses[0]
        if i >= len(self.ts):
            return self.poses[-1]
        return self.poses[i] if self.ts[i] - t < t - self.ts[i - 1] else self.poses[i - 1]

    def on_cp(self, m):
        t = stamp(m.header)
        ego = self.pose_at(t)
        if ego is None:
            return
        self.lag.append(self.ts[-1] - t)
        ex, ey, yaw = ego
        c, s = math.cos(yaw), math.sin(yaw)
        pts = []
        for o in m.objects:
            b = o.kinematics.pose_with_covariance.pose.position
            pts.append((ex + c * b.x - s * b.y, ey + s * b.x + c * b.y))
        self.cp.frame((ex, ey), pts)

    def on_tr(self, m):
        ego = self.pose_at(stamp(m.header))
        if ego is None:
            return
        pts = [(o.kinematics.initial_pose_with_covariance.pose.position.x,
                o.kinematics.initial_pose_with_covariance.pose.position.y) for o in m.objects]
        self.tr.frame(ego[:2], pts)

    def summary(self):
        lag = sorted(self.lag)
        return {'near_m': self.a.near, 'match_m': self.a.match,
                'centerpoint_stamp_lag_s_p50': round(lag[len(lag) // 2], 3) if lag else None,
                'centerpoint': self.cp.summary(), 'tracked': self.tr.summary()}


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
    js = json.dumps(n.summary(), indent=1)
    print(js)
    if a.out:
        open(a.out, 'w').write(js + '\n')
    n.destroy_node()
    rclpy.try_shutdown()
    return 0


if __name__ == '__main__':
    sys.exit(main())
