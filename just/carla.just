# ---- CARLA demo, unit C1: the CARLA ego on the island's domain ----------------
# docs/design/carla-island-demo.md section 1.2 and 5; how to run it:
# demo/carla/README.md. The ego (Autoware 1.5.0 + acb_bridge + the vehicle
# agent, scensim's `just ego-av`) runs on rmw_zenoh_cpp, domain 10,
# through the stock router (`just l3 router`), with this repo's overlay
# (build/l3-host-ws, `just l3 host-ws`) sourced between Autoware and acb, so
# tier4_system_launch is the overlay's (stock MRM off) and the availability
# converter publishes .../availability_raw for takeover_demo's gate. The
# scenario side (scensim's bridge, agent relay, SSv2) stays on Cyclone domain 9;
# the two meet over the relay's TCP socket (5560).
#
#   just carla check               0. the scensim checkout is SCENSIM_REF, built, Town01 there
#   just carla server              1. CARLA (1.0, or CARLA_VERSION=0.9.16) offscreen (blocks)
#   just l3 router                 2. the stock zenoh router, 7447 (blocks)
#   just carla sim                 3. world server + bridge + agent relay, Cyclone domain 9 (blocks)
#   just carla ego                 4. the ego on zenoh, domain 10 (blocks; wait for Startup complete)
#   just carla takeover            5. availability gate, odd_monitor, ... (blocks)
#   just carla scenario <xosc>     6. one SSv2 scenario -> its junit
#   just l3 nodes                  the domain-10 graph
#
# SAI_ACT_TRIGGER (C4) reaches the scenario: town01_island_encore.xosc runs
# `$(env SAI_ACT_TRIGGER true) hpc-loss` at its place (run-board.sh sets it to
# demo/carla/act_trigger.py and the act's socket; unset, `true`, a no-op).
#
# Every recipe runs under `env -i`: the login shell on this host carries
# third-party/autoware/install-<ver> ahead of /opt/autoware and the Cyclone env of .envrc.
# ZENOH_RUNTIME as in the L3 image (demo/l3/README.md trap 2c): with zenoh's
# Net runtime on one worker a session deadlocks under the join churn of ~200
# peer sessions; C1's first start hung one composable (iv_msgs) in its
# constructor for 7 min without it. It made the hang rarer, not impossible:
# demo/carla/play_launch.yaml paces the start and reloads a wedged composable.
# container_mode:=observable (scensim's default is isolated): every process is
# a zenoh peer and peers mesh, so one process per container (~80) instead of
# one per composable (~200); in isolated mode 2 of 5 starts failed (a
# subscription that never received; a drive that did not arrive).
#
# scensim (NEWSLabNTU/scensim; formerly scenario-world-bridge and
# carla-scenario-bridge) is used from a source checkout at SCENSIM_REF, through
# its developer recipes: its testbench workflow (`scensim run`, the pip
# release) cannot run this ego yet -- a pilot runs on the stack's Cyclone DDS
# and the seat's domain, under play_launch's isolated containers, and a
# `kind: none` pilot cannot serve SSv2's Autoware ego (demo/carla/README.md,
# "scensim v0.2.1"). Recipe by recipe:
#   just carla server    acb's third_party/carla/run.sh (in the foreground, so
#                   run-board.sh owns its process group; scensim's own
#                   `just carla-start` wraps the same script in a systemd unit)
#   just carla sim       `just run ego_launch:=none vehicle_physics:=none` (since
#                   scensim's roadmap 073 S9 `just run` starts an ego of its own
#                   unless told not to; the physics: see the recipe)
#   just carla ego       `just ego-av` (unchanged)
#   just carla scenario  `just scenario-direct` (`just scenario` is the testbench
#                   workflow now and refuses output_directory:=)
# scensim takes project settings as recipe arguments, name:=value, and refuses
# the old variables by name (MAP_NAME, EGO_OVERLAY, LAUNCH_RVIZ, ...; CARLA_RENDER
# in run.sh). Only host settings stay in the environment: CARLA_PORT,
# EGO_ROS_DOMAIN_ID, EGO_RMW_IMPLEMENTATION. CARLA_EGO_ARGS and OUTPUT_DIR below
# are this repo's knobs, turned into arguments here and never handed to scensim.
set working-directory := '..'
set default-list   # `just <module>` lists the module's recipes (the convention: justfile)
import 'common.just'

