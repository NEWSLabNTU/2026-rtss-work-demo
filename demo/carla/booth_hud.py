"""The chase view's HUD for a booth visitor (`just carla::view`): what the car and the
island are doing, drawn over the camera with pygame.

  banner   one line, large, across the top: AUTONOMOUS / OUT OF ODD / TAKEOVER REQUESTED
           with the seconds left and a shrinking bar / DRIVER IN CONTROL / NO RESPONSE /
           ISLAND EMERGENCY STOP / ISLAND COMFORTABLE STOP / STOPPED SAFELY
  island   the island's MRM state and behavior, with a dot that mirrors the board's LED
           (booth_labels.led, section 3.2's mapping, the cast dashboard's too)
  car      speed in km/h, the control mode, throttle / brake bars and the steering
           (from CARLA: what the car actually does)

Sources, all on the ego's domain (rmw_zenoh_cpp, 10), as the takeover_demo nodes use them
(demo/l3/takeover_demo/takeover_demo/common.py):
  /demo/takeover/state, /demo/takeover/remaining   takeover_hmi on the Orin, 10 Hz
  /demo/odd/exit                                    odd_monitor on the Orin, 10 Hz
  /system/fail_safe/mrm_state                       the island, through the Orin's gateway
  /vehicle/status/control_mode                      acb_bridge on this host
  /api/operation_mode/state                         Autoware, latched (published on change)

Stale data is shown as stale: a periodic topic silent for more than STALE_S is drawn grey
with "no data", never with its last value. The latched operation mode is exempt (it only
changes on change). Between scenarios CARLA is not ticked, so Autoware's sim-time timers
stop and most of this goes grey: that is the truth, not a fault.
"""
import os
import sys
import threading
import time

import pygame

from booth_labels import C, CTRL_MODE, MRM_BEHAVIOR, MRM_STATE, WINDOW_S, led

STALE_S = 1.0
HERE = os.path.dirname(os.path.abspath(__file__))


def rgb(hex_colour):
    h = hex_colour.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


class HudState:
    """What the HUD draws, written by the ROS thread: value and wall time of arrival."""

    def __init__(self):
        self.lock = threading.Lock()
        self.v = {}  # topic key -> (value, time.monotonic() of arrival)
        self.ros_error = None
        self.rclpy = None  # set once the ROS thread is up, for stop()

    def put(self, key, value):
        with self.lock:
            self.v[key] = (value, time.monotonic())

    def get(self, key, latched=False):
        """The value, or None when never received or stale (latched values do not go stale)."""
        with self.lock:
            item = self.v.get(key)
        if item is None:
            return None
        value, t = item
        if not latched and time.monotonic() - t > STALE_S:
            return None
        return value


def ros_thread(st):
    """Subscribe to the HUD's topics; any failure is shown on screen, not raised."""
    try:
        import rclpy
        from autoware_adapi_v1_msgs.msg import MrmState, OperationModeState
        from autoware_vehicle_msgs.msg import ControlModeReport
        from std_msgs.msg import Bool, Float32, String
        sys.path.insert(0, os.path.join(HERE, "..", "l3", "takeover_demo"))
        from takeover_demo import common as c

        rclpy.init()
        st.rclpy = rclpy
        node = rclpy.create_node("booth_chase_view")
        q, ql = c.qos_volatile(depth=5), c.qos_latched()
        node.create_subscription(String, c.TAKEOVER_STATE, lambda m: st.put("tor_state", m.data), q)
        node.create_subscription(Float32, c.TAKEOVER_REMAINING, lambda m: st.put("tor_left", m.data), q)
        node.create_subscription(Bool, c.ODD_EXIT, lambda m: st.put("odd_exit", m.data), q)
        node.create_subscription(MrmState, c.MRM_STATE, lambda m: st.put("mrm", (m.state, m.behavior)), q)
        node.create_subscription(ControlModeReport, c.CONTROL_MODE, lambda m: st.put("ctrl", m.mode), q)
        node.create_subscription(OperationModeState, c.OPERATION_MODE_STATE, lambda m: st.put("op", m.mode), ql)
        try:
            rclpy.spin(node)
        except Exception:  # noqa: BLE001 -- stop() shut the context down under the spin
            pass
    except Exception as e:  # noqa: BLE001 -- the camera must keep running without ROS
        st.ros_error = f"{type(e).__name__}: {e}"


def start(st):
    th = threading.Thread(target=ros_thread, args=(st,), daemon=True)
    th.start()
    st.thread = th
    return th


