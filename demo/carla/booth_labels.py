"""Labels, colours and the board's LED mapping, shared by the cast dashboard
(cast_dashboard.py) and the booth's chase view (chase_view.py), so the two screens
and the board agree.

The LED mapping is docs/design section 3.2 (the MR-CANHUBK344's RGB LED, driven by
the island): green NORMAL, amber blinking takeover requested, amber steady
comfortable stop, red blinking emergency stop, red steady MRM succeeded, magenta
blinking MRM failed; blue blinking before the island has said anything.
"""

MRM_STATE = {0: "UNKNOWN", 1: "NORMAL", 2: "MRM_OPERATING", 3: "MRM_SUCCEEDED", 4: "MRM_FAILED"}
MRM_BEHAVIOR = {0: "UNKNOWN", 1: "NONE", 2: "EMERGENCY_STOP", 3: "COMFORTABLE_STOP", 4: "PULL_OVER"}
TOR_STATE = {0: "NOT_AVAILABLE", 1: "AVAILABLE", 2: "OPERATING"}
OP_MODE = {0: "UNKNOWN", 1: "STOP", 2: "AUTONOMOUS", 3: "LOCAL", 4: "REMOTE"}
CTRL_MODE = {0: "NO_COMMAND", 1: "AUTONOMOUS", 2: "AUTONOMOUS_STEER_ONLY", 3: "AUTONOMOUS_VELOCITY_ONLY",
             4: "MANUAL", 5: "DISENGAGED", 6: "NOT_READY"}
WINDOW_S = 10.0  # takeover_request_timeout (mrm_handler.param.yaml)

C = dict(bg="#101418", panel="#1b2128", ink="#f2f4f6", dim="#9aa5b1", green="#2fbf60", amber="#f2a900",
         red="#e5322d", blue="#3d8bfd", magenta="#d63fd0", grey="#5b6670", road="#3a434d", lane="#6b7682",
         odd="#2fbf60")


def led(mrm, takeover_requested):
    """The board's LED for the island's (state, behavior) or None, and whether a takeover
    is requested: (colour, blink Hz or 0, words)."""
    if mrm is None:
        return C["blue"], 1.0, "blue blinking: waiting"
    state, beh = mrm
    if state == 1:
        return (C["amber"], 2.5, "amber blinking: take over") if takeover_requested else \
            (C["green"], 0, "green: the island watches")
    if state == 2:
        return (C["red"], 2.5, "red blinking: emergency stop") if beh == 2 else \
            (C["amber"], 0, "amber: stopping gently")
    if state == 3:
        return C["red"], 0, "red: stopped, safe"
    if state == 4:
        return C["magenta"], 2.5, "magenta blinking: stop failed"
    return C["grey"], 0, "-"
