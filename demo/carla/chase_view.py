#!/usr/bin/env python3
"""View-only chase camera for the CARLA ego (`just carla::view`).

CARLA runs offscreen (`just carla::server`), so nothing shows its world. This client
attaches one RGB camera to the hero (role_name=hero) behind and above it (a spring
arm that does not collide), and draws its frames in a pygame window on $DISPLAY.
It never spawns a vehicle, never applies control and never changes world settings.

The camera exists only while a hero does, as scensim expects of sensors: scensim's
world server destroys any sensor whose vehicle is gone at its next Initialize
("Found N sensor(s) whose vehicle is gone"), and an unattached camera counts as one.
So when the hero disappears (the scenario despawned it), this client stops and
destroys its camera itself, and when a new hero appears (the next scenario), it
attaches a new one. While CARLA is not ticked (scensim runs it synchronous and
ticks it only during a scenario), the window stays up and says so.

The cost is one extra camera render on the CARLA GPU (default 960x540 at 20 Hz).
Esc, q, closing the window, Ctrl-C or SIGTERM ends it; the camera is destroyed on exit.
"""
import argparse
import math
import queue
import signal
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


def spawn_camera(world, hero, args, frames):
    bp = world.get_blueprint_library().find("sensor.camera.rgb")
    bp.set_attribute("image_size_x", str(args.width))
    bp.set_attribute("image_size_y", str(args.height))
    bp.set_attribute("fov", str(args.fov))
    bp.set_attribute("sensor_tick", str(1.0 / args.rate))
    bp.set_attribute("role_name", ROLE)
    mount = carla.Transform(carla.Location(x=-args.back, z=args.up), carla.Rotation(pitch=args.pitch))
    cam = world.spawn_actor(bp, mount, attach_to=hero, attachment_type=carla.AttachmentType.SpringArmGhost)

    def on_image(img):
        a = np.frombuffer(img.raw_data, dtype=np.uint8).reshape((img.height, img.width, 4))
        try:
            frames.put_nowait(a[:, :, 2::-1].swapaxes(0, 1).copy())  # BGRA -> RGB, (w, h, 3)
        except queue.Full:
            pass

    cam.listen(on_image)
    return cam


def drop_camera(cam):
    """Stop the stream first, then destroy: a destroyed sensor with a live stream makes
    the server log "Invalid session: no stream available" for every frame."""
    if cam is None:
        return
    try:
        cam.stop()
    except RuntimeError:
        pass
    try:
        if cam.is_alive:
            cam.destroy()
    except RuntimeError:
        pass


def on_sigterm(signum, frame):
    raise KeyboardInterrupt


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
    signal.signal(signal.SIGTERM, on_sigterm)

    client = carla.Client(args.host, args.port)
    client.set_timeout(20.0)

    pygame.init()
    flags = pygame.FULLSCREEN if args.fullscreen else 0
    screen = pygame.display.set_mode((args.width, args.height), flags)
    pygame.display.set_caption(f"CARLA chase view ({args.role})")
    font = pygame.font.SysFont("monospace", 20)
    frames = queue.Queue(maxsize=2)

    cam = None
    cam_parent = None  # the hero actor id the camera is attached to
    episode = None
    try:
        while True:
            for ev in pygame.event.get():
                if ev.type == pygame.QUIT or (ev.type == pygame.KEYDOWN and ev.key in (pygame.K_ESCAPE, pygame.K_q)):
                    return 0
            status = None
            try:
                world = client.get_world()
                if world.id != episode:  # a new episode: the old camera went with the old world
                    episode, cam, cam_parent = world.id, None, None
                try:
                    world.wait_for_tick(1.0)
                except RuntimeError:
                    status = "CARLA is not ticking (no scenario running)"
                hero = find_hero(world, args.role)
                if hero is None:
                    if cam is not None:  # the scenario despawned the hero: no orphan sensor left behind
                        drop_camera(cam)
                        cam, cam_parent = None, None
                    status = status or f"waiting for '{args.role}' (spawned by the scenario)"
                else:
                    if cam is not None and (cam_parent != hero.id or not cam.is_alive):
                        drop_camera(cam)
                        cam, cam_parent = None, None
                    if cam is None:
                        cam, cam_parent = spawn_camera(world, hero, args, frames), hero.id
                    if status is None:
                        v = hero.get_velocity()
                        status = f"{args.role}  {math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z):5.2f} m/s"
            except RuntimeError as e:  # CARLA restarting or busy: keep the window, retry
                status, cam, cam_parent = f"CARLA: {e}", None, None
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
        drop_camera(cam)
        pygame.quit()


if __name__ == "__main__":
    sys.exit(main())
