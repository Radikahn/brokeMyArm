#!/bin/bash
# Runs the pretend game in a Wine desktop with the spy loaded, and prints what
# both wrote down. scale-test.sh calls this once per way of drawing.
#
#   engine/window-test/scale-run.sh ENGINE_DIR DRAW DESKTOP SECONDS SPY_SCRIPT [GAME_ARGS...]
#
# DRAW is gdi, d3d9 or d3d11. With AGAIN set to another script, the game is
# started a second time in the same prefix and runs that. DESKTOP is a size such as 1280x720, or "none" to
# run without a Wine desktop. Take a turn for it: tools/test-turn.
set -euo pipefail

[ $# -ge 5 ] || { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
here=$(cd "$(dirname "$0")" && pwd -P)
engine=$(cd "$1" && pwd -P)
draw=$2 desktop=$3 seconds=$4 script=$5
shift 5
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$(echo "$cache"/toolchains/llvm-mingw-*/bin)
work=$(mktemp -d "$cache/scale-test.XXXXXX")
export WINEPREFIX=$work/prefix
stop() {
  "$engine/bin/wineserver" -k 2>/dev/null || true
  "$engine/bin/wineserver" -w || true
  pkill -f "$work" 2>/dev/null || true
  rm -rf "$work"
}
trap stop EXIT
mkdir "$work/home"

clang -arch x86_64 -fobjc-arc -Wno-deprecated-declarations -dynamiclib -framework Cocoa -framework QuartzCore \
  -framework Metal -framework IOSurface -framework OpenGL -o "$work/scalespy.dylib" "$here/scalespy.m"
# A console window would open late and take the front from the game.
"$cc/x86_64-w64-mingw32-clang" -O2 -mwindows -o "$work/game.exe" "$here/game.c" -ld3d11 -ld3d9 -ldxgi -lgdi32 -luser32 -luuid

# A scratch HOME keeps the new prefix from linking to your real folders.
export HOME=$work/home WINEDEBUG=${WINEDEBUG:--all} WINEDLLOVERRIDES="mscoree,mshtml,appwiz.cpl=;winemenubuilder.exe=d"
export DXMT_LOG_LEVEL=${DXMT_LOG_LEVEL:-none} DXMT_LOG_PATH=none DXMT_SHADER_CACHE_PATH=$work
"$engine/bin/wine" wineboot -i > /dev/null 2>&1
"$engine/bin/wine" reg add 'HKCU\Software\Wine\Drivers' /v Audio /d '' /f > /dev/null 2>&1
"$engine/bin/wineserver" -w

game=("Z:$work/game.exe" --draw "$draw" --seconds "$seconds" --log "Z:$work/game.log" "$@")
# The spy looks for a window called TEST-do-not-play. An engine with this fix gives the window that name itself.
if [ "$desktop" != none ] && grep -q '"test-window-title"' "$engine/engine.json" 2>/dev/null; then game+=(--title "The game's own title"); fi
if [ "$desktop" = none ]; then cmd=("${game[@]}"); else cmd=(explorer "/desktop=TEST-do-not-play,$desktop" "${game[@]}"); fi
# macOS has no timeout command, so let perl's alarm stop a hung program. perl
# also sets the variable, because macOS removes it when it starts perl.
[ -z "${SHOTS:-}" ] || mkdir -p "$SHOTS"
run() {  # spy script
  SPY_SHOTS=${SHOTS:-} SPY_SCRIPT=$1 SPY_LOG=$work/spy.log perl -e 'alarm shift; $ENV{DYLD_INSERT_LIBRARIES} = shift; exec @ARGV' \
    $((${seconds%.*} + 40)) "$work/scalespy.dylib" "$engine/bin/wine" "${cmd[@]}" >> "$work/out" 2>&1 || true
  "$engine/bin/wineserver" -w || true
}
run "$script"
if [ -n "${AGAIN:-}" ]; then
  echo "AGAIN" >> "$work/spy.log"
  run "$AGAIN"
fi

echo "== game"
cat "$work/game.log" 2>/dev/null || echo "(the game wrote nothing)"
echo "== spy"
cat "$work/spy.log" 2>/dev/null || echo "(the spy wrote nothing)"
[ -z "${KEEP_LOG:-}" ] || cp "$work/out" "$KEEP_LOG"
