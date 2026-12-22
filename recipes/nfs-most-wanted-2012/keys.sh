#!/bin/bash
# Presses keys in the running game, for tests with nobody at the keyboard.
# Start play.sh first, and set BMA_DESKTOP and BMA_SECONDS the same way here.
#
#   recipes/nfs-most-wanted-2012/keys.sh STEP...
#   recipes/nfs-most-wanted-2012/keys.sh focus:CgsGameWindowClass tap:ENTER
#   recipes/nfs-most-wanted-2012/keys.sh focus:CgsGameWindowClass down:A wait:10000 up:A
#
# Steps are described at the top of sendkeys.c. This returns at once; the keys
# play out inside Wine. What sendkeys prints ends up in sendkeys.out in the
# prefix's temp folder (%TEMP%).
set -euo pipefail

[ $# -gt 0 ] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
. "$(dirname "$0")/common.sh"
mkdir -p "$tools"
exe=$tools/sendkeys.exe
[ "$exe" -nt "$recipe/sendkeys.c" ] || "$cc" -O2 -Wall -mwindows -o "$exe" "$recipe/sendkeys.c" -luser32

# The helper has to join the game's desktop to reach its window.
WINEDEBUG=-all exec "$sandbox" --engine "$engine" --run-dir "$run" --read "$tools" -- \
  explorer "/desktop=$desktop_name,${BMA_DESKTOP:-1280x720}" "Z:$exe" "$@"
