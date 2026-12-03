#!/usr/bin/env python3
"""A lighter top lidar for acb_bridge: the car's generated carla_sensors.yaml with the lidar's
channel count changed (`just carla::acb` with LIDAR_CHANNELS; booth default 128, the spec's).

The vehicle spec (sim_vehicle_spec vehicles/<model>.yaml) stays the source of truth and is
not edited: this writes a derived copy that keeps its spec_hash, so acb_bridge's check against
Autoware's spec_hash.yaml still passes (the sensor's mount, frame, topic and intensity table
are unchanged; only the CARLA blueprint's beam count and points per second change).

points_per_second scales with the channels, so each channel keeps its points per revolution
(the spec's 2621440 / 128 = 20480 per channel per second, 1024 per turn at 20 Hz); the
vertical field of view is kept, so the rings are spread further apart.

Usage: lidar_variant.py <base carla_sensors.yaml> <channels> <out.yaml> [--sensor top]
Prints the resulting channels and points_per_second.
"""
import argparse
import sys

import yaml


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("base")
    ap.add_argument("channels", type=int)
    ap.add_argument("out")
    ap.add_argument("--sensor", default="top")
    a = ap.parse_args()
    if not 1 <= a.channels <= 128:
        sys.exit(f"lidar_variant: channels {a.channels}: give 1 to 128")
    with open(a.base) as f:
        doc = yaml.safe_load(f)
    s = (doc.get("sensors") or {}).get(a.sensor)
    if not s or not str(s.get("blueprint", "")).startswith("sensor.lidar."):
        sys.exit(f"lidar_variant: {a.base} has no lidar named {a.sensor!r}")
    p = s["parameters"]
    base_ch, base_pps = int(p["channels"]), float(p["points_per_second"])
    pps = round(base_pps / base_ch * a.channels)
    p["channels"], p["points_per_second"] = str(a.channels), str(pps)
    with open(a.out, "w") as f:
        f.write(f"# Derived from {a.base} by demo/carla/lidar_variant.py: lidar {a.sensor!r} at "
                f"{a.channels} channels ({pps} points/s; the spec's {base_ch}, {int(base_pps)}). "
                "Do not edit; set LIDAR_CHANNELS.\n")
        yaml.safe_dump(doc, f, sort_keys=False, width=100)
    print(f"lidar {a.sensor}: {a.channels} channels, {pps} points/s (spec {base_ch}, {int(base_pps)})")


if __name__ == "__main__":
    main()
