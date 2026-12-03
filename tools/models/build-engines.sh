#!/usr/bin/env bash
# Build Autoware's TensorRT engines ahead of time, one model at a time, with the node's
# own build_only:=true launch (the node compiles the .engine next to the .onnx it reads,
# then exits). A booth may share the machine, so the builds are low priority, on their own
# DDS domain, and pause on request.
#
#   build-engines.sh <1.5.0|2.1.0> [model ...]   build (default: every model, see --list)
#   build-engines.sh <version> --list            models known for that version
#   build-engines.sh <version> --summary         table of what was built
#   build-engines.sh <version> --stage DIR       copy engines to DIR as <model>__<file>.engine,
#                                                write SHA256SUMS and MANIFEST (release assets)
#
# Environment:
#   AUTOWARE_DATA     data_path (default: 1.5.0 ~/autoware_data, 2.x ~/autoware_data/ml_models,
#                     the dirs autoware-download-models fills)
#   FORCE=1           build even when the engines are newer than their onnx (a no-op re-run:
#                     the node just loads the engine; useful to check it loads)
#   WAIT_DOWNLOAD=N   wait up to N s for `autoware-download-models --verify` to pass (default 0)
#   BUILD_TIMEOUT=S   kill a build after S s of unpaused time (default 14400)
#
# Pause protocol: while build/engines.pause exists the running build's process group is
# SIGSTOPped (SIGCONT once removed) and no new build starts; checked every 2 s.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PAUSE_FILE="$REPO/build/engines.pause"
V="${1:-}"; shift || true
case "$V" in 1.5.0|2.1.0) ;; *) echo "usage: $0 <1.5.0|2.1.0> [model ...|--list|--summary|--stage DIR]" >&2; exit 2;; esac
PREFIX=/opt/autoware/$V
if [ "$V" = 1.5.0 ]; then DEF_DATA="$HOME/autoware_data"; else DEF_DATA="$HOME/autoware_data/ml_models"; fi
D="${AUTOWARE_DATA:-$DEF_DATA}"
OUT="$REPO/build/engines/$V"; mkdir -p "$OUT"
BUILD_TIMEOUT="${BUILD_TIMEOUT:-14400}"

# ---- the models ---------------------------------------------------------------------------
# spec <model>: sets DL (autoware-download-models name), DIR (dir under data_path holding the
# onnx and the engines it writes), ONNX (onnx files, relative to data_path), LAUNCH (pkg file),
# ARGS, VARIANT, PREC (precision as configured). Returns 1 for a model this version lacks.
# Order of MODELS: lidar_centerpoint first (the demo's first perception feature), then the
# rest of the lidar models, then camera / traffic light, then planning-side models.
if [ "$V" = 1.5.0 ]; then
  MODELS=(lidar_centerpoint lidar_centerpoint_tiny lidar_transfusion lidar_apollo_instance_segmentation
          lidar_frnet ptv3 bevfusion_lidar pointpainting
          traffic_light_fine_detector traffic_light_classifier_car traffic_light_classifier_ped
          yolox_traffic_light_detector yolox_tiny yolox_s_plus_opt
          calibration_status_classifier simpl_prediction)
else
  MODELS=(lidar_centerpoint lidar_centerpoint_tiny lidar_centerpoint_sigma lidar_centerpoint_short_range
          lidar_transfusion lidar_apollo_instance_segmentation lidar_frnet ptv3 bevfusion_lidar pointpainting
          traffic_light_fine_detector traffic_light_classifier_car traffic_light_classifier_ped
          yolox_traffic_light_detector yolox_tiny yolox_s_plus_opt camera_streampetr
          calibration_status_classifier simpl_prediction diffusion_planner)
fi

