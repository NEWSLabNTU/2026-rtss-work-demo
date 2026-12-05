# The evaluation: the contract check, the tools' selftest, trace provenance.
set working-directory := '..'
set default-list   # `just <module>` lists the module's recipes (the convention: justfile)
import 'common.just'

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

alias check := contract-check

# The evaluation tools' selftest (the island's board half first), as CI runs it.
selftest:
    python3 tools/eval/selftest.py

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
