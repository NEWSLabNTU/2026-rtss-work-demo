#!/usr/bin/env python3
"""Publish placeholder CameraInfo messages and static base_link -> camera transforms.

Some Autoware nodes (tensorrt_bevdet, tensorrt_vad) have no build_only switch and only
build their TensorRT engines after every camera's CameraInfo and TF have arrived.
build-engines.sh runs this beside such a node so that it builds its engines with no sensor
data. The values are a plausible pinhole camera; an engine depends only on the onnx, not on
them.

  fake-cameras.py <camera_info topic> [...]

The frame of each camera is the topic's path element before "camera_info"
(/sensing/camera/CAM_FRONT/camera_info -> CAM_FRONT).
"""
import sys

import rclpy
from geometry_msgs.msg import TransformStamped
from rclpy.node import Node
from rclpy.qos import DurabilityPolicy, QoSProfile, ReliabilityPolicy
from sensor_msgs.msg import CameraInfo
from tf2_ros import StaticTransformBroadcaster


def main():
    topics = [t for t in sys.argv[1:] if not t.startswith("--")]
    if not topics:
        sys.exit("usage: fake-cameras.py <camera_info topic> [...]")
    rclpy.init()
    node = Node("fake_cameras")
    # reliable + transient_local matches subscribers of any reliability and durability
    qos = QoSProfile(depth=1, reliability=ReliabilityPolicy.RELIABLE,
                     durability=DurabilityPolicy.TRANSIENT_LOCAL)
    w, h, f = 1600, 900, 1266.0
    pubs, transforms = [], []
    for t in topics:
        parts = [p for p in t.split("/") if p]
        frame = parts[-2] if len(parts) >= 2 else "camera"
        m = CameraInfo()
        m.header.frame_id = frame
        m.width, m.height = w, h
        m.distortion_model = "plumb_bob"
        m.d = [0.0] * 5
        m.k = [f, 0.0, w / 2, 0.0, f, h / 2, 0.0, 0.0, 1.0]
        m.r = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
        m.p = [f, 0.0, w / 2, 0.0, 0.0, f, h / 2, 0.0, 0.0, 0.0, 1.0, 0.0]
        pubs.append((node.create_publisher(CameraInfo, t, qos), m))
        tf = TransformStamped()
        tf.header.frame_id = "base_link"
        tf.child_frame_id = frame
        tf.transform.translation.z = 1.5
        tf.transform.rotation.w = 1.0
        transforms.append(tf)
    tfb = StaticTransformBroadcaster(node)
    for tf in transforms:
        tf.header.stamp = node.get_clock().now().to_msg()
    tfb.sendTransform(transforms)

    def tick():
        now = node.get_clock().now().to_msg()
        for pub, m in pubs:
            m.header.stamp = now
            pub.publish(m)

    node.create_timer(0.5, tick)
    try:
        rclpy.spin(node)
    except (KeyboardInterrupt, rclpy.executors.ExternalShutdownException):
        pass


if __name__ == "__main__":
    main()