spec() {
  DL=""; DIR=""; ONNX=(); LAUNCH=""; ARGS=("data_path:=$D"); VARIANT=default; PREC=""
  SETTLE=""  # log regex a node that ignores build_only prints once it runs on its built engine
  local m="$1"
  case "$V:$m" in
    1.5.0:lidar_centerpoint|1.5.0:lidar_centerpoint_tiny)
      local n=centerpoint; [ "$m" = lidar_centerpoint_tiny ] && n=centerpoint_tiny
      DL=lidar_centerpoint; DIR=lidar_centerpoint; VARIANT=$n; PREC=fp16
      ONNX=(lidar_centerpoint/pts_voxel_encoder_$n.onnx lidar_centerpoint/pts_backbone_neck_head_$n.onnx)
      LAUNCH="autoware_lidar_centerpoint lidar_centerpoint.launch.xml"; ARGS+=("model_name:=$n");;
    2.1.0:lidar_centerpoint*)
      local n=${m#lidar_centerpoint}; n=${n#_}; [ -z "$n" ] && n=base
      DL=lidar_centerpoint; DIR=lidar_centerpoint/$n; VARIANT=$n; PREC=fp16
      ONNX=($DIR/pts_voxel_encoder.onnx $DIR/pts_backbone_neck_head.onnx)
      LAUNCH="autoware_lidar_centerpoint lidar_centerpoint.launch.xml"; ARGS+=("model_path:=$D/$DIR")
      if [ "$n" = short_range ]; then ARGS+=("node_name:=lidar_short_range_centerpoint"); fi;;
    *:lidar_transfusion)
      DL=$m; DIR=$m; ONNX=($DIR/transfusion.onnx); PREC=fp16
      LAUNCH="autoware_lidar_transfusion lidar_transfusion.launch.xml";;
    *:lidar_apollo_instance_segmentation)
      DL=$m; DIR=$m; ONNX=($DIR/vls-128.onnx); VARIANT=model_128; PREC=fp32
      LAUNCH="autoware_lidar_apollo_instance_segmentation lidar_apollo_instance_segmentation.launch.xml";;
    1.5.0:lidar_frnet)
      DL=$m; DIR=$m; ONNX=($DIR/frnet.onnx); PREC=fp16
      LAUNCH="autoware_lidar_frnet lidar_frnet.launch.xml";;
    2.1.0:lidar_frnet)
      DL=$m; DIR=$m; ONNX=($DIR/frnet_ot128.onnx); VARIANT=ot128; PREC=fp16
      LAUNCH="autoware_lidar_frnet lidar_frnet.launch.xml";;
    1.5.0:ptv3)
      DL=$m; DIR=$m; ONNX=($DIR/ptv3.onnx); PREC=fp16
      LAUNCH="autoware_ptv3 ptv3.launch.xml";;
    2.1.0:ptv3)
      DL=$m; DIR=$m; ONNX=($DIR/ptv3_encoder.onnx $DIR/ptv3_det3d_head.onnx); PREC=fp16
      LAUNCH="autoware_ptv3 ptv3.launch.xml";;
    *:bevfusion_lidar)
      DL=bevfusion; DIR=bevfusion; ONNX=($DIR/bevfusion_lidar.onnx); VARIANT=bevfusion_lidar; PREC=fp16
      LAUNCH="autoware_bevfusion bevfusion.launch.xml"; ARGS+=("model_name:=bevfusion_lidar");;
    *:pointpainting)
      DL=image_projection_based_fusion; DIR=$DL; PREC=fp16
      ONNX=($DIR/pts_voxel_encoder_pointpainting.onnx $DIR/pts_backbone_neck_head_pointpainting.onnx)
      LAUNCH="autoware_image_projection_based_fusion pointpainting_fusion.launch.xml";;
    *:traffic_light_fine_detector)
      DL=$m; DIR=$m; ONNX=($DIR/tlr_car_ped_yolox_s_batch_6.onnx); VARIANT=batch_6; PREC=fp16
      LAUNCH="autoware_traffic_light_fine_detector traffic_light_fine_detector.launch.xml";;
    *:traffic_light_classifier_car)
      DL=traffic_light_classifier; DIR=$DL; ONNX=($DIR/traffic_light_classifier_mobilenetv2_batch_6.onnx)
      VARIANT=mobilenetv2_batch_6; PREC=fp16
      LAUNCH="autoware_traffic_light_classifier car_traffic_light_classifier.launch.xml";;
    *:traffic_light_classifier_ped)
      DL=traffic_light_classifier; DIR=$DL; ONNX=($DIR/ped_traffic_light_classifier_mobilenetv2_batch_6.onnx)
      VARIANT=mobilenetv2_batch_6; PREC=fp16
      LAUNCH="autoware_traffic_light_classifier pedestrian_traffic_light_classifier.launch.xml";;
    *:yolox_traffic_light_detector)
      DL=tensorrt_yolox; DIR=$DL; ONNX=($DIR/yolox_s_car_ped_tl_detector_960_960_batch_1.onnx); PREC=fp16
      LAUNCH="autoware_tensorrt_yolox yolox_traffic_light_detector.launch.xml";;
    *:yolox_tiny)
      DL=tensorrt_yolox; DIR=$DL; ONNX=($DIR/yolox-tiny.onnx); PREC=fp16
      LAUNCH="autoware_tensorrt_yolox yolox_tiny.launch.xml";;
    *:yolox_s_plus_opt)
      DL=tensorrt_yolox; DIR=$DL; ONNX=($DIR/yolox-sPlus-opt-pseudoV2-T4-960x960-T4-seg16cls.onnx); PREC=int8
      LAUNCH="autoware_tensorrt_yolox yolox_s_plus_opt.launch.xml";;
    2.1.0:camera_streampetr)
      DL=$m; DIR=$m; PREC=fp16
      ONNX=($DIR/simplify_extract_img_feat.onnx $DIR/simplify_position_embedding.onnx $DIR/simplify_pts_head_memory.onnx)
      LAUNCH="autoware_camera_streampetr streampetr.launch.xml"; ARGS=("model_path:=$D/$DIR");;
    *:calibration_status_classifier)
      DL=$m; DIR=$m; ONNX=($DIR/calibration_status_classifier.onnx); PREC=fp16
      LAUNCH="autoware_calibration_status_classifier calibration_status_classifier.launch.xml"
      SETTLE='No message received on topic';;  # no build_only: it builds, then waits for cameras
    *:simpl_prediction)
      DL=$m; DIR=$m; ONNX=($DIR/simpl.onnx); PREC=fp32
      LAUNCH="autoware_simpl_prediction simpl.launch.xml";;
    2.1.0:diffusion_planner)
      # its param yaml reads $(var data_path)/diffusion_planner/v5.0: data_path is the root here
      DL=$m; DIR=$m/v5.0; VARIANT=v5.0; PREC=fp32
      ONNX=($DIR/diffusion_planner_encoder.onnx $DIR/diffusion_planner_decoder.onnx $DIR/diffusion_planner_turn_indicator.onnx)
      LAUNCH="autoware_diffusion_planner diffusion_planner.launch.xml";;
    *) return 1;;
  esac
  return 0
}