# CARLA_VERSION: 1.0, the demo's platform (default; with Autoware 2.1.0): CARLA10_DIR, a
# scensim main tree built with carla-10 (default ~/scensim-carla10, on both hosts), the 1.0
# body tesla_model3_carla_1_0 and its catalog, the spec's physics, a 64-channel top lidar,
# quality CARLA_QUALITY (default Medium), booted straight into Town01_Opt. README, "CARLA 1.0".
# 0.9.16, the legacy platform (with Autoware 1.5.0): CARLA_DIR, scensim v0.2.1 in a sibling
# `scensim` of this repo, tesla_model3 on CARLA's blueprint physics, Town01.
CARLA_VERSION := if env("CARLA_VERSION", "") == "" { "1.0" } else { env("CARLA_VERSION") }  # empty = unset
# The scensim the demo runs on, per CARLA: a checkout of NEWSLabNTU/scensim at this ref, built
# (`just build` there; for 1.0 its CARLA crates again with carla-10, setup.sh scensim-carla10)
# with its maps. `just carla check` verifies it.
SCENSIM_REF := if CARLA_VERSION == "1.0" { "3294cddc" } else { "v0.2.1" }
SCENSIM_SHA := if CARLA_VERSION == "1.0" { "3294cddc517c85b518dc7aa0aa05d44ccab8f48d" } else { "72939722844ac0811959bbbf85f360a119944427" }
# The Autoware vehicle model of the CARLA's body: tesla_model3_carla_1_0 on 1.0 (wheel base
# 2.876 m, the spec's physics), tesla_model3 on 0.9.16. VEHICLE_MODEL overrides it.
VEHICLE_MODEL := env("VEHICLE_MODEL", if CARLA_VERSION == "1.0" { "tesla_model3_carla_1_0" } else { "tesla_model3" })
# The scensim checkout (SCENSIM_DIR, or CSB_DIR, the old name).
SCENSIM_DIR := env("SCENSIM_DIR", env("CSB_DIR", if CARLA_VERSION == "1.0" { home_directory() / "scensim-carla10" } else { parent_directory(justfile_directory()) / "scensim" }))
CARLA_DIR := env("CARLA_DIR", home_directory() + "/carla-0.9.16")
CARLA10_DIR := env("CARLA10_DIR", home_directory() + "/carla-1.0")
# The demo's diagnostic graph, per release (2.1.0's is rebased on the profile's 2.0.0 graph)
CARLA_GRAPH := "share/tier4_system_launch/config/diagnostics/autoware-carla-l3" + (if AUTOWARE_VERSION == "1.5.0" { "" } else { "-" + AUTOWARE_VERSION }) + ".yaml"

# Check the scensim checkout: at SCENSIM_REF, built, Town01's map there. C1
check:
    #!/usr/bin/env bash
    d="{{SCENSIM_DIR}}"; bad=0
    [ -f "$d/justfile" ] || { echo "carla check: no scensim checkout at $d (set SCENSIM_DIR)" >&2; exit 1; }
    head=$(git -C "$d" rev-parse HEAD 2>/dev/null)
    if [ "$head" = "{{SCENSIM_SHA}}" ]; then echo "carla check: $d is scensim {{SCENSIM_REF}} ($head)"
    else echo "carla check: $d is at ${head:-?} ($(git -C "$d" describe --tags 2>/dev/null)), not {{SCENSIM_REF}} ({{SCENSIM_SHA}}): git -C $d checkout {{SCENSIM_REF}}" >&2; bad=1; fi
    if [ -n "$(git -C "$d" status --porcelain --untracked-files=no --ignore-submodules=dirty 2>/dev/null)" ]; then
        echo "carla check: $d has local changes:" >&2; git -C "$d" status --short --untracked-files=no --ignore-submodules=dirty >&2; bad=1; fi
    if git -C "$d" submodule status src/autoware_carla_bridge src/scensim_carla_world src/scenario_simulator_v2 2>/dev/null | grep -q '^[-+]'; then
        echo "carla check: a CARLA submodule is missing or off its pin: git -C $d submodule update --init --recursive (README, From source)" >&2; bad=1; fi
    [ -f "$d/install/scensim_launch/share/scensim_launch/launch/carla.launch.xml" ] || { echo "carla check: $d is not built: just build there" >&2; bad=1; }
    [ -f "$d/data/carla-autoware-bridge/Town01/lanelet2_map.osm" ] || { echo "carla check: no Town01 map in $d/data: just download-maps there" >&2; bad=1; }
    if [ "{{CARLA_VERSION}}" = 1.0 ]; then
        [ -x "{{CARLA10_DIR}}/CarlaUnreal.sh" ] || { echo "carla check: no CARLA 1.0 at {{CARLA10_DIR}} (set CARLA10_DIR; setup.sh carla10)" >&2; bad=1; }
    else
        [ -x "{{CARLA_DIR}}/CarlaUE4.sh" ] || { echo "carla check: no CARLA 0.9.16 at {{CARLA_DIR}} (set CARLA_DIR)" >&2; bad=1; }
    fi
    [ "$bad" = 0 ] && echo "carla check: ok"
    exit $bad

# NDT_IMPL: the ego's NDT, stock (default, Autoware's autoware_ndt_scan_matcher) or cuda
# (the GPU NDT, cuda_ndt_matcher, which third-party/autoware builds and can start instead).
[private]
_env cmd:
    #!/usr/bin/env bash
    [ -f {{L3_HOST_WS}}/install/setup.bash ] || { echo "no host overlay -- run: just l3 host-ws"; exit 1; }
    [ -f "{{SCENSIM_DIR}}/justfile" ] || { echo "no scensim at {{SCENSIM_DIR}} (set SCENSIM_DIR; just carla check)"; exit 1; }
    # EGO_ROS_DOMAIN_ID and ZENOH_CONFIG_OVERRIDE pass through for a test ego beside the
    # booth's (another domain, its own router); unset, domain 10 and the stock router.
    exec env -i HOME="$HOME" USER="$USER" TERM=dumb \
        PATH=/usr/local/bin:/usr/bin:/bin:$HOME/.cargo/bin:$HOME/.local/bin \
        CARLA_PORT="${CARLA_PORT:-2000}" CARLA_HOST="${CARLA_HOST:-localhost}" \
        ${WORLD_BIND:+WORLD_BIND="$WORLD_BIND"} \
        CARLA_VERSION="{{CARLA_VERSION}}" ${SCENSIM_VEHICLES:+SCENSIM_VEHICLES="$SCENSIM_VEHICLES"} \
        EGO_ROS_DOMAIN_ID="${EGO_ROS_DOMAIN_ID:-10}" EGO_RMW_IMPLEMENTATION=rmw_zenoh_cpp \
        ${ZENOH_CONFIG_OVERRIDE:+"ZENOH_CONFIG_OVERRIDE=$ZENOH_CONFIG_OVERRIDE"} \
        SAI_ACT_TRIGGER="${SAI_ACT_TRIGGER:-true}" NDT_IMPL="${NDT_IMPL:-stock}" \
        ZENOH_RUNTIME="(net: (worker_threads: 8))" \
        bash -c '{{cmd}}'

