#!/usr/bin/env python3
"""View-only chase camera for the CARLA ego (`just carla view`).

CARLA runs offscreen (`just carla server`), so nothing shows its world. This client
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

The view moves with the mouse: drag to orbit the hero (left and right) and tilt the camera
(up and down), scroll to move it nearer or farther, right-click (or R, Home) to go back to
the default view. The camera is spawned again, once the mouse has been still for 0.3 s,
at the new place: CARLA does not reliably move a camera on a spring arm. The default
view (--back 6, --up 2.5, --pitch -8) keeps the road ahead below the HUD's banner.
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

    def __init__(self, args, view, hero_id, episode, frames):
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
        self.view = view.key()
        mount, attachment = view.mount()
        self.cam = world.spawn_actor(bp, mount, attach_to=hero, attachment_type=attachment)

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


class View:
    """Where the camera sits, relative to the hero: `dist` metres away, `up` above it,
    orbited `yaw` degrees from straight behind, tilted `pitch` degrees. The mouse
    changes it; reset() returns to the command line's view."""

    def __init__(self, args):
        self.args = args
        self.reset()

    def reset(self):
        self.dist, self.up, self.yaw, self.pitch = self.args.back, self.args.up, 0.0, self.args.pitch

    def zoom(self, steps):
        f = 0.9 ** steps  # wheel up: nearer
        d = min(40.0, max(2.5, self.dist * f))
        self.up *= d / self.dist  # keep the angle down to the hero
        self.dist = d

    def drag(self, dx, dy):
        self.yaw = (self.yaw + dx * 0.3 + 180.0) % 360.0 - 180.0
        self.pitch = min(10.0, max(-60.0, self.pitch - dy * 0.2))

    def key(self):
        return (round(self.dist, 2), round(self.up, 2), round(self.yaw, 1), round(self.pitch, 1))

    def mount(self):
        """(transform, attachment). Straight behind, a spring arm (smooth, never inside a
        wall); orbited, a rigid mount, since the spring arm points the camera along the
        hero whatever the yaw. `pitch` is the camera's angle to the horizon either way: the
        spring arm tilts the camera by the arm's own angle, atan(up / dist), on top of the
        pitch it is given (at 6 m back and 2.5 m up a pitch of -8 looked 30.6 degrees down,
        the road ahead behind the banner; booth screenshot 2026-12-05), so that is added back."""
        y = math.radians(self.yaw)
        spring = abs(self.yaw) < 0.5
        pitch = self.pitch + (math.degrees(math.atan2(self.up, self.dist)) if spring else 0.0)
        t = carla.Transform(carla.Location(x=-self.dist * math.cos(y), y=-self.dist * math.sin(y), z=self.up),
                            carla.Rotation(yaw=self.yaw, pitch=pitch))
        a = carla.AttachmentType.SpringArmGhost if spring else carla.AttachmentType.Rigid
        return t, a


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
    # The default keeps the road ahead in view below the HUD's banner (the top ~14 %):
    # at fov 90 and 16:9 the horizon is at 38 % of the height and the hero's roof at ~63 %.
    p.add_argument("--back", type=float, default=6.0, help="metres behind the hero")
    p.add_argument("--up", type=float, default=2.5, help="metres above the hero")
    p.add_argument("--pitch", type=float, default=-8.0)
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
    view = View(args)
    dragging = False
    last_input = 0.0  # monotonic time of the last view change: respawn once the mouse rests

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
                if ev.type == pygame.MOUSEWHEEL:
                    view.zoom(ev.y)
                    last_input = time.monotonic()
                elif ev.type == pygame.MOUSEBUTTONDOWN and ev.button == 1:
                    dragging = True
                elif ev.type == pygame.MOUSEBUTTONUP and ev.button == 1:
                    dragging = False
                elif ev.type == pygame.MOUSEMOTION and dragging:
                    view.drag(*ev.rel)
                    last_input = time.monotonic()
                elif (ev.type == pygame.MOUSEBUTTONDOWN and ev.button == 3) or \
                        (ev.type == pygame.KEYDOWN and ev.key in (pygame.K_r, pygame.K_HOME)):
                    view.reset()
                    last_input = time.monotonic()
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
                        if session is not None and session.view != view.key() and not dragging \
                                and time.monotonic() - last_input > 0.3:
                            session = close(session)  # the view moved: a camera at the new place
                        if session is None:
                            session = CamSession(args, view, hero.id, world.id, frames)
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
            if time.monotonic() - last_input < 3.0:
                hud.text("drag: orbit and tilt   wheel: nearer/farther   right-click or R: reset view",
                         hud.f_small, (230, 230, 230), (screen.get_width() // 2, screen.get_height() - 12), "midbottom")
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
