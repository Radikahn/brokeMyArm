#!/bin/bash
# Tests `bma mcp` with a real engine, as an assistant's program would use it: makes a
# game out of a test program, then plays, breaks, repairs and stops it with tools only.
#
#   tools/test-turn core/mcp-test.sh ENGINE_DIR [BMA]
#
# BMA is the program to test, such as the one inside of the app. The default is a new
# build. The test opens a small window for about half a minute, so take a turn.
set -euo pipefail

[ $# -ge 1 ] || { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
core=$(cd "$(dirname "$0")" && pwd -P)
root=$(dirname "$core")
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
bma=${2:-}
if [ -z "$bma" ]; then
  swift build --package-path "$core" --product bma >&2
  bma=$(swift build --package-path "$core" --show-bin-path)/bma
fi

work=$(mktemp -d "$cache/mcp test.XXXXXX")
cleanup() {
  for prefix in "$work"/bottles/*/data/prefix; do
    [ ! -d "$prefix" ] || { WINEPREFIX=$prefix "$engine/bin/wineserver" -k; WINEPREFIX=$prefix "$engine/bin/wineserver" -w; } 2>/dev/null || true
  done
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/cache/engines" "$work/game"
ln -s "$engine" "$work/cache/engines/"
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/game/window.exe" "$root/tests/programs/window_gdi.c" -lgdi32 -luser32
printf 'int main(void) { *(volatile int *)16 = 1; }\n' | "$cc/x86_64-w64-mingw32-clang" -x c -o "$work/game/broken.exe" -
# Never the person's library, and never their app.
export BMA_CACHE=$work/cache BMA_BOTTLES=$work/bottles
unset BMA_APP
"$bma" game add "$work/game" --name "TEST do not play" --program window.exe --window 640x480 -- --seconds 60 >&2
python3 -I "$core/mcp-test.py" "$bma"