# CARLA offscreen on the NVIDIA card (blocks). C1
# 0.9.16: Town01 at boot. 1.0: CARLA_QUALITY (default Medium), booted straight into
# Town01_Opt. CARLA 1.0 boots Town10HD_Opt (its DefaultEngine.ini), and a load_world to
# Town01_Opt holds both towns on the GPU during the switch: Low peaked at 7.3 GB of the
# 8 GB, Medium and High ran out of memory. Booted in Town01_Opt, with the booth's sensors
# and the chase view: Low 5.3, Medium 6.7, High 7.5 GB. The boot map is a per-user
# Engine.ini setting, written before every start (UE deletes that file when it exits);
# a positional map, -ini: and -ExecCmds have no effect in the Shipping build.
server:
    #!/usr/bin/env bash
    if ss -ltn | awk '{print $4}' | grep -qE "[:.]${CARLA_PORT:-2000}$"; then echo "carla server: ${CARLA_PORT:-2000} is already listening"; exit 1; fi
    case "{{CARLA_VERSION}}" in
    0.9.16)
        exec env -u DISPLAY CARLA_DIR="{{CARLA_DIR}}" \
            "{{SCENSIM_DIR}}/src/autoware_carla_bridge/third_party/carla/run.sh" map:=Town01 render:=offscreen ;;
    1.0)
        [ -x "{{CARLA10_DIR}}/CarlaUnreal.sh" ] || { echo "carla server: no CARLA 1.0 at {{CARLA10_DIR}} (set CARLA10_DIR)" >&2; exit 1; }
        cfg="$HOME/.config/Epic/CarlaUnreal/Saved/Config/Linux"; mkdir -p "$cfg"
        m=/Game/Carla/Maps/Town01_Opt.Town01_Opt
        printf '; written by `just carla server` (CARLA_VERSION=1.0): boot Town01_Opt, no town switch\n[/Script/EngineSettings.GameMapsSettings]\nGameDefaultMap=%s\nServerDefaultMap=%s\n' "$m" "$m" > "$cfg/Engine.ini"
        echo "carla server: CARLA 1.0, ${CARLA_QUALITY:-Medium}, port ${CARLA_PORT:-2000}, booting Town01_Opt"
        exec env -u DISPLAY "{{CARLA10_DIR}}/CarlaUnreal.sh" -RenderOffScreen -nosound \
            -quality-level="${CARLA_QUALITY:-Medium}" -carla-rpc-port="${CARLA_PORT:-2000}" ;;
    *) echo "carla server: CARLA_VERSION={{CARLA_VERSION}}: 0.9.16 or 1.0" >&2; exit 1 ;;
    esac

# scensim's simulation side: world server + bridge + agent relay, no ego, Cyclone domain 9 (blocks).
# vehicle_physics:=none: CARLA's blueprint physics, as the demo ran before scensim's
# 077 G55. With v0.2.1's default (the spec's physics) the ego overshot Autoware's
# 4.17 m/s to 7.06 m/s under a -1.0 m/s^2 command and SSv2 ended the act scenarios
# (README, "scensim v0.2.1"). autoware_overlay:=false: no Autoware starts here, and
# scensim after v0.2.1 refuses to run without its fix overlay unless told (issue 262). C1
# CARLA_VERSION=1.0: the spec's physics (scensim's default; its world server built for 1.0
# applies carla_physics_1.0.yaml), which the 1.0 body's Autoware model and pedal maps match.
sim:
    #!/usr/bin/env bash
    phys="vehicle_physics:=none"; [ "{{CARLA_VERSION}}" = 1.0 ] && phys=""
    exec just carla _env "exec just -f \"{{SCENSIM_DIR}}/justfile\" run ego_launch:=none $phys autoware_overlay:=false"

