#!/bin/bash
# Checks that a picture stays visible while the program also paints the window with
# GDI, as programs with their own title bar do. Wine since 11.16 hides it each time
# until the next frame, which looks like flashing (Wine bug 60282). Opens small
# windows for about 30 seconds, so take a turn for it:
#
#   tools/test-turn engine/window-test/flash-test.sh ENGINE_DIR
#
# Prints PASS, FAIL or KNOWN per case and exits 1 if any failed. KNOWN is OpenGL in
# the painted window itself, which our engine doesn't fix. It also shows that the
# test notices flashing. Works with the display off.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
here=$(cd "$(dirname "$0")" && pwd -P)
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$(echo "$cache"/toolchains/llvm-mingw-*/bin)
work=$(mktemp -d "$cache/flash-test.XXXXXX")
export WINEPREFIX=$work/prefix
end() {
  "$engine/bin/wineserver" -k 2>/dev/null || true
  "$engine/bin/wineserver" -w 2>/dev/null || true
  pkill -KILL -f "$(basename "$work").flash-64" || true
  rm -rf "$work"
}
trap end EXIT
mkdir "$work/home"

clang -arch x86_64 -fobjc-arc -dynamiclib -framework Cocoa -framework QuartzCore \
  -o "$work/flashspy.dylib" "$here/flashspy.m"
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/flash-64.exe" "$here/flash.c" -ld3d11 -ldxgi -lopengl32 -lgdi32 -luser32 -luuid

# A scratch HOME keeps the new prefix from linking to your real folders.
export HOME=$work/home WINEDEBUG=${WINEDEBUG:--all} WINEDLLOVERRIDES="mscoree,mshtml,appwiz.cpl=;winemenubuilder.exe=d"
export DXMT_LOG_LEVEL=${DXMT_LOG_LEVEL:-none} DXMT_LOG_PATH=none DXMT_SHADER_CACHE_PATH=$work
"$engine/bin/wine" wineboot -i > /dev/null 2>&1
"$engine/bin/wineserver" -w

# macOS has no timeout command, and removes the variable when it starts perl.
perl -e 'alarm shift; $ENV{DYLD_INSERT_LIBRARIES} = shift; exec @ARGV' 120 "$work/flashspy.dylib" \
  "$engine/bin/wine" "$work/flash-64.exe" 2>&1 | tr -d '\r' > "$work/out" || true
[ -z "${KEEP_LOG:-}" ] || cp "$work/out" "$KEEP_LOG"

awk '
  /^CASE / { name = $2; hidden = shown = 0; kind = "" }
  /^SPY hide /  { hidden++ }
  /^SPY shown / { shown++; kind = $3 }
  /^FAIL/ { print; failed = 1 }
  /^END / {
    want = "OpenGL"
    if (name ~ /^d3d11/) want = "WineMetalView"
    if (name ~ /^other/) want = "CALayerHost"
    result = "PASS"
    if (hidden) result = name == "opengl-window" ? "KNOWN" : "FAIL"
    # OpenGL that is hidden most of the time may never be seen.
    if ((!shown && !hidden) || (shown && kind != want) || $2 != "ok") result = "FAIL"
    printf "%-5s %s: hidden %d times while painted 120 times (seen %d times, %s)\n", result, name, hidden, shown, kind
    if ($2 != "ok") print "      " $0
    if (result == "FAIL") failed = 1
    cases++
  }
  /^DONE/ { done = 1 }
  END {
    if (!done || cases != 6) { printf "FAIL  the program ended early, after %d of 6 cases\n", cases; failed = 1 }
    exit failed
  }' "$work/out"
