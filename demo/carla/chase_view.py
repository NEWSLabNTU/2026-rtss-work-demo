#!/usr/bin/env python3
"""View-only chase camera for the CARLA ego (`just carla::view`).

CARLA runs offscreen (`just carla::server`), so nothing shows its world. This client
attaches one RGB camera to the hero (role_name=hero) behind and above it (a spring
arm that does not collide), and draws its frames in a pygame window on $DISPLAY.
It never spawns a vehicle, never applies control and never changes world settings.

The camera exists only while a hero does, as scensim expects of sensors: scensim's
world server destroys any sensor whose vehicle is gone at its next Initialize
("Found N sensor(s) whose vehicle is gone"), and an unattached camera counts as one.

The camera lives in a carla.Client of its own, one per hero, and that whole client
is dropped when the hero goes, when the episode changes, or when the camera dies.
A listening sensor that is destroyed under the client (scensim's despawn or a world
reload) leaves the client asking for a stream that no longer exists, and the
server logs "ERROR: Invalid session: no stream available with id N" for every
request: the booth's CARLA log grew at ~14,000 lines/s (2026-12-03). sensor.stop()
does not help once the actor is gone; dropping the client closes its streaming
socket, which does. The client that watches for the hero has no sensors.

Dropping the client after the fact still costs a burst (the client retries until it is
gone), so the camera is closed BEFORE the hero is despawned: scensim's world server
announces each despawn on its sensor-release channel (sensor_release.rs: PUB
`release <actor_id> <role_name>` on 127.0.0.1:5556, then it waits briefly for one
`released <actor_id>` on 5557 and despawns with destroy_with_children). This client
subscribes to the notices and closes the hero's camera on one. It never sends the
ack: the world server despawns on the first ack it gets, and that must be acb_bridge's,
whose lidar and IMU are on the same hero.

While CARLA is not ticked (scensim runs it synchronous and ticks it only during a
scenario), the window stays up and says so. The cost is one extra camera render on
the CARLA GPU (default 960x540 at 20 Hz). Esc, q, closing the window, Ctrl-C or
SIGTERM ends it; the camera is destroyed on exit.
"""
import argparse
import gc
import os
import math
import queue
import signal
import sys
import threading
import time

import carla
import numpy as np
import pygame
import zmq

import booth_hud

ROLE = "rtss_chase_view"


def find_hero(world, role):
    for a in world.get_actors().filter("vehicle.*"):
        if a.attributes.get("role_name") == role:
            return a
    return None


class CamSession:
    """One hero's camera, in a carla.Client of its own (see the module docstring)."""

    def __init__(self, args, hero_id, episode, frames):
        self.hero_id, self.episode = hero_id, episode
        self.client = carla.Client(args.host, args.port)
        self.client.set_timeout(10.0)
        world = self.client.get_world()
        hero = world.get_actor(hero_id)
        if hero is None:
            raise RuntimeError(f"hero {hero_id} is gone")
        bp = world.get_blueprint_library().find("sensor.camera.rgb")
        bp.set_attribute("image_size_x", str(args.width))
        bp.set_attribute("image_size_y", str(args.height))
        bp.set_attribute("fov", str(args.fov))
        bp.set_attribute("sensor_tick", str(1.0 / args.rate))
        bp.set_attribute("role_name", ROLE)
        mount = carla.Transform(carla.Location(x=-args.back, z=args.up), carla.Rotation(pitch=args.pitch))
        self.cam = world.spawn_actor(bp, mount, attach_to=hero, attachment_type=carla.AttachmentType.SpringArmGhost)

        def on_image(img):
            a = np.frombuffer(img.raw_data, dtype=np.uint8).reshape((img.height, img.width, 4))
            try:
                frames.put_nowait(a[:, :, 2::-1].swapaxes(0, 1).copy())  # BGRA -> RGB, (w, h, 3)
            except queue.Full:
                pass

        self.cam.listen(on_image)

    def alive(self):
        try:
            return self.cam.is_alive
        except RuntimeError:
            return False

    def close(self, destroy=True):
        """Stop the camera's stream, destroy the camera if it still exists (not after a
        release notice: scensim's destroy_with_children takes it, and a destroy racing
        that one only logs "failed to destroy actor"), then drop the client, whose
        streaming socket goes with it."""
        try:
            self.cam.stop()
        except RuntimeError:
            pass
        try:
            if destroy and self.cam.is_alive:
                self.cam.destroy()
        except RuntimeError:
            pass
        self.cam = None
        self.client = None
        gc.collect()


def close(session, destroy=True):
    if session is not None:
        session.close(destroy)
    return None


def watch_releases(endpoint, on_release, stop):
    """Call on_release(actor_id) for every `release <actor_id> <role>` scensim's world
    server publishes. Subscribe only: never acknowledge (see the module docstring)."""
    ctx = zmq.Context.instance()
    sub = ctx.socket(zmq.SUB)
    sub.setsockopt_string(zmq.SUBSCRIBE, "release ")
    sub.setsockopt(zmq.RCVTIMEO, 200)
    sub.setsockopt(zmq.LINGER, 0)
    sub.connect(endpoint)
    try:
        while not stop.is_set():
            try:
                frame = sub.recv_string()
            except zmq.Again:
                continue
            parts = frame.split()
            if len(parts) >= 2 and parts[0] == "release" and parts[1].isdigit():
                on_release(int(parts[1]))
    finally:
        sub.close()