def stop(st):
    """Shut rclpy down and let the spin end before the interpreter exits: a daemon thread
    still spinning at exit aborts the process ("terminate called without an active
    exception") and dumps core."""
    rclpy = st.rclpy
    if rclpy is not None:
        try:
            rclpy.shutdown()
        except Exception:  # noqa: BLE001 -- already shut down
            pass
    th = getattr(st, "thread", None)
    if th is not None:
        th.join(timeout=2.0)


def banner(st, now):
    """(colour, words, blink, fraction of the takeover window left or None)."""
    mrm = st.get("mrm")
    tor = st.get("tor_state")
    left = st.get("tor_left")
    ctrl = st.get("ctrl")
    if mrm and mrm[0] == 3:
        return C["red"], "STOPPED SAFELY - THE ISLAND STOPPED THE CAR", False, None
    if mrm and mrm[0] == 4:
        return C["magenta"], "ISLAND STOP FAILED", True, None
    if mrm and mrm[0] == 2:
        if mrm[1] == 2:
            return C["red"], "ISLAND EMERGENCY STOP", True, None
        return C["amber"], "ISLAND COMFORTABLE STOP", False, None
    if tor == "TOR_ACTIVE":
        left = WINDOW_S if left is None else max(0.0, float(left))
        return C["amber"], f"TAKEOVER REQUESTED  {left:4.1f} s", True, left / WINDOW_S
    if tor == "DRIVER_TOOK_OVER" or ctrl == 4:
        return C["blue"], "DRIVER IN CONTROL", False, None
    if tor == "TOR_EXPIRED":
        return C["amber"], "NO RESPONSE - THE ISLAND TAKES OVER", True, None
    if st.get("odd_exit"):
        return C["amber"], "OUT OF ODD", False, None
    if tor == "AUTOPILOT" or (st.get("op", latched=True) == 2 and ctrl == 1):
        return C["green"], "AUTONOMOUS", False, None
    if tor is None and mrm is None and ctrl is None:
        return C["grey"], "WAITING FOR THE NEXT DRIVE", False, None
    return C["grey"], "NOT ENGAGED", False, None