# The Autoware half of the ego on the AGX Orin (blocks; two-host). scensim's `just ego-av`
# without acb_bridge and the vehicle agent, which run on the laptop (`just carla acb`):
# play_launch of autoware_sim_profile's autoware.launch.xml, the file acb_launch's
# carla_simulator.launch.xml includes, with ego-av's sourcing order (Autoware, scensim's
# Autoware fix overlay, this repo's ego overlay + patched rclcpp, scensim's install) and
# play_launch flags, and just carla ego's overlay arguments. Only the profile packages are
# built in SCENSIM_DIR on arm64 (carla-sys has no arm64 build); the Town01 map dir is a
# copy of the laptop's (rsync -aL). /clock comes from acb on the laptop over zenoh.
ego-orin *args="":
    #!/usr/bin/env bash
    # EGO_ROUTER_PORT: the local router the ego dials (a test ego's own; default 7447)
    rp="${EGO_ROUTER_PORT:-7447}"
    if ! (exec 3<>/dev/tcp/127.0.0.1/$rp) 2>/dev/null; then
        echo "carla ego-orin: nothing listens on 127.0.0.1:$rp -- start the router first (just l3 router)" >&2; exit 1
    fi
    s="{{SCENSIM_DIR}}"
    [ -f "$s/install/autoware_sim_profile/share/autoware_sim_profile/launch/autoware.launch.xml" ] \
        || { echo "carla ego-orin: no autoware_sim_profile in $s/install (setup.sh --run scensim-orin)" >&2; exit 1; }
    map="$s/data/carla-autoware-bridge/Town01"
    [ -f "$map/lanelet2_map.osm" ] || { echo "carla ego-orin: no Town01 map at $map (setup.sh --run scensim-orin)" >&2; exit 1; }
    ws="$PWD/{{L3_HOST_WS}}/install"
    # carla_simulator.launch.xml's defaults for the profile's required arguments
    # VEHICLE_MODEL: tesla_model3 (CARLA 0.9.16's body) or tesla_model3_carla_1_0 (CARLA
    # 1.0's, wheel base 2.876 m; scensim after v0.2.1, e.g. SCENSIM_DIR=~/scensim-main).
    # The sensor kit is the same for both.
    args="map_path:=$map vehicle_model:={{VEHICLE_MODEL}} sensor_model:=tesla_model3_sensor_kit"
    args+=" use_sim_time:=true traffic_light_fusion_only:=true publish_ground_truth_objects:=false rviz:=false"
    # The profile's release switch (1.5.0 or 2.1.0: its own components or upstream 2.x's).
    # 2.1.0 ships no packaged models: its data_path is its own (AUTOWARE_DATA, default
    # ~/autoware_data/ml_models, Autoware 1.9+'s default and autoware-download-models' target),
    # so no 2.1.0 TensorRT engine lands beside 1.5.0's models in ~/autoware_data.
    args+=" autoware_release:={{AUTOWARE_VERSION}}"
    if [ "{{AUTOWARE_VERSION}}" != 1.5.0 ]; then
        data="${AUTOWARE_DATA:-$HOME/autoware_data/ml_models}"; mkdir -p "$data"
        args+=" data_path:=$data"
    fi
    # LiDAR object detection: CenterPoint (TensorRT, fp16) by default, from the engines
    # tools/models/build-engines.sh builds (setup.sh autoware-engines fetches them).
    # Without its engine, a node would build it at launch (5-10 min) and Autoware would
    # not start in time: fall back to clustering. LIDAR_DETECTION_MODEL=clustering keeps
    # the demo's earlier perception.
    ldm="${LIDAR_DETECTION_MODEL:-centerpoint}"
    if [ "$ldm" = centerpoint ]; then
        if [ "{{AUTOWARE_VERSION}}" = 1.5.0 ]; then eng="$HOME/autoware_data/lidar_centerpoint/pts_backbone_neck_head_centerpoint.engine"
        else eng="$data/lidar_centerpoint/base/pts_backbone_neck_head.engine"; fi
        [ -f "$eng" ] || { echo "carla ego-orin: WARNING: no CenterPoint engine at $eng: lidar_detection_model:=clustering" >&2; ldm=clustering; }
    fi
    args+=" lidar_detection_model:=$ldm"
    args+=" operation_mode_availability_topic:=/system/operation_mode/availability_raw"
    args+=" l3_diagnostic_graph_path:=$PWD/third-party/autoware/install-{{AUTOWARE_VERSION}}/tier4_system_launch/{{CARLA_GRAPH}} ${CARLA_EGO_ARGS:-} {{args}}"
    log_dir="$PWD/build/carla-ego-orin/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$log_dir"
    # EGO_WEB: play_launch's web UI address (EGO_WEB=off: none)
    web="--web-addr ${EGO_WEB:-0.0.0.0:8082}"; [ "${EGO_WEB:-}" = off ] && web="--disable-web-ui"
    # scensim's Autoware fix overlay is built for 1.5.0 only; on 2.1.0 its own source
    # function declines it (stock 2.1.0 packages). scensim's install was built over 1.5.0,
    # so its setup.bash would source /opt/autoware/1.5.0 again, ahead of 2.1.0: on another
    # release only its local_setup.bash (its packages are launch files and scripts).
    sc_setup="$s/install/setup.bash"; [ "{{AUTOWARE_VERSION}}" = 1.5.0 ] || sc_setup="$s/install/local_setup.bash"
    # 2.1.0's fix overlay (the same four fixes as scensim's 1.5.0 one, ported to
    # universe 0.53.0 / core 1.10.0: pose_instability_detector's empty twist range,
    # blind_spot right turns, NDT step reversal, localization_util pop_old), built by
    # setup.sh autoware-fixes into AW_FIX_OVERLAY (default ~/aw21-fixes/install).
    fix21=""
    if [ "{{AUTOWARE_VERSION}}" = 2.1.0 ]; then
        fx="${AW_FIX_OVERLAY:-$HOME/aw21-fixes/install}"
        if [ -f "$fx/local_setup.bash" ]; then fix21="source \"$fx/local_setup.bash\" &&"
        else echo "carla ego-orin: WARNING: no 2.1.0 fix overlay at $fx: stock 2.1.0 (pose_instability_detector can die)" >&2; fi
    fi
    exec just carla _env "source {{AUTOWARE_PREFIX}}/setup.bash >/dev/null 2>&1 && \
        source \"$s/scripts/autoware_overlay.bash\" && scensim_autoware_overlay_source \"$s/third_party/autoware_overlay\" true && \
        $fix21 \
        export EGO_L3_WS=\"$ws\" && source \"$PWD/demo/carla/ego-overlay.bash\" && source \"$sc_setup\" && \
        export RMW_IMPLEMENTATION=\$EGO_RMW_IMPLEMENTATION ROS_DOMAIN_ID=\$EGO_ROS_DOMAIN_ID && unset CYCLONEDDS_URI ROS_LOCALHOST_ONLY && \
        echo \"carla ego-orin: Autoware {{AUTOWARE_VERSION}}, \$RMW_IMPLEMENTATION, domain \$ROS_DOMAIN_ID, args $args\" && \
        exec play_launch launch --disable-diagnostics $web \
            --container-mode observable --composable-respawn on-crash --log-dir \"$log_dir\" \
            -c \"$PWD/demo/carla/play_launch.yaml\" \
            autoware_sim_profile autoware.launch.xml $args"

