#!/bin/bash
# Starts Need for Speed: Most Wanted (2012) inside the sandbox, after install.sh.
# Stops every Wine process when the game closes or you press Ctrl-C.
#
#   recipes/nfs-most-wanted-2012/play.sh [GAME ARGUMENTS...]
#
# Keys: any key at the title screen, then A accelerate, Z brake and reverse,
# arrow keys steer, Esc for the menu.
#
# Settings, all optional:
#   BMA_DESKTOP=1280x720  the game runs in a Wine desktop window of this size,
#                         so it can't take over the screen or change its mode.
#                         "off" lets the game make its own window (not tested).
#   BMA_AUDIO=off         no sound at all: Wine's CoreAudio driver isn't loaded
#   BMA_SECONDS=60        stop the game after this many seconds (for tests: the
#                         window is then called TEST-do-not-play)
#   BMA_HUD=1             show Metal's frame rate overlay
#   WINEDEBUG=...         Wine debug channels (default: errors only)
#   BMA_DLLOVERRIDES=...  extra WINEDLLOVERRIDES entries
#
# Logs, under $BMA_CACHE/games/nfs-most-wanted-2012: logs/wine.log, and DXMT's
# run/logs/NFS13_d3d11.log.
set -euo pipefail

[ "${BMA_AUDIO:-on}" != off ] || BMA_DLLOVERRIDES="winecoreaudio.drv=d${BMA_DLLOVERRIDES:+;$BMA_DLLOVERRIDES}"
. "$(dirname "$0")/common.sh"
[ -f "$game/NFS13.exe" ] || { echo "play.sh: the game isn't installed; run install.sh first" >&2; exit 66; }
ensure_prefix
trap stop_wine EXIT
trap 'exit 130' INT TERM

export WINEDEBUG=${WINEDEBUG:-fixme-all}
export DXMT_LOG_PATH=$dxmt_logs DXMT_LOG_LEVEL=${DXMT_LOG_LEVEL:-info}
[ "${BMA_HUD:-0}" != 1 ] || export MTL_HUD_ENABLED=1

desktop=${BMA_DESKTOP:-1280x720}
if [ "$desktop" = off ]; then
  cmd=("$game_dir_win\\NFS13.exe")
else
  cmd=(explorer "/desktop=$desktop_name,$desktop" "$game_dir_win\\NFS13.exe")
fi
# Wine's server opens files for every program in the prefix, and it runs in this
# sandbox. Without read access to the tools here, keys.sh couldn't start its helper.
mkdir -p "$tools"
launch=("$sandbox" --engine "$engine" --run-dir "$run" --read "$tools" -- "${cmd[@]}" "$@")
# macOS has no timeout command, so let perl's alarm stop a timed run.
[ -z "${BMA_SECONDS:-}" ] || launch=(perl -e 'alarm shift; exec @ARGV' "$BMA_SECONDS" "${launch[@]}")

# The game looks for its data in the working directory.
cd "$game"
status=0
"${launch[@]}" >"$logs/wine.log" 2>&1 || status=$?
# 142 is the alarm ending a timed run.
[ "$status" -eq 0 ] || [ "$status" -eq 142 ] || echo "play.sh: the game ended with status $status; see $logs/wine.log" >&2
exit "$status"
