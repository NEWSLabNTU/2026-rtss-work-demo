# RTSS@Work 2026 demo and evaluation -- task runner.
#
# The safety island is the submodule third-party/safety-island (pinned). Its
# own recipes (build, board-build, board-flash, sync, doctor, ...) are the
# `island` module: `just island::board-build`, `just island::doctor`. They
# run inside the submodule, and their build trees land there
# (third-party/safety-island/build-board, .../build/nros/models).
#
# This repo's recipes: the L3 container and its acts (just/l3-demo.just), the
# CARLA booth demo (just/carla.just), the evaluation contract check and the
# sample map. README.md says how to set up and run one board act.

ISLAND := "third-party/safety-island"
# The nano-ros tree the island pins (l3-island-qemu asks its CLI for QEMU).
NROS_ROOT := justfile_directory() / ISLAND / "third-party/nano-ros"
# RViz needs an X display; the demo box runs TurboVNC on :1 (`vncserver :1`).
VNC_DISPLAY := env("VNC_DISPLAY", ":1")

default:
    @just --list

# The island's recipes, run in the submodule (absent until it is checked out).
mod? island 'third-party/safety-island/justfile'

# play_launch check on every evaluation contract with the CI's pinned wheel (build/l3-ci).
contract-check:
    #!/usr/bin/env bash
    set -eo pipefail
    ver="$(sed -n 's/^ *PLAY_LAUNCH_VERSION: *"\(.*\)"/\1/p' .github/workflows/check.yml)"
    venv=build/l3-ci/play_launch-$ver
    # play_launch[humble] from the GitHub release's assets; a local
    # wheelhouse (PLAY_LAUNCH_WHEELHOUSE/play_launch-<ver>) wins.
    links="https://github.com/NEWSLabNTU/play_launch/releases/expanded_assets/v$ver"
    wh="${PLAY_LAUNCH_WHEELHOUSE:-}"
    [ -n "$wh" ] && [ -d "$wh/play_launch-$ver" ] && links="$wh/play_launch-$ver"
    [ -x $venv/bin/play_launch ] || { python3 -m venv $venv && $venv/bin/pip install -q "play_launch[humble]==$ver" --find-links "$links"; }
    env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin PLAY_LAUNCH="$PWD/$venv/bin/play_launch" \
        bash -c 'source /opt/ros/humble/setup.bash && exec .github/check-contracts.sh'

alias l3-check := contract-check

# The evaluation tools' selftest (the island's board half first), as CI runs it.
selftest:
    python3 tools/eval/selftest.py

# Fetch the sample map (pinned commit + sha256) into demo/map (gitignored).
demo-map:
    demo/fetch-map.sh

# A trace's provenance beside it (<out>.meta): the image's sha256 and the
# island revision it was built from. tools/eval/run-board.sh calls it.
[private]
_trace-meta out image:
    #!/usr/bin/env bash
    {
      echo "image={{image}}"
      echo "image_sha256=$(sha256sum "{{image}}" | cut -d' ' -f1)"
      echo "git_rev=$(git -C {{ISLAND}} rev-parse HEAD)$(git -C {{ISLAND}} diff --quiet --ignore-submodules HEAD -- src just 2>/dev/null || echo -dirty)"
      echo "eval_rev=$(git rev-parse HEAD)"
      echo "captured=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    } > "{{out}}.meta"

import 'just/l3-demo.just'
import 'just/carla.just'
