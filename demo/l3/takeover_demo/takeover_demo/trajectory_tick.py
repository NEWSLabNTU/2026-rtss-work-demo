"""trajectory_tick: the planner's liveness, condensed for the island.

The island judges whether the planner is stuck (the L4 planner-stuck
scenario; L4 N2's HPC_COMMAND_INVALID), but Autoware's trajectory (~20 KB at
~10 Hz) does not fit the 921,600-baud serial link. This node subscribes to
the trajectory the controller follows and publishes, on
/si/in/trajectory_tick, one safety_island_msgs/HpcHeartbeat per NEW
trajectory: its sequence advances by one each time the trajectory's header
stamp moves. A stuck planner sends nothing; a planner republishing an old
trajectory (same stamp) advances nothing. The island's mrm_handler times the
gaps between advances on its own clock (trajectory_tick_timeout), so the two
clocks never meet.

hold_on_clock_stall (the CARLA path, as availability_gate's): Autoware plans
on sim-time timers, so a paused simulator (CARLA in synchronous mode between
ticks, a scenario's reset) silences the planner with the whole world frozen.
That is not a stuck planner. While /clock is silent for longer than
clock_stall_s (0.1) this node advances the sequence itself every period_s
(0.05); a running /clock with no new trajectory is the planner's fault and is
not covered. Both are short so that the hold starts well inside the island's
trajectory_tick_timeout (0.3 s): the last trajectory can come up to one
planning period (~0.1-0.15 s) before /clock stops.

This node runs in rtss-takeover beside the heartbeat, so the HPC-loss
scenario (both frozen) silences it too; the island then has the heartbeat's
verdict first.
"""
import time

import rclpy
from autoware_planning_msgs.msg import Trajectory
from rclpy.node import Node
from rclpy.qos import QoSProfile, ReliabilityPolicy, DurabilityPolicy, HistoryPolicy
from rosgraph_msgs.msg import Clock
from safety_island_msgs.msg import HpcHeartbeat

from . import common as c

TRAJECTORY = '/planning/scenario_planning/trajectory'
TICK = '/si/in/trajectory_tick'


class TrajectoryTick(Node):
    def __init__(self):
        super().__init__('trajectory_tick')
        self.hold = self.declare_parameter('hold_on_clock_stall', False).value
        self.clock_stall_s = self.declare_parameter('clock_stall_s', 0.1).value
        period = self.declare_parameter('period_s', 0.05).value
        self.seq = 0
        self.last_stamp = None
        self.last_new_t = None
        self.clock_t = None
        self.holding = False
        self.last_new_wall = None
        self.gap_logged = False
        self.pub = self.create_publisher(HpcHeartbeat, TICK, c.qos_volatile())
        traj_qos = QoSProfile(depth=1, reliability=ReliabilityPolicy.RELIABLE,
                              durability=DurabilityPolicy.VOLATILE, history=HistoryPolicy.KEEP_LAST)
        self.create_subscription(Trajectory, TRAJECTORY, self.on_trajectory, traj_qos)
        if self.hold:
            self.create_subscription(Clock, '/clock', self.on_clock, QoSProfile(depth=1))
        self.create_timer(period, self.on_timer)

    def tick(self):
        self.seq = (self.seq + 1) & 0xFFFFFFFF
        m = HpcHeartbeat()
        m.stamp = self.get_clock().now().to_msg()
        m.sequence = self.seq
        m.self_test = HpcHeartbeat.SELF_TEST_UNKNOWN
        self.pub.publish(m)

    def on_trajectory(self, m):
        st = (m.header.stamp.sec, m.header.stamp.nanosec)
        if st == self.last_stamp:
            return
        self.last_stamp = st
        now = time.monotonic()
        if self.last_new_t is not None and now - self.last_new_t > 0.2:
            # the timeout's evidence: every gap over 200 ms while the planner runs
            self.get_logger().info(f'trajectory gap {1000.0 * (now - self.last_new_t):.0f} ms')
        if self.last_new_t is None:
            self.get_logger().info(f'first trajectory: ticking {c.stamp()}')
        self.last_new_t = now
        self.last_new_wall = time.time()
        if self.gap_logged:
            self.get_logger().info(f'trajectories again {c.stamp()}')
            self.gap_logged = False
        self.tick()

    def on_clock(self, _):
        self.clock_t = time.monotonic()

    def on_timer(self):
        # The timing runs' reference: once per gap of 0.5 s, when the last
        # new trajectory arrived (the planner-stuck scenario's t_last).
        if (self.last_new_t is not None and not self.gap_logged
                and time.monotonic() - self.last_new_t > 0.5):
            self.gap_logged = True
            self.get_logger().info(
                f'no new trajectory for 0.5 s; the last at wall={self.last_new_wall:.6f} '
                f'mono={self.last_new_t:.6f}')
        if not self.hold:
            return
        stalled = self.clock_t is not None and time.monotonic() - self.clock_t > self.clock_stall_s
        if stalled != self.holding:
            self.holding = stalled
            self.get_logger().info(
                f'/clock {"stalled: holding the tick" if stalled else "back: ticks follow the planner"} {c.stamp()}')
        if stalled and self.last_new_t is not None:
            self.tick()


def main():
    rclpy.init()
    node = TrajectoryTick()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
