#!/usr/bin/env bash
# pitch_video.sh [out.mp4]: the RTSS@Work pitch as one video, to narrate over.
#
# The deck's pages (slides/build_pitch.py -> slides/pitch.pptx) held for their talk time, with the
# out-of-ODD proof run (act b, recorded 2026-12-04 into build/proof/1204-pitch3)
# after page 7: `just booth up` (already sped up), then act b with its dull
# parts sped up (a badge says how much) and the takeover window and the stop in
# real time. 1920x1080, 30 fps, no audio. Slide page durations: PAGES below.
# PITCH_SRC: another recording (compose2.py's intro2.fast.mp4 and b.side.mp4);
# PITCH_SEGS: its cut points, start:end:speed in b.side.mp4 seconds.
set -euo pipefail
REPO="$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)"; cd "$REPO"
SRC="${PITCH_SRC:-build/proof/1204-pitch3}"
OUT="${1:-build/proof/pitch/pitch.mp4}"
W=build/proof/pitch; mkdir -p "$W" "$(dirname "$OUT")"
FONT=/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf

# page:seconds (pages 1-3 before the video, 4 after); INTRO=1 adds `just booth up`
PAGES="1:8 2:35 3:40 4:40"
VIDEO_BEFORE=4
# act b in b.side.mp4 (seconds): the wait for the engagement, the drive to the
# ODD exit (the takeover request at 119.4 s), then the window, the comfortable
# stop and the standstill (134.7 s) in real time.
SEGS="${PITCH_SEGS:-0:128:1}"

python3 slides/build_pitch.py >/dev/null
(cd slides && soffice --headless --convert-to pdf pitch.pptx >/dev/null 2>&1)
pdftoppm -r 192 -png slides/pitch.pdf "$W/page"   # 1920 px wide: the slide is 10 in
enc=(-c:v libx264 -preset medium -crf 20 -pix_fmt yuv420p -r 30 -an)

: > "$W/list.txt"
for p in $PAGES; do
  n=${p%%:*}; d=${p##*:}
  if [ "$n" = "$VIDEO_BEFORE" ]; then  # the video goes before this page
    if [ -n "${INTRO:-}" ]; then
    ffmpeg -y -loglevel error -i "$SRC/intro2.fast.mp4" -vf \
      "scale=1920:-2,pad=1920:1080:0:(oh-ih)/2:color=0x101418,drawtext=fontfile=$FONT:text='just booth up  (sped up)':fontcolor=white:fontsize=34:x=40:y=40" \
      "${enc[@]}" "$W/v-up.mp4"
    echo "file 'v-up.mp4'" >> "$W/list.txt"
    fi
    i=0
    for s in $SEGS; do
      a=${s%%:*}; r=${s#*:}; b=${r%%:*}; k=${r##*:}
      lbl="act b  -  real time"; [ "$k" != 1 ] && lbl="act b  -  ${k}x speed"
      ffmpeg -y -loglevel error -ss "$a" -to "$b" -i "$SRC/b.side.mp4" -vf \
        "setpts=PTS/$k,scale=1920:-2,pad=1920:1080:0:(oh-ih)/2:color=0x101418,drawtext=fontfile=$FONT:text='$lbl':fontcolor=white:fontsize=34:x=40:y=40,fps=30" \
        "${enc[@]}" "$W/v-b$i.mp4"
      echo "file 'v-b$i.mp4'" >> "$W/list.txt"; i=$((i + 1))
    done
  fi
  ffmpeg -y -loglevel error -loop 1 -t "$d" -i "$W/page-$n.png" \
    -vf "scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:color=white" \
    "${enc[@]}" "$W/p$n.mp4"
  echo "file 'p$n.mp4'" >> "$W/list.txt"
done
ffmpeg -y -loglevel error -f concat -safe 0 -i "$W/list.txt" -c copy "$OUT"
printf 'pitch_video: %s, %.1f s\n' "$OUT" "$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT")"