# RViz for the two-host ego on the Orin's display (VNC_DISPLAY, default :1; blocks). two-host
# The CARLA car's vehicle_info (VEHICLE_MODEL, the CARLA's body by default), sim time from acb's /clock.
rviz config="demo/carla/rviz/booth.rviz":
    #!/usr/bin/env bash
    vm="{{VEHICLE_MODEL}}"
    vi="{{SCENSIM_DIR}}/install/${vm}_description/share/${vm}_description/config/vehicle_info.param.yaml"
    [ -f "$vi" ] || { echo "carla rviz: no $vi (setup.sh --run scensim-orin)" >&2; exit 1; }
    DISPLAY="{{VNC_DISPLAY}}" just l3 _host "source demo/l3/container/bin/l3-env; exec bash demo/carla/rviz/booth-rviz.sh {{config}} $vi"

# The ego on rmw_zenoh_cpp, domain 10, the island's overlay, the merged graph (blocks). C1
ego:
    #!/usr/bin/env bash
    if ! (exec 3<>/dev/tcp/127.0.0.1/7447) 2>/dev/null; then
        echo "carla ego: nothing listens on 127.0.0.1:7447 -- start the router first (just l3 router)" >&2; exit 1
    fi
    # scensim's ego-av arguments: its own (overlay:=, container_mode:=, play_launch_args:=),
    # then acb_launch carla_simulator.launch.xml's; CARLA_EGO_ARGS last, so they win
    ws="$PWD/{{L3_HOST_WS}}/install"
    args="overlay:=$PWD/demo/carla/ego-overlay.bash container_mode:=observable"
    # LiDAR object detection: CenterPoint (TensorRT, fp16) by default, from the engines
    # tools/models/build-engines.sh builds (setup.sh autoware-engines fetches them).
    # Without its engine, a node would build it at launch (5-10 min) and Autoware would
    # not start in time: fall back to clustering. LIDAR_DETECTION_MODEL=clustering keeps
    # the demo's earlier perception.
    ldm="${LIDAR_DETECTION_MODEL:-centerpoint}"
    if [ "$ldm" = centerpoint ]; then
        if [ "{{AUTOWARE_VERSION}}" = 1.5.0 ]; then eng="$HOME/autoware_data/lidar_centerpoint/pts_backbone_neck_head_centerpoint.engine"
        else eng="$data/lidar_centerpoint/base/pts_backbone_neck_head.engine"; fi
        [ -f "$eng" ] || { echo "carla ego-orin: WARNING: no CenterPoint engine at $eng: lidar_detection_model:=clustering" >&2; ldm=clustering; }
    fi
    args+=" lidar_detection_model:=$ldm"
    args+=" operation_mode_availability_topic:=/system/operation_mode/availability_raw"
    args+=" l3_diagnostic_graph_path:=$PWD/third-party/autoware/install-{{AUTOWARE_VERSION}}/tier4_system_launch/{{CARLA_GRAPH}} ${CARLA_EGO_ARGS:-}"
    exec just carla _env "echo \"carla ego: \$EGO_RMW_IMPLEMENTATION, domain \$EGO_ROS_DOMAIN_ID\"; echo \"carla ego: args $args\"; exec just -f \"{{SCENSIM_DIR}}/justfile\" ego-av play_launch_args:=\"-c $PWD/demo/carla/play_launch.yaml\" $args"

# takeover_demo beside the CARLA ego: gate, odd_monitor, HMI, hazard relay (blocks). C1
# Under play_launch so the gate gets SCHED_FIFO 20 from takeover.system.posix.yaml
# through play_launch's capped RT helper (`play_launch setcap` once per install),
# whatever the session's rtprio limit. No interception shim in the gate's
# publish path; node logs in build/l3-host-ws/play_log/takeover/latest/node/.
takeover *args="":
    just l3 _host 'source demo/l3/container/bin/l3-env; exec play_launch launch --disable-web-ui --disable-diagnostics --interception off --log-dir "$L3_LOG_DIR/takeover" --sched "$(ros2 pkg prefix takeover_demo)/share/takeover_demo/launch/takeover.system.posix.yaml" --sched-apply warn takeover_demo takeover.launch.xml driver_button:=false hold_on_clock_stall:=true viz:=true {{args}}'

# One SSv2 scenario against the zenoh ego (scensim `just scenario-direct`; junit in $OUTPUT_DIR, default /tmp). C1
# The demo's scenarios take the ego from $(env SCENSIM_VEHICLES): sim_vehicle_spec's catalog of
# the CARLA's body (0.9.16: catalogs/, 1.0: catalogs/carla-1.0/), which scensim's bridge checks.
scenario xosc:
    #!/usr/bin/env bash
    x="$(realpath "{{xosc}}")"; out="${OUTPUT_DIR:-/tmp}"
    cat="{{SCENSIM_DIR}}/install/sim_vehicle_spec/share/sim_vehicle_spec/catalogs"
    [ "{{CARLA_VERSION}}" = 1.0 ] && cat="$cat/carla-1.0"
    [ -f "$cat/vehicles.xosc" ] || { echo "carla scenario: no vehicle catalog at $cat" >&2; exit 1; }
    export SCENSIM_VEHICLES="${SCENSIM_VEHICLES:-$cat}"
    exec just carla _env "exec just -f \"{{SCENSIM_DIR}}/justfile\" scenario-direct \"$x\" output_directory:=\"$out\""

