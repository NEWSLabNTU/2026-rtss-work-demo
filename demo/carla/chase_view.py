#!/usr/bin/env python3
"""View-only chase camera for the CARLA ego (`just carla::view`).

CARLA runs offscreen (`just carla::server`), so nothing shows its world. This client
spawns one RGB camera, NOT attached to the hero, and moves it behind the hero
(role_name=hero) every world tick, drawing its frames in a pygame window on
$DISPLAY. It never spawns a vehicle and never applies control. Because the
camera is not the hero's child, it does not change the hero's lifecycle:
scensim spawns and despawns the hero per scenario, and the camera waits for
the next one. If the camera itself is destroyed (an episode change or a world
reload), it is spawned again on the new world.

The cost is one extra camera render on the CARLA GPU (default 960x540 at
20 Hz). Esc, q or closing the window ends it; the camera is destroyed on exit.
"""
import argparse
import math
import queue
import sys
import time

import carla
import numpy as np
import pygame

ROLE = "rtss_chase_view"


def find_hero(world, role):
    for a in world.get_actors().filter("vehicle.*"):
        if a.attributes.get("role_name") == role:
            return a
    return None


def chase_transform(hero, back, up, pitch):
    t = hero.get_transform()
    yaw = math.radians(t.rotation.yaw)
    loc = carla.Location(
        x=t.location.x - back * math.cos(yaw),
        y=t.location.y - back * math.sin(yaw),
        z=t.location.z + up,
    )
    return carla.Transform(loc, carla.Rotation(pitch=pitch, yaw=t.rotation.yaw))


def spawn_camera(world, args, frames):
    bp = world.get_blueprint_library().find("sensor.camera.rgb")
    bp.set_attribute("image_size_x", str(args.width))
    bp.set_attribute("image_size_y", str(args.height))
    bp.set_attribute("fov", str(args.fov))
    bp.set_attribute("sensor_tick", str(1.0 / args.rate))
    bp.set_attribute("role_name", ROLE)
    cam = world.spawn_actor(bp, carla.Transform(carla.Location(z=200.0)))

    def on_image(img):
        a = np.frombuffer(img.raw_data, dtype=np.uint8).reshape((img.height, img.width, 4))
        try:
            frames.put_nowait(a[:, :, 2::-1].swapaxes(0, 1).copy())  # BGRA -> RGB, (w, h, 3)
        except queue.Full:
            pass

    cam.listen(on_image)
    return cam


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--host", default="localhost")
    p.add_argument("--port", type=int, default=2000)
    p.add_argument("--role", default="hero", help="role_name of the vehicle to follow")
    p.add_argument("--width", type=int, default=960)
    p.add_argument("--height", type=int, default=540)
    p.add_argument("--fov", type=float, default=90.0)
    p.add_argument("--rate", type=float, default=20.0, help="camera frames per second (sim time)")
    p.add_argument("--back", type=float, default=7.0, help="metres behind the hero")
    p.add_argument("--up", type=float, default=3.0, help="metres above the hero")
    p.add_argument("--pitch", type=float, default=-12.0)
    p.add_argument("--fullscreen", action="store_true")
    args = p.parse_args()

    client = carla.Client(args.host, args.port)
    client.set_timeout(20.0)

    pygame.init()
    flags = pygame.FULLSCREEN if args.fullscreen else 0
    screen = pygame.display.set_mode((args.width, args.height), flags)
    pygame.display.set_caption(f"CARLA chase view ({args.role})")
    font = pygame.font.SysFont("monospace", 20)
    frames = queue.Queue(maxsize=2)

    world = cam = None
    episode = None
    try:
        while True:
            for ev in pygame.event.get():
                if ev.type == pygame.QUIT or (ev.type == pygame.KEYDOWN and ev.key in (pygame.K_ESCAPE, pygame.K_q)):
                    return 0
            try:
                world = client.get_world()
                if world.id != episode:  # a new episode: the old camera is gone with it
                    episode, cam = world.id, None
                world.wait_for_tick(5.0)
                if cam is None or not cam.is_alive:
                    cam = spawn_camera(world, args, frames)
                hero = find_hero(world, args.role)
                status = None
                if hero is None:
                    status = f"waiting for '{args.role}' (spawned by the scenario)"
                else:
                    cam.set_transform(chase_transform(hero, args.back, args.up, args.pitch))
                    v = hero.get_velocity()
                    status = f"{args.role}  {math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z):5.2f} m/s"
            except RuntimeError as e:  # CARLA restarting or busy: keep the window, retry
                status, cam = f"CARLA: {e}", None
                time.sleep(1.0)

            try:
                screen.blit(pygame.surfarray.make_surface(frames.get_nowait()), (0, 0))
            except queue.Empty:
                pass
            if status:
                screen.blit(font.render(status, True, (255, 255, 0), (0, 0, 0)), (10, 10))
            pygame.display.flip()
    except KeyboardInterrupt:
        return 0
    finally:
        if cam is not None:
            try:
                cam.stop()
                cam.destroy()
            except RuntimeError:
                pass
        pygame.quit()


if __name__ == "__main__":
    sys.exit(main())
