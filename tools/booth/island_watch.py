#!/usr/bin/env python3
"""island_watch.py: the safety island's messages, live, one line per change
(`just booth island-watch`, in a terminal of its own beside the demo).

It subscribes only, so it is safe beside a running act. ROS 2 domain 10 over
rmw_zenoh, as the booth; the island's topics are those of its contract.

  SI  -> ...  what the island sends:
              its state (/system/fail_safe/mrm_state), the takeover request,
              its two MRM operators, the velocity limit of the comfortable stop,
              its emergency control commands and hazard lights
  HPC -> SI   what the island watches: the availability heartbeat (100 Hz) and
              the trajectory tick

Repeated messages are folded. A topic that falls silent is reported after 1 s,
and when it resumes, with its rate.
"""
import datetime
import time

import rclpy
from rclpy.node import Node
from rclpy.qos import QoSProfile, ReliabilityPolicy, HistoryPolicy

from autoware_adapi_v1_msgs.msg import MrmState
from autoware_control_msgs.msg import Control
from autoware_vehicle_msgs.msg import HazardLightsCommand
from tier4_system_msgs.msg import MrmBehaviorStatus, OperationModeAvailability

try:
    from autoware_internal_planning_msgs.msg import VelocityLimit
except ImportError:                       # Autoware 1.5.0
    from tier4_planning_msgs.msg import VelocityLimit

C = {'g': '\033[1;32m', 'a': '\033[1;33m', 'r': '\033[1;31m', 'm': '\033[1;35m',
     'c': '\033[1;36m', 'd': '\033[2m', '0': '\033[0m'}
STATE = {0: 'UNKNOWN', 1: 'NORMAL', 2: 'MRM_OPERATING', 3: 'MRM_SUCCEEDED', 4: 'MRM_FAILED'}
BEHAVIOR = {1: 'NONE', 2: 'EMERGENCY_STOP', 3: 'COMFORTABLE_STOP', 4: 'PULL_OVER'}
OPERATOR = {0: 'NOT_AVAILABLE', 1: 'AVAILABLE', 2: 'OPERATING'}
HAZARD = {1: 'DISABLE', 2: 'ENABLE'}


def now():
    return datetime.datetime.now().strftime('%H:%M:%S.%f')[:-3]


def say(direction, topic, text, colour=''):
    d = f"{C['c']}SI  -> {C['0']}" if direction == 'out' else f"{C['d']}HPC -> SI{C['0']}"
    print(f"{now()}  {d}  {topic:<34} {colour}{text}{C['0']}", flush=True)


class Watch(Node):
    def __init__(self):
        super().__init__('island_watch')
        q = QoSProfile(depth=10, reliability=ReliabilityPolicy.BEST_EFFORT, history=HistoryPolicy.KEEP_LAST)
        self.last = {}        # topic -> last text (to fold repeats)
        self.seen = {}        # topic -> (last arrival, count since the last report)
        self.silent = set()
        subs = [
            (MrmState, '/system/fail_safe/mrm_state', 'out', self.mrm),
            (MrmBehaviorStatus, '/system/takeover_request/state', 'out', self.op('takeover request')),
            (MrmBehaviorStatus, '/system/mrm/comfortable_stop/status', 'out', self.op('comfortable stop')),
            (MrmBehaviorStatus, '/system/mrm/emergency_stop/status', 'out', self.op('emergency stop')),
            (VelocityLimit, '/planning/scenario_planning/max_velocity_candidates', 'out', self.vlimit),
            (Control, '/system/emergency/control_cmd', 'out', self.ctrl),
            (HazardLightsCommand, '/system/emergency/hazard_lights_cmd', 'out', self.hazard),
            (OperationModeAvailability, '/system/operation_mode/availability', 'in', self.avail),
        ]
        for typ, topic, d, fn in subs:
            self.create_subscription(typ, topic, (lambda m, t=topic, d=d, f=fn: self.on(t, d, f, m)), q)
        self.dirs = {t: d for _, t, d, _ in subs}
        self.create_timer(0.5, self.check_silence)
        print(f"{now()}  watching the island (domain 10); Ctrl-C to stop", flush=True)

    def on(self, topic, d, fn, m):
        t = time.monotonic()
        last, n = self.seen.get(topic, (t, 0))
        self.seen[topic] = (t, n + 1)
        if topic in self.silent:
            self.silent.discard(topic)
            say(d, topic, f'resumed after {t - last:.1f} s', C['g'])
        text, colour = fn(m)
        if text is not None and self.last.get(topic) != text:
            self.last[topic] = text
            say(d, topic, text, colour)

    def check_silence(self):
        t = time.monotonic()
        for topic, (last, _) in self.seen.items():
            if topic not in self.silent and t - last > 1.0:
                self.silent.add(topic)
                say(self.dirs[topic], topic, 'SILENT for 1 s', C['r'])

    def mrm(self, m):
        s, b = STATE.get(m.state, m.state), BEHAVIOR.get(m.behavior, m.behavior)
        col = C['g'] if s == 'NORMAL' else C['a'] if b == 'COMFORTABLE_STOP' else C['m'] if s == 'MRM_FAILED' else C['r']
        return f'{s} / {b}', col

    def op(self, name):
        def fn(m):
            s = OPERATOR.get(m.state, m.state)
            return f'{name}: {s}', C['a'] if s == 'OPERATING' else ''
        return fn

    def vlimit(self, m):
        return f'velocity limit {m.max_velocity:.2f} m/s (from {m.sender})', C['a']

    def ctrl(self, m):
        lo = m.longitudinal
        return f'emergency command: v {lo.velocity:.2f} m/s, a {lo.acceleration:+.2f} m/s2', ''

    def hazard(self, m):
        return f'hazard lights {HAZARD.get(m.command, m.command)}', ''

    def avail(self, m):
        return (f'heartbeat: autonomous {"yes" if m.autonomous else "NO"}',
                C['g'] if m.autonomous else C['r'])


def main():
    rclpy.init()
    n = Watch()
    try:
        rclpy.spin(n)
    except KeyboardInterrupt:
        pass
    finally:
        n.destroy_node()
        rclpy.try_shutdown()


if __name__ == '__main__':
    main()
