#!/bin/bash
# Checks that a game in a Wine desktop gets a Mac window of any size, with the
# picture scaled and the pointer in the right place, and that Windows doesn't
# notice. About two minutes, with a window on the screen all the time.
#
#   tools/test-turn engine/window-test/scale-test.sh ENGINE_DIR
#
# It works with the display off, because it asks the views where they are
# instead of looking at the screen. With the display on it also checks colours
# on the screen. What it can't do is listed in engine/README.md.
set -uo pipefail

[ $# -eq 1 ] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
here=$(cd "$(dirname "$0")" && pwd -P)
engine=$1
out=$(mktemp -t scale-test)
trap 'rm -f "$out"' EXIT

# The steps, in the order the pretend person takes them. A right click makes
# the game hold the pointer, and the next one makes it let go.
steps="wait 3; dump start; shot start
  resize 1600 1000; wait 0.5; dump taller; shot taller
  click 0.25 0.25; click 0.5 0.02
  rightclick 0.5 0.5; wait 1; dump held
  drag 0.5 0.5 0.9 0.5
  resize 1900 900; wait 0.5; dump held-and-wider
  rightclick 0.5 0.5; wait 1; dump released
  wheel 0.5 0.5
  resize 800 800; wait 0.5; dump smaller; click 0.75 0.5
  resize 1900 900; wait 0.5; dump wider; shot wider; drag 0.25 0.25 0.75 0.75"
steps=$(echo "$steps" | tr '\n' ';')

failed=0
for run in "gdi 1280 720" "d3d9 1024 768" "d3d11 1280 720"; do
  set -- $run
  echo "== $1 in a Wine desktop of $2x$3"
  "$here/scale-run.sh" "$engine" "$1" "$2x$3" 24 "$steps" > "$out" 2>&1
  [ -z "${KEEP_OUTPUT:-}" ] || cp "$out" "$KEEP_OUTPUT.$1"
  "$here/scale-check.py" "$out" "$1" "$2" "$3" || failed=1
done

echo "== the next start"
# The window comes back where it was left.
AGAIN="wait 3; dump back" "$here/scale-run.sh" "$engine" gdi 1280x720 7 \
  "wait 3; resize 900 600; place 140 90; wait 1; dump left" > "$out" 2>&1
[ -z "${KEEP_OUTPUT:-}" ] || cp "$out" "$KEEP_OUTPUT.again"
"$here/scale-check.py" "$out" gdi again || failed=1

echo "== a start in full screen"
WINE_PRESENTED_FULLSCREEN=y "$here/scale-run.sh" "$engine" gdi 1280x720 7 "wait 3; front; wait 1; dump full" > "$out" 2>&1
[ -z "${KEEP_OUTPUT:-}" ] || cp "$out" "$KEEP_OUTPUT.full"
"$here/scale-check.py" "$out" gdi fullscreen || failed=1

# The game holds the pointer and a key is down when the person turns to another
# app: 13 is W on a Mac's keyboard, and 1 is S.
away="wait 3; back; dump start; rightclick 0.5 0.5; keydown 13; wait 1; dump held
  leave; point 0.9 0.9; wait 2.5; dump away
  back; dump returned; keydown 1; keyup 1; rightclick 0.5 0.5; wait 0.5; click 0.25 0.25"
for run in "d3d9 1024 768" "d3d11 1280 720"; do
  set -- $run
  echo "== another app comes to the front while a game has exclusive full screen, with $1"
  "$here/scale-run.sh" "$engine" "$1" "$2x$3" 16 "$(echo "$away" | tr '\n' ';')" --exclusive y > "$out" 2>&1
  [ -z "${KEEP_OUTPUT:-}" ] || cp "$out" "$KEEP_OUTPUT.away-$1"
  "$here/scale-check.py" "$out" "$1" away "$2" "$3" || failed=1
done

echo "== d3d11 without a Wine desktop"
"$here/scale-run.sh" "$engine" d3d11 none 6 "wait 3; dump start" > "$out" 2>&1
[ -z "${KEEP_OUTPUT:-}" ] || cp "$out" "$KEEP_OUTPUT.none"
"$here/scale-check.py" "$out" d3d11 none || failed=1
exit $failed
