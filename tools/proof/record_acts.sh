#!/usr/bin/env bash
# record_acts.sh <outdir>: the L4 proof video's two acts, S1 (the main computer lost) and S3b
# (the planner stuck), each on a fresh booth. Visible terminals type and run the real
# commands; an Orin pane follows the fault injector's log; a laptop pane shows the
# vehicle-side command gate. The board's LED is read over SWD after each act. Records
# both :1 displays per act for compose3.py.
set -u
out=$1; mkdir -p "$out"
S="$(dirname "$(readlink -f "$0")")"   # the helpers beside this script
R=/home/jetson/2026-rtss-work-demo
L=user@192.168.71.1
cd "$R"
XT=(xterm -fa 'DejaVu Sans Mono' -bg '#0f1419' -fg '#e6e6e6' -xrm 'XTerm*allowWindowOps: true' -xrm 'XTerm*scrollTtyOutput: false')

# ---- recording (as proof_run.sh)
rec_start() {
  date +%s.%N > "$out/$1.orin.t0"
  nice -n 10 ffmpeg -y -nostdin -loglevel error -f x11grab -framerate 15 -video_size 1920x1200 -i :1 \
    -c:v libx264 -preset ultrafast -crf 26 -pix_fmt yuv420p "$out/$1.orin.mp4" &
  echo $! > "$out/$1.orin.pid"
  ssh $L "mkdir -p ~/proof && date +%s.%N > ~/proof/$1.laptop.t0 && \
    (DISPLAY=:1 nohup ffmpeg -y -nostdin -loglevel error -f x11grab -framerate 30 -video_size 1920x1080 -i :1 \
      -c:v h264_nvenc -preset p4 -b:v 8M -pix_fmt yuv420p ~/proof/$1.laptop.mp4 >/dev/null 2>&1 & echo \$! > ~/proof/$1.laptop.pid)"
}
rec_stop() {
  kill -INT "$(cat "$out/$1.orin.pid")"; ssh $L "kill -INT \$(cat ~/proof/$1.laptop.pid)"
  sleep 4
  scp -q "$L:proof/$1.laptop.mp4" "$L:proof/$1.laptop.t0" "$out/"
}

# ---- terminals
o_fifo=$S/o.fifo; o_done=$S/o.done; d_fifo=$S/d.fifo; d_done=$S/d.done
term_orin() {  # $1 title $2 fifo $3 done $4 font size
  rm -f "$2"; mkfifo "$2"
  DISPLAY=:1 "${XT[@]}" -fs "$4" -T "$1" -e bash "$S/typist.sh" "$2" "$3" >/dev/null 2>&1 &
  for _ in $(seq 20); do DISPLAY=:1 wmctrl -l | grep -q " $1\$" && break; sleep 0.5; done
  DISPLAY=:1 wmctrl -r "$1" -b add,above
}
place() { DISPLAY=:1 wmctrl -r "$1" -b remove,fullscreen; DISPLAY=:1 wmctrl -r "$1" -b remove,maximized_vert,maximized_horz; DISPLAY=:1 wmctrl -r "$1" -e "0,$2,$3,$4,$5"; }
send() {  # $1 fifo $2 done $3 cmd ; waits until it ran
  local n; n=$(wc -l < "$2")
  printf '%s\n' "$(printf '%s' "$3" | base64 -w0)" > "$1"
  until [ "$(wc -l < "$2")" -gt "$n" ]; do sleep 0.3; done
}
o() { send "$o_fifo" "$o_done" "$1"; sleep 1.2; }
drv() { send "$d_fifo" "$d_done" "$1"; }
term_laptop() {
  scp -q "$S/typist.sh" $L:proof/typist.sh
  ssh $L 'rm -f ~/proof/l.fifo; mkfifo ~/proof/l.fifo; cd ~/2026-rtss-work-demo; DISPLAY=:1 nohup xterm -fa "DejaVu Sans Mono" -fs 13 -bg "#0f1419" -fg "#e6e6e6" -xrm "XTerm*allowWindowOps: true" -geometry 110x34+260+90 -T rtss-laptop -e bash ~/proof/typist.sh ~/proof/l.fifo ~/proof/l.done >/dev/null 2>&1 &'
  sleep 3
}
l() {  # laptop: send and wait
  local n; n=$(ssh $L 'wc -l < ~/proof/l.done')
  ssh $L "printf '%s\n' $(printf '%s' "$1" | base64 -w0) > ~/proof/l.fifo"
  until [ "$(ssh $L 'wc -l < ~/proof/l.done')" -gt "$n" ]; do sleep 0.5; done; sleep 1.2
}

# ---- the run: each act by its one command, from the state the previous one left
ACTS=${ACTS:-odd-exit hpc-cutoff planner-hang}
pkill -u "$USER" -f 'proof/typist.sh'; ssh $L 'pkill -f "[p]roof/typist.sh"; pkill -f "[p]roof/lstatus"; pkill -f "[a]pport-gtk"; true'
pkill -u "$USER" -f '[a]pport-gtk'
sleep 1
ssh $L 'mkdir -p ~/proof; rm -f ~/proof/*.mp4 ~/proof/*.t0'
rm -f "$o_done" "$d_done"; : > "$o_done"; : > "$d_done"
term_orin rtss-orin "$o_fifo" "$o_done" 11; place rtss-orin 1488 330 432 690
term_orin rtss-side "$d_fifo" "$d_done" 11; place rtss-side 1488 1035 432 150
term_laptop
l "@clear; printf '\\033[3;700;868t\\033[8;7;48t'"
scp -q "$S/lstatus3.sh" "$S/above.py" $L:proof/; l "@bash ~/proof/lstatus3.sh &"
ssh $L 'DISPLAY=:1 python3 ~/proof/above.py rtss-laptop'
o "@export DEMO_HOLD=0"
for tag in $ACTS; do
  echo "== $tag $(date +%T)"
  o "@clear; export DEMO_CUES=$out/$tag.cues; rm -f $out/$tag.cues"
  if [ "$tag" = odd-exit ]; then
    drv "@clear; printf '\\033[1;33m# the driver at the wheel: nobody answers\\033[0m\\n'"
  else
    drv "@clear; printf '\\033[1;33m# the fault injector (rtss-act)\\033[0m\\n'"
    send "$d_fifo" "$d_done" "tail -n0 -F build/booth/act.log 2>/dev/null | cut -d' ' -f2,4- | cut -c1-60" &
  fi
  sleep 2
  rec_start "$tag"
  o "just booth $tag"
  sleep 3
  o "(cd third-party/safety-island && .venv-board/bin/python tools/board/led_readout.py --elf build-board-booth/zephyr/zephyr.elf)   # the board's LED, read over SWD"
  sleep 3
  rec_stop "$tag"
  pkill -u "$USER" -f 'tail -n0 -F build/booth/act.log'; sleep 1
  cp -r "$(ls -td build/demo/*-$tag | head -1)" "$out/$tag.evidence"
done
o "@clear"
echo PROOF-DONE