def on_sigterm(signum, frame):
    raise KeyboardInterrupt


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--host", default="localhost")
    p.add_argument("--port", type=int, default=2000)
    p.add_argument("--role", default="hero", help="role_name of the vehicle to follow")
    p.add_argument("--width", type=int, default=1280, help="camera image width (scaled to the window)")
    p.add_argument("--height", type=int, default=720, help="camera image height")
    p.add_argument("--window", default="1280x720", help="window size when not --fullscreen")
    p.add_argument("--no-hud", action="store_true", help="the camera only, no ROS")
    p.add_argument("--fov", type=float, default=90.0)
    p.add_argument("--rate", type=float, default=20.0, help="camera frames per second (sim time)")
    p.add_argument("--back", type=float, default=7.0, help="metres behind the hero")
    p.add_argument("--up", type=float, default=3.0, help="metres above the hero")
    p.add_argument("--pitch", type=float, default=-12.0)
    p.add_argument("--fullscreen", action="store_true")
    p.add_argument("--release-notify", default="tcp://127.0.0.1:5556",
                   help="scensim's sensor-release notices (scensim_carla_world, SSV2_PORT + 1); empty: none")
    args = p.parse_args()
    signal.signal(signal.SIGTERM, on_sigterm)

    watch = carla.Client(args.host, args.port)  # never owns a sensor
    watch.set_timeout(20.0)

    os.environ.setdefault("SDL_AUDIODRIVER", "dummy")  # no sound: pygame would open ALSA for nothing
    pygame.init()
    if args.fullscreen:
        screen = pygame.display.set_mode((0, 0), pygame.FULLSCREEN)  # the display's own size
    else:
        screen = pygame.display.set_mode(tuple(int(v) for v in args.window.lower().split("x")))
    pygame.display.set_caption(f"CARLA chase view ({args.role})")
    pygame.mouse.set_visible(not args.fullscreen)
    frames = queue.Queue(maxsize=2)
    last_frame = None  # redrawn every loop: the HUD's translucent panels must not stack
    hud_state = booth_hud.HudState()
    if not args.no_hud:
        booth_hud.start(hud_state)
    hud = booth_hud.Hud(screen)
    last_tick = time.monotonic()

    session = None
    released = set()  # heroes announced for despawn: never attach to them again
    lock = threading.Lock()  # guards session and released; the release thread closes too

    def on_release(actor_id):
        nonlocal session
        with lock:
            released.add(actor_id)
            if session is not None and session.hero_id == actor_id:
                session = close(session, destroy=False)  # the despawn destroys it

    stop = threading.Event()
    if args.release_notify:
        threading.Thread(target=watch_releases, args=(args.release_notify, on_release, stop), daemon=True).start()
    try:
        while True:
            for ev in pygame.event.get():
                if ev.type == pygame.QUIT or (ev.type == pygame.KEYDOWN and ev.key in (pygame.K_ESCAPE, pygame.K_q)):
                    return 0
            status = None
            car = None
            try:
                world = watch.get_world()
                try:  # short, so the HUD keeps moving while the world is paused
                    world.wait_for_tick(0.1)  # not under the lock: a release must not wait for it
                    last_tick = time.monotonic()
                except RuntimeError:
                    if time.monotonic() - last_tick > 1.0:
                        status = "CARLA is not ticking (no scenario running)"
                hero = find_hero(world, args.role)
                with lock:
                    if session is not None and (session.episode != world.id or hero is None
                                                or hero.id != session.hero_id or not session.alive()):
                        session = close(session)  # gone, replaced, reloaded or dead: close its client
                    if hero is None:
                        status = status or f"waiting for '{args.role}' (spawned by the scenario)"
                    elif hero.id in released:
                        status = status or f"'{args.role}' is being despawned"
                    else:
                        if session is None:
                            session = CamSession(args, hero.id, world.id, frames)
                        v, ctl = hero.get_velocity(), hero.get_control()
                        car = dict(speed=math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z),
                                   throttle=ctl.throttle, brake=ctl.brake, steer=ctl.steer)
            except RuntimeError as e:  # CARLA restarting or busy: keep the window, retry
                with lock:
                    session = close(session)
                status = f"CARLA: {e}"
                time.sleep(1.0)

            try:
                img = pygame.surfarray.make_surface(frames.get_nowait())
                last_frame = pygame.transform.smoothscale(img, screen.get_size()) \
                    if img.get_size() != screen.get_size() else img
            except queue.Empty:
                pass
            if last_frame is not None:
                screen.blit(last_frame, (0, 0))
            else:
                screen.fill(booth_hud.rgb(booth_hud.C["bg"]))
            if args.no_hud:
                if status:
                    hud.text(status, hud.f_small, (255, 255, 0), (10, 10))
            else:
                hud.draw(hud_state, car, status)
            pygame.display.flip()
    except KeyboardInterrupt:
        return 0
    finally:
        stop.set()
        with lock:
            close(session)
        booth_hud.stop(hud_state)
        pygame.quit()


if __name__ == "__main__":
    sys.exit(main())
