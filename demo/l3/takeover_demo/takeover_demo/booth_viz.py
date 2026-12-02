"""RViz markers for the booth: what the demo is doing, readable from 2 m.

Publishes /demo/viz/markers (visualization_msgs/MarkerArray) at 5 Hz:

  odd      the scenario's ODD polygon (IslandOddPolygon, Autoware map frame),
           an outline and a translucent fill: green inside, red after the exit
  label    below the screen centre (Autoware's `viewer` frame, which RViz centres
           on and which follows the ego, and outlives it between acts): the state a
           visitor should read (AUTONOMOUS / TAKEOVER REQUESTED 7 s / DRIVER IN
           CONTROL / ISLAND: EMERGENCY STOP ...), and the ODD under it
  led      a dot beside the label, coloured and blinking as the board's RGB LED
           (docs/design/carla-island-demo.md section 3.2), so the screen and the
           board tell the same story

Read-only: it subscribes to what takeover_hmi, odd_monitor and the island
already publish and changes nothing. A topic silent for more than `stale_s`
greys its part out ("no data") instead of showing an old value.
"""
import math
import time

import rclpy
from rclpy.node import Node
from std_msgs.msg import Bool, ColorRGBA, Float32, String
from geometry_msgs.msg import Point
from visualization_msgs.msg import Marker, MarkerArray
from autoware_adapi_v1_msgs.msg import MrmState

from takeover_demo import common as c
from takeover_demo.odd_scenario import parse_polygon, read_scenario_odd

TOPIC = '/demo/viz/markers'

GREEN = (0.18, 0.75, 0.38)
AMBER = (0.95, 0.66, 0.0)
RED = (0.90, 0.20, 0.18)
BLUE = (0.24, 0.55, 0.99)
MAGENTA = (0.84, 0.25, 0.82)
GREY = (0.55, 0.60, 0.65)
WHITE = (0.95, 0.96, 0.97)

# MrmState.state / .behavior (autoware_adapi_v1_msgs)
NORMAL, MRM_OPERATING, MRM_SUCCEEDED, MRM_FAILED = 1, 2, 3, 4
EMERGENCY_STOP, COMFORTABLE_STOP = 2, 3


def rgba(rgb, a=1.0):
    return ColorRGBA(r=rgb[0], g=rgb[1], b=rgb[2], a=a)


def led(mrm, tor_active):
    """The board's LED for this state: (rgb, blink Hz or 0). Design section 3.2."""
    if mrm is None:
        return BLUE, 1.0                       # INIT: waiting
    state, behavior = mrm
    if state == MRM_FAILED:
        return MAGENTA, 2.5
    if state == MRM_SUCCEEDED:
        return RED, 0.0
    if state == MRM_OPERATING:
        return (RED, 2.5) if behavior == EMERGENCY_STOP else (AMBER, 0.0)
    if tor_active:
        return AMBER, 2.5
    return GREEN, 0.0