# The island's two always-on outputs (mrm_state NORMAL, emergency control_cmd) for a run with NO island (blocks). C1
standin:
    just l3 _host 'source demo/l3/container/bin/l3-env; exec python3 demo/carla/island_standin.py'

# The patched librclcpp for the native ego (demo/l3/README.md trap 2b), built for
# the host's own rclcpp version into build/l3-host-rclcpp. The L3 image carries
# the same patch over 16.0.19 (demo/l3/container/Dockerfile, stage rclcpp);
# without it behavior_path_planner went silent on the first route in every C1
# scenario on rmw_zenoh_cpp (the agent stuck in PLANNING). Only the ego loads it:
# demo/carla/ego-overlay.bash puts its lib first on LD_LIBRARY_PATH. C1
rclcpp:
    #!/usr/bin/env bash
    set -eo pipefail
    ver="$(dpkg-query -W -f '${Version}' ros-humble-rclcpp | cut -d- -f1)"
    dir=build/l3-host-rclcpp
    patch="$PWD/demo/l3/container/patches/rclcpp-16.0.19-executor-keep-group-guard-conditions.patch"
    if [ -f $dir/install/rclcpp/lib/librclcpp.so ] && [ "$(cat $dir/version 2>/dev/null)" = "$ver" ]; then
        echo "carla rclcpp: $dir has rclcpp $ver patched already"; exit 0
    fi
    rm -rf $dir; mkdir -p $dir/src
    git clone -q -c advice.detachedHead=false --depth 1 --branch "$ver" https://github.com/ros2/rclcpp.git $dir/src/rclcpp
    git -C $dir/src/rclcpp apply "$patch"
    start=$(date +%s)
    env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin bash -c "source /opt/ros/humble/setup.bash && cd $dir && \
        MAKEFLAGS=-j${CARLA_RCLCPP_JOBS:-8} colcon build --packages-select rclcpp --event-handlers console_direct- \
        --cmake-args -DCMAKE_BUILD_TYPE=RelWithDebInfo -DBUILD_TESTING=OFF" > $dir/build.log 2>&1 \
        || { tail -40 $dir/build.log; exit 1; }
    strip --strip-debug $dir/install/rclcpp/lib/librclcpp.so
    echo "$ver" > $dir/version
    echo "carla rclcpp: rclcpp $ver + $(basename "$patch") in $(( $(date +%s) - start )) s -> $dir/install/rclcpp/lib"

# ---- Two hosts: CARLA + acb on the laptop, Autoware on the AGX Orin ----------------
# The CARLA client library has no arm64 build, so scensim's `just ego-av` is cut along
# its own seam (acb_launch carla_simulator.launch.xml = the Autoware profile + acb_bridge):
# the laptop runs CARLA, the scenario side (`just carla sim`, Cyclone domain 9, local),
# acb_bridge and the vehicle agent (`just carla acb`); the Orin runs the Autoware profile
# (`just carla ego-orin` there), the stock router, the island gateway and takeover_demo.
# They meet on rmw_zenoh_cpp, domain 10: the laptop's router (`just carla router-laptop`)
# is connected to the Orin's (tcp/192.168.71.2:7447), router to router, and the laptop's
# nodes use the default tcp/localhost:7447. Peer sessions listen on localhost only, so
# no peer mesh forms across the hosts; each topic crosses the link once, between the
# routers. The link: direct Ethernet, laptop 192.168.71.1, Orin 192.168.71.2.
#
#   laptop: just carla server; just carla router-laptop; just carla sim; just carla acb
#   orin:   just l3 router; just carla ego-orin; just carla takeover
#   laptop: just carla scenario <xosc>
ORIN_ROUTER := env("ORIN_ROUTER", "tcp/192.168.71.2:7447")

# The laptop's rmw_zenohd on localhost:7447, connected to the Orin's router (blocks). two-host
router-laptop port="7447":
    #!/usr/bin/env bash
    if ss -ltn | awk '{print $4}' | grep -qE "[:.]{{port}}$"; then echo "carla router-laptop: {{port}} is already listening"; exit 1; fi
    echo "carla router-laptop: listen tcp/localhost:{{port}}, connect {{ORIN_ROUTER}}"
    exec env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin bash -c \
        'source /opt/ros/humble/setup.bash; export ZENOH_CONFIG_OVERRIDE="listen/endpoints=[\"tcp/localhost:{{port}}\"];connect/endpoints=[\"{{ORIN_ROUTER}}\"]"; exec ros2 run rmw_zenoh_cpp rmw_zenohd'