# stopping this script stops the build it runs (that has its own process group)
CHILD=""
on_signal() { [ -n "$CHILD" ] && { kill -CONT -- -"$CHILD"; kill -INT -- -"$CHILD"; sleep 3; kill -KILL -- -"$CHILD"; } 2>/dev/null; exit 130; }
trap on_signal INT TERM HUP

ts() { date '+%F %T'; }
say() { echo "[$(ts)] $*"; }

wait_unpaused() { while [ -e "$PAUSE_FILE" ]; do sleep 2; done; }

verify_download() {
  local waited=0 lim="${WAIT_DOWNLOAD:-0}"
  while :; do
    "$PREFIX/bin/autoware-download-models" --verify --only "$DL" --dir "$D" >/dev/null 2>&1 && return 0
    [ "$waited" -ge "$lim" ] && return 1
    sleep 60; waited=$((waited + 60))
  done
}

up_to_date() {  # engines recorded for $m exist and are newer than every onnx
  local res="$OUT/$1.result" e o n=0
  [ -f "$res" ] || return 1
  grep -q '^status=ok' "$res" || return 1
  while read -r e; do
    [ -f "$e" ] || return 1; n=$((n + 1))
    for o in "${ONNX[@]}"; do [ "$e" -nt "$D/$o" ] || return 1; done
  done < <(sed -n 's/^engine=//p' "$res")
  [ "$n" -gt 0 ]
}