class Hud:
    def __init__(self, screen):
        self.screen = screen
        w, h = screen.get_size()
        self.w, self.h, self.s = w, h, h / 1080.0  # sizes are for 1080 lines
        f = lambda px, bold=True: pygame.font.SysFont("dejavusans", int(px * self.s), bold=bold)  # noqa: E731
        self.f_banner, self.f_big, self.f_mid, self.f_small = f(64), f(96), f(34), f(26, False)

    def px(self, v):
        return int(v * self.s)

    def text(self, words, font, colour, pos, anchor="topleft"):
        surf = font.render(words, True, rgb(colour) if isinstance(colour, str) else colour)
        r = surf.get_rect(**{anchor: pos})
        self.screen.blit(surf, r)
        return r

    def panel(self, rect, alpha=170):
        surf = pygame.Surface((rect[2], rect[3]), pygame.SRCALPHA)
        surf.fill((*rgb(C["panel"]), alpha))
        self.screen.blit(surf, rect[:2])

    def bar(self, rect, frac, colour, label, value_words):
        x, y, w, h = rect
        pygame.draw.rect(self.screen, rgb(C["road"]), rect, border_radius=self.px(6))
        if frac is not None:
            pygame.draw.rect(self.screen, rgb(colour), (x, y, int(w * max(0.0, min(1.0, frac))), h),
                             border_radius=self.px(6))
        self.text(label, self.f_small, C["dim"], (x, y - self.px(4)), "bottomleft")
        self.text(value_words, self.f_small, C["ink"] if frac is not None else C["grey"], (x + w, y - self.px(4)),
                  "bottomright")

    def draw(self, st, car, status_line):
        """car: dict(speed m/s, throttle, brake, steer) from CARLA, or None (no hero)."""
        now = time.monotonic()
        w, h, px = self.w, self.h, self.px
        # banner
        colour, words, blinks, frac = banner(st, now)
        on = not blinks or (now * 2.0) % 1.0 < 0.65
        band = pygame.Surface((w, px(150)), pygame.SRCALPHA)
        band.fill((*rgb(colour), 235 if on else 150))
        self.screen.blit(band, (0, 0))
        ink = (11, 13, 16) if colour not in (C["grey"], C["blue"], C["red"], C["magenta"]) else rgb(C["ink"])
        self.text(words, self.f_banner, ink, (w // 2, px(68)), "center")
        if frac is not None:  # the takeover window, shrinking
            pygame.draw.rect(self.screen, (11, 13, 16), (px(40), px(122), w - px(80), px(16)))
            pygame.draw.rect(self.screen, rgb(C["ink"]), (px(40), px(122), int((w - px(80)) * frac), px(16)))

        # island, bottom left
        pr = (px(30), h - px(220), px(700), px(190))
        self.panel(pr)
        mrm = st.get("mrm")
        tor_req = st.get("tor_state") == "TOR_ACTIVE"
        lcol, hz, lwords = led(mrm, tor_req) if mrm is not None else (C["grey"], 0, "no data")
        lit = hz == 0 or (now * hz) % 1.0 < 0.5
        centre = (pr[0] + px(70), pr[1] + px(95))
        pygame.draw.circle(self.screen, rgb(lcol) if lit else rgb(C["road"]), centre, px(44))
        pygame.draw.circle(self.screen, rgb(C["ink"]), centre, px(44), px(3))
        self.text("SAFETY ISLAND", self.f_small, C["dim"], (pr[0] + px(140), pr[1] + px(22)))
        if mrm is None:
            self.text("no data", self.f_mid, C["grey"], (pr[0] + px(140), pr[1] + px(62)))
        else:
            self.text(MRM_STATE.get(mrm[0], str(mrm[0])), self.f_mid, C["ink"], (pr[0] + px(140), pr[1] + px(58)))
            beh = MRM_BEHAVIOR.get(mrm[1], str(mrm[1]))
            self.text(beh if beh != "NONE" else "watching", self.f_small, C["dim"], (pr[0] + px(140), pr[1] + px(104)))
        self.text(lwords, self.f_small, C["dim"], (pr[0] + px(140), pr[1] + px(142)))

        # car, bottom right
        cr = (w - px(730), h - px(220), px(700), px(190))
        self.panel(cr)
        ctrl = st.get("ctrl")
        mode = CTRL_MODE.get(ctrl, str(ctrl)) if ctrl is not None else "no data"
        self.text(mode, self.f_mid, C["blue"] if ctrl == 4 else C["ink"] if ctrl is not None else C["grey"],
                  (cr[0] + px(24), cr[1] + px(18)))
        if car is None:
            self.text("--", self.f_big, C["grey"], (cr[0] + px(24), cr[1] + px(56)))
            self.text("km/h", self.f_small, C["dim"], (cr[0] + px(240), cr[1] + px(118)))
            thr = brk = steer = None
        else:
            self.text(f"{car['speed'] * 3.6:4.1f}", self.f_big, C["ink"], (cr[0] + px(24), cr[1] + px(56)))
            self.text("km/h", self.f_small, C["dim"], (cr[0] + px(240), cr[1] + px(118)))
            thr, brk, steer = car["throttle"], car["brake"], car["steer"]
        bx, bw = cr[0] + px(360), px(310)
        self.bar((bx, cr[1] + px(52), bw, px(22)), thr, C["green"], "throttle", "--" if thr is None else f"{thr:.2f}")
        self.bar((bx, cr[1] + px(106), bw, px(22)), brk, C["red"], "brake", "--" if brk is None else f"{brk:.2f}")
        # steering: a centred bar
        sy = cr[1] + px(160)
        pygame.draw.rect(self.screen, rgb(C["road"]), (bx, sy, bw, px(22)), border_radius=px(6))
        mid = bx + bw // 2
        if steer is not None:
            end = mid + int(bw / 2 * max(-1.0, min(1.0, steer)))
            pygame.draw.rect(self.screen, rgb(C["amber"]), (min(mid, end), sy, max(px(3), abs(end - mid)), px(22)))
        pygame.draw.line(self.screen, rgb(C["ink"]), (mid, sy - px(3)), (mid, sy + px(25)), px(2))
        self.text("steer", self.f_small, C["dim"], (bx, sy - px(4)), "bottomleft")
        self.text("--" if steer is None else f"{steer:+.2f}", self.f_small, C["ink"] if steer is not None else C["grey"],
                  (bx + bw, sy - px(4)), "bottomright")

        # one quiet line: the camera's status, or why the HUD has no ROS
        line = st.ros_error and f"HUD without ROS: {st.ros_error}" or status_line
        if line:
            self.text(line, self.f_small, C["dim"], (w // 2, h - px(14)), "midbottom")
