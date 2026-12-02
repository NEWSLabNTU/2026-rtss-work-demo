#!/usr/bin/env python3
"""Does the CARLA server answer RPC with its map loaded? (run-board.sh step 5)

  carla_ready.py [--host localhost] [--port 2000] [--timeout 10]

One attempt, then exit: 0 and `<server version> <map name>` on stdout when
the server answers its version and serves a world whose map has a name;
1 and one line of why not on stdout otherwise. run-board.sh --sim carla
calls it every 2 s after `just carla::server`, within RB_CARLA_TIMEOUT,
before it starts the scenario side (just carla::sim).

Why not only the TCP port: CARLA opens port 2000 before it answers RPC
and before its first map is loaded, so an open port says nothing about a
server that will serve the bridge (run-board.sh used to wait for the port,
then 20 s). The calls are the ones
scenario-world-bridge's world server makes when it connects
(swb_carla_world backend::carla::connect_once: the version, the world, the
map's name), so this asks nothing of a starting server the bridge would not
ask anyway. The client is gone when this exits (swb's rule: a CARLA client
must not outlive its server). The `carla` package is the CARLA 0.9.16 wheel
the demo already uses (pip --user, ~/.local); not `python3 -I`, which would
hide it.
"""
import argparse
import sys


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="localhost")
    ap.add_argument("--port", type=int, default=2000)
    ap.add_argument("--timeout", type=float, default=10.0)
    a = ap.parse_args()
    try:
        import carla
    except ImportError as e:
        print(f"no carla Python package ({e}); pip install --user the CARLA 0.9.16 wheel")
        return 1
    try:
        c = carla.Client(a.host, a.port)
        c.set_timeout(a.timeout)
        ver = c.get_server_version()
        name = c.get_world().get_map().name
    except RuntimeError as e:
        print(f"CARLA at {a.host}:{a.port} did not answer: {str(e).strip()}")
        return 1
    if not name:
        print(f"CARLA {ver} at {a.host}:{a.port} answers, its first map is still loading")
        return 1
    print(f"{ver} {name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