# acb_bridge + the vehicle agent on zenoh, domain 10, no Autoware (blocks; after just carla sim). two-host
acb *args="":
    #!/usr/bin/env bash
    if ! (exec 3<>/dev/tcp/127.0.0.1/7447) 2>/dev/null; then
        echo "carla acb: nothing listens on 127.0.0.1:7447 -- start the router first (just carla router-laptop)" >&2; exit 1
    fi
    [ -f "{{SCENSIM_DIR}}/install/setup.bash" ] || { echo "carla acb: {{SCENSIM_DIR}} is not built (just carla check)" >&2; exit 1; }
    map="{{SCENSIM_DIR}}/data/carla-autoware-bridge/Town01"
    # Under play_launch on scensim's ego web port (SCENSIM_WEB_PORT + 2 = 8082), as `just
    # ego-av` runs: scensim's carla_up.sh (`just carla scenario`) takes the ego for a
    # separate stack only when a `play_launch launch ... --web-addr <ip>:8082` process
    # exists. Without one, it restarts just carla sim's ego-less stack WITH an ego of its own,
    # a second Autoware on this laptop. 127.0.0.1: the web UI is not exposed on the link.
    # The world server's sensor-release sockets follow its bind host (scensim world.bind,
    # WORLD_BIND): loopback unless it serves a LAN address (CARLA as a service).
    rel=127.0.0.1; case "${WORLD_BIND:-}" in ""|0.0.0.0|127.*) ;; *) rel=$WORLD_BIND;; esac
    web=$(( ${SCENSIM_WEB_PORT:-8080} + 2 ))
    if ss -ltn | awk '{print $4}' | grep -qE "[:.]$web$"; then echo "carla acb: $web is taken (another ego stack?)" >&2; exit 1; fi
    # LIDAR_CHANNELS (1-128; unset or 128 = the spec's 128): a lighter top lidar, for CARLA 1.0
    # at Low on the 8 GB GPU. acb_bridge gets a derived copy of the car's carla_sensors.yaml
    # (same spec_hash; points per second scale with the channels): demo/carla/lidar_variant.py.
    # CARLA_VERSION=1.0: the 1.0 body (VEHICLE_MODEL, default tesla_model3_carla_1_0) on the
    # spec's physics, which the world server applies and acb verifies (carla_physics names
    # generated/tesla_model3/carla_physics.yaml; a carla-10 build reads its _1.0 sibling); its
    # pedal maps and spec_hash from <model>_description; the sensors are the spec's (one set
    # for both bodies), the top lidar at 64 channels unless LIDAR_CHANNELS says otherwise
    # (1.0 at 20 Hz: 128 ch leaves no tick margin on this laptop, 64 ch ~22 ms).
    extra="carla_port:=${CARLA_PORT:-2000}"
    if [ "{{CARLA_VERSION}}" = 1.0 ]; then
        vm="{{VEHICLE_MODEL}}"
        d="{{SCENSIM_DIR}}/install/${vm}_description/share/${vm}_description/config"
        [ -f "$d/spec_hash.yaml" ] || { echo "carla acb: no ${vm}_description in {{SCENSIM_DIR}} (a scensim built with carla-10)" >&2; exit 1; }
        spec="{{SCENSIM_DIR}}/install/sim_vehicle_spec/share/sim_vehicle_spec/generated/tesla_model3"
        LIDAR_CHANNELS="${LIDAR_CHANNELS:-64}"
        extra="$extra vehicle_model:=$vm carla_physics:=$spec/carla_physics.yaml carla_physics_mode:=verify accel_map_path:=$d/accel_map.csv brake_map_path:=$d/brake_map.csv"
        [ "$LIDAR_CHANNELS" = 128 ] && extra="$extra vehicle_config:=$spec/carla_sensors.yaml"
    fi
    vcfg=""
    if [ -n "${LIDAR_CHANNELS:-}" ] && [ "${LIDAR_CHANNELS}" != 128 ]; then
        base="{{SCENSIM_DIR}}/src/sim_vehicle_spec/generated/tesla_model3/carla_sensors.yaml"
        vcfg="{{justfile_directory()}}/build/carla_sensors-{{CARLA_VERSION}}-lidar${LIDAR_CHANNELS}.yaml"
        mkdir -p "{{justfile_directory()}}/build"
        python3 "{{justfile_directory()}}/demo/carla/lidar_variant.py" "$base" "$LIDAR_CHANNELS" "$vcfg" | sed 's/^/carla acb: /' || exit 1
        vcfg="vehicle_config:=$vcfg"
    fi
    exec just carla _env "source /opt/ros/humble/setup.bash && source /opt/autoware/1.5.0/setup.bash >/dev/null 2>&1 && \
        source \"{{SCENSIM_DIR}}/install/setup.bash\" && \
        export RMW_IMPLEMENTATION=\$EGO_RMW_IMPLEMENTATION ROS_DOMAIN_ID=\$EGO_ROS_DOMAIN_ID && unset CYCLONEDDS_URI ROS_LOCALHOST_ONLY && \
        echo \"carla acb: \$RMW_IMPLEMENTATION, domain \$ROS_DOMAIN_ID, map $map\" && \
        exec play_launch launch --disable-diagnostics --web-addr 127.0.0.1:$web \
            --log-dir \"{{SCENSIM_DIR}}/play_log/ego\" \"$PWD/demo/carla/acb-laptop.launch.xml\" map_path:=\"$map\" \
            carla_host:=\"\$CARLA_HOST\" release_notify_endpoint:=tcp://$rel:$(( ${SSV2_PORT:-5555} + 1 )) \
            release_ack_endpoint:=tcp://$rel:$(( ${SSV2_PORT:-5555} + 2 )) $extra $vcfg {{args}}"

