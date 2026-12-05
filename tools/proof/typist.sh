#!/usr/bin/env bash
# typist.sh <fifo> <done>: a visible terminal for the proof video. Reads base64 command
# lines from <fifo>; types each one at a human pace after a prompt, runs it, and appends
# "<n> <rc>" to <done>. A command starting with '@' runs silently (window moves, clears).
fifo=$1; done=$2
cd "$HOME/2026-rtss-work-demo" 2>/dev/null || cd "$HOME"
: > "$done"
exec 3<>"$fifo"
n=0
prompt() { printf '\033[1;32m%s@%s\033[0m:\033[1;34m%s\033[0m$ ' "$USER" "$(hostname)" "${PWD/#$HOME/\~}"; }
clear; prompt
while read -r -u3 b64; do
  cmd=$(printf '%s' "$b64" | base64 -d)
  n=$((n + 1))
  if [ "${cmd:0:1}" = "@" ]; then
    eval "${cmd:1}"; echo "$n 0" >> "$done"; continue
  fi
  for ((i = 0; i < ${#cmd}; i++)); do printf '%s' "${cmd:i:1}"; sleep 0.03; done
  sleep 0.4; echo
  eval "$cmd"; rc=$?
  echo "$n $rc" >> "$done"
  prompt
done
