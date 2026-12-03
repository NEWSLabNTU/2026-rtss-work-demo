#!/usr/bin/env python3
"""cmd_arbiter: the vehicle-side command gate, between Autoware and acb_bridge.

The island's emergency stop reaches CARLA through Autoware's vehicle_cmd_gate
on the Orin. When the Orin itself is lost (the L4 HPC-loss scenario), that
path is gone with it. This node stands in for the vehicle's own gate (L4:
I1 control_command_gate + I16, RFC section 8.3) on the laptop, in front of
acb_bridge, which reads its outputs instead of Autoware's (acb-laptop.launch.xml
remaps acb's command inputs to /vehicle/arbiter/*):

  Autoware   /control/command/{control,gear,hazard_lights}_cmd  --+
                                                                   +--> /vehicle/arbiter/* --> acb
  island     /system/emergency/{control,hazard_lights}_cmd,     --+
             /system/fail_safe/mrm_state

Rule (as vehicle_cmd_gate's, and L4 5.3): Autoware's commands pass, untouched,
until, with the gate ARMED, the island's mrm_state says MRM_OPERATING/SUCCEEDED/FAILED with behavior
EMERGENCY_STOP. From then on, for the rest of the run (latched: every rung
below B2 is terminal for the drive cycle), only the island's commands pass,
restamped with this node's clock (the island stamps from its own boot):
control_cmd and the hazard lights as the island sends them, and the gear held
at DRIVE until the island reports MRM_SUCCEEDED, then PARK. A comfortable stop
is Autoware's planner braking, so it does not switch the source. ARMED: the
vehicle reports AUTONOMOUS control (/vehicle/status/control_mode, acb's own)
while the island says NORMAL. Before that the island's state is no verdict on
a drive: it boots in EMERGENCY_STOP until its inputs are established, which
is minutes before Autoware is up.

The last resort (RFC 5.3 step 3c) is acb_bridge's own: no control_cmd for
control_cmd_timeout_s (1.0 s, sim time) and it brakes at 2.5 m/s^2 with the
hazard lights on. That is the island's HPC-loss timeout (0.5 s) plus 0.5 s,
so the island wins the race. This node forwards nothing it does not receive,
so a silent island still ends in that stop.

Each switch and the first island command forwarded are logged with UTC wall
and CLOCK_MONOTONIC stamps (the timing runs' first brake at the gate).
"""
import datetime
import time

import rclpy
from autoware_adapi_v1_msgs.msg import MrmState
from autoware_control_msgs.msg import Control
from autoware_vehicle_msgs.msg import ControlModeReport, GearCommand, HazardLightsCommand
from rclpy.node import Node
from rclpy.qos import QoSProfile, DurabilityPolicy, ReliabilityPolicy

AW = '/control/command/'
OUT = '/vehicle/arbiter/'
ISLAND_CTRL = '/system/emergency/control_cmd'
ISLAND_HAZARD = '/system/emergency/hazard_lights_cmd'
MRM_STATE = '/system/fail_safe/mrm_state'
ACTIVE = (MrmState.MRM_OPERATING, MrmState.MRM_SUCCEEDED, MrmState.MRM_FAILED)


def wall():
    return datetime.datetime.now(datetime.timezone.utc).strftime('%H:%M:%S.%f')[:-3]


class CmdArbiter(Node):
    def __init__(self):
        super().__init__('cmd_arbiter')
        q = QoSProfile(depth=1, reliability=ReliabilityPolicy.RELIABLE, durability=DurabilityPolicy.VOLATILE)
        self.island = False
        self.armed = False
        self.autonomous = False
        self.first_island_cmd = False
        self.succeeded = False
        self.island_hazard = HazardLightsCommand.ENABLE
        self.pub_ctrl = self.create_publisher(Control, OUT + 'control_cmd', q)
        self.pub_gear = self.create_publisher(GearCommand, OUT + 'gear_cmd', q)
        self.pub_hazard = self.create_publisher(HazardLightsCommand, OUT + 'hazard_lights_cmd', q)
        self.create_subscription(Control, AW + 'control_cmd', self.on_aw_ctrl, q)
        self.create_subscription(GearCommand, AW + 'gear_cmd', self.on_aw_gear, q)
        self.create_subscription(HazardLightsCommand, AW + 'hazard_lights_cmd', self.on_aw_hazard, q)
        self.create_subscription(Control, ISLAND_CTRL, self.on_island_ctrl, q)
        self.create_subscription(HazardLightsCommand, ISLAND_HAZARD, self.on_island_hazard, q)
        self.create_subscription(MrmState, MRM_STATE, self.on_mrm, q)
        self.create_subscription(ControlModeReport, '/vehicle/status/control_mode', self.on_control_mode, q)
        self.create_timer(0.1, self.on_timer)  # the island's gear and hazards, 10 Hz
        self.say('passing Autoware\'s commands')

    def say(self, msg):
        self.get_logger().info(f'{msg} wall={wall()} mono={time.monotonic():.6f}')

    # --- Autoware: passed untouched until the island takes over
    def on_aw_ctrl(self, m):
        if not self.island:
            self.pub_ctrl.publish(m)

    def on_aw_gear(self, m):
        if not self.island:
            self.pub_gear.publish(m)

    def on_aw_hazard(self, m):
        if not self.island:
            self.pub_hazard.publish(m)

    # --- the island
    def on_control_mode(self, m):
        self.autonomous = m.mode == ControlModeReport.AUTONOMOUS

    def on_mrm(self, m):
        if not self.armed and self.autonomous and m.state == MrmState.NORMAL:
            self.armed = True
            self.say('armed: AUTONOMOUS with the island NORMAL')
        if self.armed and not self.island and m.state in ACTIVE and m.behavior == MrmState.EMERGENCY_STOP:
            self.island = True
            self.say('island EMERGENCY_STOP: passing the island\'s commands only (latched)')
        if self.island and m.state == MrmState.MRM_SUCCEEDED and not self.succeeded:
            self.succeeded = True
            self.say('island MRM_SUCCEEDED: gear PARK')

    def on_island_ctrl(self, m):
        if not self.island:
            return
        m.stamp = self.get_clock().now().to_msg()
        m.lateral.stamp = m.stamp
        m.longitudinal.stamp = m.stamp
        self.pub_ctrl.publish(m)
        if not self.first_island_cmd:
            self.first_island_cmd = True
            self.say(f'first island control_cmd forwarded: accel {m.longitudinal.acceleration:.2f} '
                     f'steer {m.lateral.steering_tire_angle:.3f}')

    def on_island_hazard(self, m):
        self.island_hazard = m.command

    def on_timer(self):
        if not self.island:
            return
        now = self.get_clock().now().to_msg()
        h = HazardLightsCommand()
        h.stamp = now
        # NO_COMMAND from the island means "no change": keep them on in its stop.
        h.command = self.island_hazard if self.island_hazard != HazardLightsCommand.NO_COMMAND \
            else HazardLightsCommand.ENABLE
        self.pub_hazard.publish(h)
        g = GearCommand()
        g.stamp = now
        g.command = GearCommand.PARK if self.succeeded else GearCommand.DRIVE
        self.pub_gear.publish(g)


def main():
    rclpy.init()
    node = CmdArbiter()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