# The booth's chase view on VIEW_DISPLAY (default :1), full screen: a camera behind the hero
# with the visitor's HUD (the takeover state and countdown, the island's state with the
# board's LED colour, speed, control mode, pedals; demo/carla/booth_hud.py). No vehicle is
# spawned and no control is applied (demo/carla/chase_view.py says how). The HUD subscribes
# on the ego's domain (rmw_zenoh_cpp 10, through the laptop's router), so this runs in
# _env's environment plus the display. VIEW_WINDOWED=1: a 1280x720 window instead.
# The client venv: build/carla-view-venv, the system python3.10 (for apt's pygame) plus
# CARLA's own PythonAPI wheel. Arguments go to the script (--no-hud, --back 10, ...). two-host
view *args="":
    #!/usr/bin/env bash
    set -e
    v="{{justfile_directory()}}/build/carla-view-venv"; cdir="{{CARLA_DIR}}"
    # CARLA 1.0 needs its own client (a 0.9.16 client fails on a 1.0 server): its own venv
    [ "{{CARLA_VERSION}}" = 1.0 ] && v="$v-1.0" && cdir="{{CARLA10_DIR}}"
    if [ ! -x "$v/bin/python" ] || ! "$v/bin/python" -c 'import carla, pygame, numpy, zmq' 2>/dev/null; then
        whl=$(ls "$cdir"/PythonAPI/carla/dist/carla-{{CARLA_VERSION}}-cp310-*.whl 2>/dev/null | head -1)
        [ -n "$whl" ] || { echo "carla view: no CARLA {{CARLA_VERSION}} cp310 wheel under $cdir/PythonAPI/carla/dist" >&2; exit 1; }
        python3 -c 'import pygame, numpy, zmq' 2>/dev/null || { echo "carla view: needs python3-pygame, python3-numpy and python3-zmq (apt)" >&2; exit 1; }
        uv venv -q --system-site-packages -p /usr/bin/python3.10 "$v"
        uv pip install -q -p "$v" "$whl"
    fi
    fs="--fullscreen"; [ "${VIEW_WINDOWED:-0}" = 1 ] && fs=""
    rel=127.0.0.1; case "${WORLD_BIND:-}" in ""|0.0.0.0|127.*) ;; *) rel=$WORLD_BIND;; esac
    exec env -i HOME="$HOME" USER="$USER" TERM=dumb PATH=/usr/local/bin:/usr/bin:/bin:$HOME/.local/bin \
        DISPLAY="${VIEW_DISPLAY:-:1}" XAUTHORITY="${XAUTHORITY:-/run/user/$(id -u)/gdm/Xauthority}" \
        ZENOH_RUNTIME="(net: (worker_threads: 8))" \
        bash -c 'source /opt/ros/humble/setup.bash && source /opt/autoware/1.5.0/setup.bash >/dev/null 2>&1 && \
            export RMW_IMPLEMENTATION=rmw_zenoh_cpp ROS_DOMAIN_ID=10 && unset CYCLONEDDS_URI ROS_LOCALHOST_ONLY && \
            exec "$0" demo/carla/chase_view.py "$@"' "$v/bin/python" --host "${CARLA_HOST:-localhost}" --port "${CARLA_PORT:-2000}" \
        --release-notify "tcp://$rel:$(( ${SSV2_PORT:-5555} + 1 ))" $fs {{args}}

# Read-only probe beside an act: the hero's pose and speed from CARLA every second, and
# /clock gaps over 200 ms (zenoh, domain 10), as JSON lines with UTC wall stamps in
# build/probe/<UTC time>.jsonl (blocks; Ctrl-C ends it). No spawn, no control.
# Needs `import carla` in the system python3 (CARLA's cp310 wheel, pip --user); CARLA_VERSION=1.0:
# the 1.0 client in build/carla-view-venv-1.0 (`just carla view` makes it). two-host
probe *args="":
    #!/usr/bin/env bash
    py=python3
    if [ "{{CARLA_VERSION}}" = 1.0 ]; then
        py="{{justfile_directory()}}/build/carla-view-venv-1.0/bin/python"
        [ -x "$py" ] || { echo "carla probe: no CARLA 1.0 client venv: run just carla view once (CARLA_VERSION=1.0)" >&2; exit 1; }
    fi
    mkdir -p build/probe
    out="$PWD/build/probe/$(date -u +%Y%m%dT%H%M%SZ).jsonl"
    echo "carla probe: $out"
    exec just carla _env "source /opt/ros/humble/setup.bash && \
        export RMW_IMPLEMENTATION=\$EGO_RMW_IMPLEMENTATION ROS_DOMAIN_ID=\$EGO_ROS_DOMAIN_ID && \
        exec $py \"$PWD/demo/carla/hero_probe.py\" --out \"$out\" --host \"\$CARLA_HOST\" --port \"\$CARLA_PORT\" {{args}}"

# ---- C8: the proof cast ---------------------------------------------------------
# One act on the board (run-board.sh --sim carla, args as there: [options] a|b|encore
# <run-id>), the dashboard demo/carla/cast_dashboard.py on CAST_DISPLAY (:3, a
# 1920x1080 TurboVNC display of its own; demo/carla/cast.sh says how to start one),
# recorded with ffmpeg into CAST_DIR (default build/casts) with stills. C8
#
# Record one act with the cast dashboard (needs the :3 display). C8
cast *args:
    {{ISLAND}}/scripts/ienv.sh 'cd "{{justfile_directory()}}" && CAST_DISPLAY="{{env("CAST_DISPLAY", ":3")}}" CAST_DIR="{{env("CAST_DIR", "build/casts")}}" demo/carla/cast.sh {{args}}'

# Start the cast's display: TurboVNC :3, 1920x1080, no desktop (only the dashboard draws). C8
cast-display:
    #!/usr/bin/env bash
    d="${CAST_DISPLAY:-:3}"
    case "$d" in :1|:2|:9) echo "carla cast-display: $d is not ours" >&2; exit 2;; esac
    if [ -S "/tmp/.X11-unix/X${d#:}" ]; then echo "carla cast-display: $d is up"; exit 0; fi
    pid="$HOME/.vnc/$(hostname):${d#:}.pid"
    if [ -f "$pid" ] && ! kill -0 "$(cat "$pid")" 2>/dev/null; then echo "carla cast-display: removing the stale $pid"; rm -f "$pid"; fi
    x="${CAST_DIR:-build/casts}/xstartup-bare.sh"
    mkdir -p "$(dirname "$x")"
    printf '#!/bin/sh\n# bare display for the island cast: no desktop, no window manager\nexec sleep infinity\n' > "$x"; chmod +x "$x"
    /opt/TurboVNC/bin/vncserver "$d" -geometry 1920x1080 -xstartup "$x"