build_one() {
  local m="$1" log="$OUT/$1.log"
  [ -n "${FORCE:-}" ] && [ -f "$OUT/$1.result" ] && log="$OUT/$1.check.log"  # keep the build log
  if ! spec "$m"; then say "$m: not a $V model (--list)"; return 1; fi
  if [ -z "${FORCE:-}" ] && up_to_date "$m"; then say "$m: up to date, skipped"; return 0; fi
  if ! verify_download; then
    say "$m: autoware-download-models --verify --only $DL --dir $D fails; not built"
    printf 'status=fail\nreason=download not verified\n' > "$OUT/$m.result"; return 1
  fi
  wait_unpaused
  local marker="$OUT/.$m.start"; touch "$marker"; sleep 1
  local t0; t0=$(date +%s)
  {
    echo "=== $m  Autoware $V  start $(ts)"
    echo "=== ros2 launch $LAUNCH build_only:=true ${ARGS[*]}"
  } > "$log"
  say "$m: building (log $log)"
  # own session -> own process group, so the pause can stop all of it at once
  setsid nice -n 19 bash -c '
    source /opt/ros/humble/setup.bash >/dev/null 2>&1
    source "$0/setup.bash" >/dev/null 2>&1
    export ROS_DOMAIN_ID=90 RMW_IMPLEMENTATION=rmw_cyclonedds_cpp ROS_LOCALHOST_ONLY=1
    unset CYCLONEDDS_URI ZENOH_CONFIG_OVERRIDE ZENOH_ROUTER_CONFIG_URI ZENOH_SESSION_CONFIG_URI
    shift; exec ros2 launch "$@"' "$PREFIX" _ $LAUNCH build_only:=true "${ARGS[@]}" >> "$log" 2>&1 &
  local pid=$! paused=0 active=0 settled=0 last; last=$(date +%s)
  CHILD=$pid
  while kill -0 "$pid" 2>/dev/null; do
    sleep 2
    local now; now=$(date +%s)
    if [ -e "$PAUSE_FILE" ]; then
      if [ $paused = 0 ]; then kill -STOP -- -"$pid" 2>/dev/null; paused=1; echo "=== paused $(ts)" >> "$log"; say "$m: paused"; fi
    else
      if [ $paused = 1 ]; then kill -CONT -- -"$pid" 2>/dev/null; paused=0; echo "=== resumed $(ts)" >> "$log"; say "$m: resumed"; fi
      active=$((active + now - last))
    fi
    last=$now
    # build_only nodes exit after the build; a launch with helper nodes (decompressor)
    # would keep running, so end the launch once any of its processes has finished.
    if [ $paused = 0 ] && grep -qE 'process has (finished cleanly|died)' "$log"; then
      sleep 3; kill -INT -- -"$pid" 2>/dev/null; sleep 5; kill -KILL -- -"$pid" 2>/dev/null; break
    fi
    # a node without build_only keeps running on the engine it built: stop it once it says so
    if [ $paused = 0 ] && [ -n "$SETTLE" ] && grep -qE "$SETTLE" "$log" &&
       [ -n "$(find "$D/$DIR" -name '*.engine' -newer "$marker" 2>/dev/null)" ]; then
      echo "=== settled: the engine is built and the node runs on it; stopped $(ts)" >> "$log"
      settled=1; kill -INT -- -"$pid" 2>/dev/null; sleep 5; kill -KILL -- -"$pid" 2>/dev/null; break
    fi
    if [ $active -ge "$BUILD_TIMEOUT" ]; then
      echo "=== timeout after ${active}s unpaused" >> "$log"; kill -KILL -- -"$pid" 2>/dev/null; break
    fi
  done
  wait "$pid" 2>/dev/null
  local t1; t1=$(date +%s); local dur=$((t1 - t0))
  local engines=() e
  while IFS= read -r e; do engines+=("$e"); done < <(find "$D/$DIR" -name '*.engine' -newer "$marker" 2>/dev/null | sort)
  if [ ${#engines[@]} = 0 ] && [ -n "${FORCE:-}" ] && [ -f "$OUT/$m.result" ]; then
    while IFS= read -r e; do [ -f "$e" ] && engines+=("$e"); done < <(sed -n 's/^engine=//p' "$OUT/$m.result")
  fi
  local status=ok
  [ $settled = 0 ] && grep -qE 'process has died|timeout after' "$log" && status=fail
  [ ${#engines[@]} = 0 ] && status=fail
  {
    echo "=== end $(ts)  duration ${dur}s (wall, incl. pauses)  status $status"
    for e in "${engines[@]}"; do echo "=== engine $e $(stat -c %s "$e") bytes"; done
  } >> "$log"
  if [ "$status" = ok ] && [ -n "${FORCE:-}" ] && [ -f "$OUT/$m.result" ]; then
    say "$m: re-run ok in ${dur}s (kept the first build's record)"; rm -f "$marker"; return 0
  fi
  {
    echo "status=$status"; echo "start=$t0"; echo "end=$t1"; echo "duration=$dur"
    echo "variant=$VARIANT"; echo "precision=$PREC"; echo "launch=$LAUNCH ${ARGS[*]}"
    for o in "${ONNX[@]}"; do echo "onnx=$D/$o"; done
    for e in "${engines[@]}"; do echo "engine=$e"; done
    [ "$status" = fail ] && echo "error=$(grep -m1 -E '\[(ERROR|FATAL)\]|ERROR|terminate called|what\(\)' "$log" | cut -c1-300)"
  } > "$OUT/$m.result"
  rm -f "$marker"
  say "$m: $status in ${dur}s, ${#engines[@]} engine(s)"
  [ "$status" = ok ]
}

summary() {
  printf '%-36s %-6s %8s  %s\n' model status dur_s "engine (size)"
  local m
  for m in "${MODELS[@]}"; do
    local r="$OUT/$m.result"
    if [ ! -f "$r" ]; then printf '%-36s %-6s\n' "$m" "-"; continue; fi
    local st du; st=$(sed -n 's/^status=//p' "$r"); du=$(sed -n 's/^duration=//p' "$r")
    local es; es=$(sed -n 's/^engine=//p' "$r")
    if [ -z "$es" ]; then printf '%-36s %-6s %8s  %s\n' "$m" "$st" "$du" "$(sed -n 's/^error=//p' "$r" | cut -c1-120)"; continue; fi
    local first=1 e
    while read -r e; do
      local sz; sz=$(stat -c %s "$e" 2>/dev/null | numfmt --to=iec 2>/dev/null || echo missing)
      if [ $first = 1 ]; then printf '%-36s %-6s %8s  %s (%s)\n' "$m" "$st" "$du" "$e" "$sz"; first=0
      else printf '%-36s %-6s %8s  %s (%s)\n' "" "" "" "$e" "$sz"; fi
    done <<< "$es"
  done
}

stage() {
  local dst="$1"; mkdir -p "$dst"; rm -f "$dst"/*.engine "$dst/SHA256SUMS" "$dst/MANIFEST"
  local trt cuda l4t
  trt=$(dpkg-query -W -f='${Version}' libnvinfer10 2>/dev/null)
  cuda=$(dpkg-query -W -f='${Version}' cuda-runtime-12-6 2>/dev/null || nvcc --version 2>/dev/null | tail -1)
  l4t=$(head -1 /etc/nv_tegra_release | sed 's/^# //')
  {
    echo "# Autoware $V TensorRT engines, built with tools/models/build-engines.sh"
    echo "# host: $(tr -d '\0' < /proc/device-tree/model 2>/dev/null), $(uname -r)"
    echo "# L4T: $l4t"
    echo "# TensorRT (libnvinfer10): $trt   CUDA runtime: $cuda"
    echo "# engines only load on this exact TensorRT version and GPU (Orin, sm_87)"
    echo "# data_path: $( [ "$V" = 1.5.0 ] && echo '~/autoware_data' || echo '~/autoware_data/ml_models') ; asset = <model>__<path under data_path, / -> __>"
    printf '# %s\n' "model	variant	precision	asset	data_path_relative	engine_sha256	bytes	onnx	onnx_sha256	build_s	built"
  } > "$dst/MANIFEST"
  local m e o
  for m in "${MODELS[@]}"; do
    local r="$OUT/$m.result"; [ -f "$r" ] && grep -q '^status=ok' "$r" || continue
    local var prec du end; var=$(sed -n 's/^variant=//p' "$r"); prec=$(sed -n 's/^precision=//p' "$r")
    du=$(sed -n 's/^duration=//p' "$r"); end=$(date -d @"$(sed -n 's/^end=//p' "$r")" '+%FT%T%z')
    while read -r e; do
      [ -f "$e" ] || continue
      local rel=${e#"$D/"} a; a="${m}__$(basename "$e")"
      [ -e "$dst/$a" ] && a="${m}__${rel//\//__}"
      cp -p "$e" "$dst/$a"
      local es; es=$(sha256sum "$e" | cut -d' ' -f1)
      # the onnx this engine came from: same stem, else the model's onnx list
      local on="" osum=""
      for o in $(sed -n 's/^onnx=//p' "$r"); do
        local st; st=$(basename "$o" .onnx)
        case "$(basename "$e")" in "$st".*|"$st"_*) on=$o;; esac
      done
      [ -z "$on" ] && on=$(sed -n 's/^onnx=//p' "$r" | paste -sd,)
      for o in ${on//,/ }; do osum+="${osum:+,}$(sha256sum "$(readlink -f "$o")" | cut -d' ' -f1)"; done
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$m" "$var" "$prec" "$a" "$rel" "$es" \
        "$(stat -c %s "$e")" "${on//$D\//}" "$osum" "$du" "$end" >> "$dst/MANIFEST"
    done < <(sed -n 's/^engine=//p' "$r")
  done
  (cd "$dst" && sha256sum -- *.engine MANIFEST > SHA256SUMS)
  echo "staged in $dst:"; ls -la "$dst"
}

case "${1:-}" in
  --list) for m in "${MODELS[@]}"; do spec "$m"; echo "$m  [$VARIANT $PREC]  $LAUNCH ${ARGS[*]}"; done; exit 0;;
  --summary) summary; exit 0;;
  --stage) stage "${2:?--stage DIR}"; exit 0;;
esac

[ $# -gt 0 ] && SEL=("$@") || SEL=("${MODELS[@]}")
say "Autoware $V engines, data_path $D, models: ${SEL[*]}"
rc=0
for m in "${SEL[@]}"; do build_one "$m" || rc=1; done
summary
exit $rc