class BoothViz(Node):
    def __init__(self):
        super().__init__('booth_viz')
        self.stale_s = self.declare_parameter('stale_s', 1.5).value
        # The booth's RViz is top-down (TopDownOrtho, 7 px/m) on Autoware's `viewer`
        # frame, which sits ~18 m behind the ego: the label block goes `label_offset` m
        # from the screen centre (below it, on the dark map, clear of the ego and its
        # trajectory), `label_size` m tall (~35 px).
        self.frame = self.declare_parameter('label_frame', 'viewer').value
        self.offset = self.declare_parameter('label_offset', -24.0).value
        self.size = self.declare_parameter('label_size', 5.0).value
        scenario = self.declare_parameter('scenario_file', '').value
        self.poly = None
        self.speed = None
        if scenario:
            text, self.speed = read_scenario_odd(scenario)
            self.poly = parse_polygon(text) if text else None
        self.seen = {}
        self.state = 'NOT_ENGAGED'
        self.left = None
        self.odd_exit = False
        self.odd_reason = ''
        self.mrm = None
        q = c.qos_volatile()
        self.create_subscription(String, c.TAKEOVER_STATE, self.on_state, q)
        self.create_subscription(Float32, c.TAKEOVER_REMAINING, self.on_left, q)
        self.create_subscription(Bool, c.ODD_EXIT, self.on_exit, q)
        self.create_subscription(String, c.ODD_REASON, self.on_reason, q)
        self.create_subscription(MrmState, c.MRM_STATE, self.on_mrm, q)
        self.pub = self.create_publisher(MarkerArray, TOPIC, q)
        self.create_timer(0.2, self.tick)
        self.get_logger().info(
            f'{TOPIC}: ODD polygon {len(self.poly) if self.poly else 0} points'
            f'{" from " + scenario if scenario else " (none: speed-only ODD)"}')

    def fresh(self, key):
        t = self.seen.get(key)
        return t is not None and time.monotonic() - t <= self.stale_s

    def mark(self, key):
        self.seen[key] = time.monotonic()

    def on_state(self, m):
        self.state = m.data
        self.mark('state')

    def on_left(self, m):
        self.left = m.data
        self.mark('left')

    def on_exit(self, m):
        self.odd_exit = m.data
        self.mark('odd')

    def on_reason(self, m):
        self.odd_reason = m.data

    def on_mrm(self, m):
        self.mrm = (m.state, m.behavior)
        self.mark('mrm')

    def headline(self):
        """The one line a visitor reads, and its colour."""
        mrm = self.mrm if self.fresh('mrm') else None
        if mrm and mrm[0] != NORMAL:
            state, behavior = mrm
            if state == MRM_FAILED:
                return 'ISLAND: SAFE STOP FAILED', MAGENTA
            if state == MRM_SUCCEEDED:
                return 'ISLAND: STOPPED SAFELY', RED
            if behavior == EMERGENCY_STOP:
                return 'ISLAND: EMERGENCY STOP', RED
            return 'ISLAND: COMFORTABLE STOP', AMBER
        if not self.fresh('state'):
            return 'no data', GREY
        if self.state == 'TOR_ACTIVE':
            left = f'  {math.ceil(self.left)} s' if self.left is not None and self.fresh('left') else ''
            return f'TAKEOVER REQUESTED{left}', AMBER
        if self.state == 'TOR_EXPIRED':
            return 'NO TAKEOVER: ISLAND STOPS THE CAR', RED
        if self.state == 'DRIVER_TOOK_OVER':
            return 'DRIVER IN CONTROL', BLUE
        if self.state == 'AUTOPILOT':
            return 'AUTONOMOUS (L3)', GREEN
        return 'READY', GREY

    def odd_line(self):
        if not self.fresh('odd'):
            return 'ODD: no data'
        if self.odd_exit:
            return f'OUT OF ODD: {self.odd_reason}' if self.odd_reason else 'OUT OF ODD'
        speed = f' |v| <= {self.speed:g} km/h' if self.speed else ''
        return f'inside the ODD{speed}'

    def base(self, ns, mid, mtype, frame):
        m = Marker()
        m.header.frame_id = frame
        # stamp 0: RViz takes the latest transform. RViz runs on /clock (use_sim_time),
        # this node need not; a wall-clock stamp is far in sim time's future, and a
        # base_link-locked marker at it is dropped for want of a transform.
        m.ns, m.id, m.type, m.action = ns, mid, mtype, Marker.ADD
        m.pose.orientation.w = 1.0
        # No lifetime: RViz counts one on /clock from arrival, and under the paused
        # or stepping simulator a 1 s lifetime expired before the next tick drew it.
        # Staleness is this node's job ("no data"); it clears everything on exit.
        return m

    def tick(self):
        out = MarkerArray()
        exit_now = self.odd_exit and self.fresh('odd')
        if self.poly:
            col = RED if exit_now else GREEN
            ring = [Point(x=x, y=y, z=0.4) for x, y in self.poly] + [Point(x=self.poly[0][0], y=self.poly[0][1], z=0.4)]
            line = self.base('odd', 0, Marker.LINE_STRIP, 'map')
            line.scale.x = 0.6
            line.color = rgba(col)
            line.points = ring
            out.markers.append(line)
            fill = self.base('odd', 1, Marker.TRIANGLE_LIST, 'map')  # a fan: the scenarios' ODDs are convex
            fill.scale.x = fill.scale.y = fill.scale.z = 1.0
            fill.color = rgba(col, 0.18)
            p0 = ring[0]
            for a, b in zip(ring[1:-2], ring[2:-1]):
                fill.points += [Point(x=p0.x, y=p0.y, z=0.3), Point(x=a.x, y=a.y, z=0.3), Point(x=b.x, y=b.y, z=0.3)]
            out.markers.append(fill)
            cx = sum(x for x, _ in self.poly) / len(self.poly)
            cy = max(y for _, y in self.poly) + 4.0
            tag = self.base('odd', 2, Marker.TEXT_VIEW_FACING, 'map')
            tag.pose.position.x, tag.pose.position.y, tag.pose.position.z = cx, cy, 1.0
            tag.scale.z = 4.0
            tag.color = rgba(col)
            tag.text = 'ODD (from the scenario)'
            out.markers.append(tag)

        text, col = self.headline()
        label = self.base('label', 0, Marker.TEXT_VIEW_FACING, self.frame)
        label.frame_locked = True
        label.pose.position.y, label.pose.position.z = self.offset, 5.0
        label.scale.z = self.size
        label.color = rgba(col)
        label.text = text
        out.markers.append(label)
        sub = self.base('label', 1, Marker.TEXT_VIEW_FACING, self.frame)
        sub.frame_locked = True
        sub.pose.position.y, sub.pose.position.z = self.offset - self.size * 0.9, 5.0
        sub.scale.z = self.size * 0.7
        sub.color = rgba(RED if exit_now else WHITE)
        sub.text = self.odd_line()
        out.markers.append(sub)

        rgb, hz = led(self.mrm if self.fresh('mrm') else None,
                      self.state == 'TOR_ACTIVE' and self.fresh('state'))
        on = hz == 0 or int(time.monotonic() * hz * 2) % 2 == 0
        dot = self.base('led', 0, Marker.SPHERE, self.frame)
        dot.frame_locked = True
        dot.pose.position.y, dot.pose.position.z = self.offset + self.size * 1.1, 5.0
        dot.scale.x = dot.scale.y = dot.scale.z = self.size * 0.7
        dot.color = rgba(rgb if on else GREY, 1.0 if on else 0.25)
        out.markers.append(dot)
        cap = self.base('led', 1, Marker.TEXT_VIEW_FACING, self.frame)
        cap.frame_locked = True
        cap.pose.position.y, cap.pose.position.z = self.offset + self.size * 1.75, 5.0
        cap.scale.z = self.size * 0.4
        cap.color = rgba(GREY)
        cap.text = 'safety island LED'
        out.markers.append(cap)
        self.pub.publish(out)


def main():
    rclpy.init()
    node = BoothViz()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
    finally:
        clear = Marker()
        clear.action = Marker.DELETEALL
        node.pub.publish(MarkerArray(markers=[clear]))
        node.destroy_node()
        rclpy.try_shutdown()
