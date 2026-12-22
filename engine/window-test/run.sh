#!/bin/bash
# Checks that Direct3D 11 programs can show their picture in a window, in 32-bit
# and 64-bit. Opens a small window for about 20 seconds per run.
#
#   engine/window-test/run.sh ENGINE_DIR
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
# With the display off, macOS draws no windows, so every picture would be empty.
if [ "$(osascript -l JavaScript -e 'ObjC.import("CoreGraphics"); $.CGDisplayIsAsleep($.CGMainDisplayID())')" = 1 ]; then
  echo "Nothing was tested: the display is off, and then macOS has no picture of a window to check." >&2
  exit 75
fi
here=$(cd "$(dirname "$0")" && pwd -P)
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$(echo "$cache"/toolchains/llvm-mingw-*/bin)
work=$(mktemp -d "$cache/window-test.XXXXXX")
export WINEPREFIX=$work/prefix
trap '"$engine/bin/wineserver" -k 2>/dev/null || true; "$engine/bin/wineserver" -w || true; rm -rf "$work"' EXIT
mkdir "$work/home"

clang -arch x86_64 -fobjc-arc -Wno-deprecated-declarations -dynamiclib -framework Cocoa -framework ImageIO \
  -o "$work/viewspy.dylib" "$here/viewspy.m"
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/window-32.exe" "$here/window.c" -ld3d11 -ldxgi -lgdi32 -luser32 -luuid
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/window-64.exe" "$here/window.c" -ld3d11 -ldxgi -lgdi32 -luser32 -luuid

# A scratch HOME keeps the new prefix from linking to your real folders.
export HOME=$work/home WINEDEBUG=${WINEDEBUG:--all} WINEDLLOVERRIDES="mscoree,mshtml,appwiz.cpl=;winemenubuilder.exe=d"
export DXMT_LOG_LEVEL=${DXMT_LOG_LEVEL:-none} DXMT_LOG_PATH=none DXMT_SHADER_CACHE_PATH=$work
"$engine/bin/wine" wineboot -i > /dev/null 2>&1
"$engine/bin/wineserver" -w

failed=0
for bits in 32 64; do
  echo "== $bits-bit"
  # macOS has no timeout command, so let perl's alarm stop a hung program. perl
  # also sets the variable, because macOS removes it when it starts perl.
  perl -e 'alarm shift; $ENV{DYLD_INSERT_LIBRARIES} = shift; exec @ARGV' 90 "$work/viewspy.dylib" \
    "$engine/bin/wine" "$work/window-$bits.exe" > "$work/out" 2>&1 || true
  [ -z "${KEEP_LOG:-}" ] || cp "$work/out" "$KEEP_LOG.$bits"
  grep -aE '^(SPY|      |FAIL|DONE)' "$work/out" | sed 's/^SPY //' || true
  [ "$(grep -ac '^SPY PASS' "$work/out")" = 9 ] && grep -aq '^DONE' "$work/out" || failed=1
done
exit $failed
