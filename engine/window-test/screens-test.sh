#!/bin/bash
# Checks that a game that changes the main display's mode leaves the other displays
# alone. Upstream Wine makes them black for as long as the game runs. Needs two
# displays. Changes the mode of the main one for 4 seconds, so take a turn for it:
#
#   tools/test-turn engine/window-test/screens-test.sh ENGINE_DIR
#
# Prints PASS or FAIL per check and exits 1 if any failed. SKIP means that there is
# only one display, or that they are off.
#
# One thing you have to try yourself, because macOS lets no program do it: click on the
# other display while the test runs. The green window should stay where it is.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
here=$(cd "$(dirname "$0")" && pwd -P)
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$(echo "$cache"/toolchains/llvm-mingw-*/bin)
work=$(mktemp -d "$cache/screens-test.XXXXXX")
export WINEPREFIX=$work/prefix
end() {
  "$engine/bin/wineserver" -k 2>/dev/null || true
  "$engine/bin/wineserver" -w 2>/dev/null || true
  pkill -KILL -f "$(basename "$work").screens-64" || true
  rm -rf "$work"
}
trap end EXIT
mkdir "$work/home"

[ "$(system_profiler SPDisplaysDataType | grep -c Resolution:)" -gt 1 ] || { echo "SKIP  there is only one display"; exit 0; }
clang -arch x86_64 -fobjc-arc -dynamiclib -framework Cocoa -o "$work/screenspy.dylib" "$here/screenspy.m"
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/screens-64.exe" "$here/screens.c" -lgdi32 -luser32

# A scratch HOME keeps the new prefix from linking to your real folders.
export HOME=$work/home WINEDEBUG=${WINEDEBUG:--all} WINEDLLOVERRIDES="mscoree,mshtml,appwiz.cpl=;winemenubuilder.exe=d"
"$engine/bin/wine" wineboot -i > /dev/null 2>&1
"$engine/bin/wineserver" -w

# macOS has no timeout command, and removes the variable when it starts perl.
perl -e 'alarm shift; $ENV{DYLD_INSERT_LIBRARIES} = shift; exec @ARGV' 60 "$work/screenspy.dylib" \
  "$engine/bin/wine" "$work/screens-64.exe" 2>&1 | tr -d '\r' > "$work/out" || true
[ -z "${KEEP_LOG:-}" ] || cp "$work/out" "$KEEP_LOG"

awk '
  function check(name, good) { print (good ? "PASS " : "FAIL "), name; if (!good) failed = 1 }
  /^SPY / {
    split($0, part, /[ =]/); main = part[3]; other = part[5]; window = part[7]
    if (main == "captured") { changed = 1; black = black || other == "captured"; hidden = hidden || window == "hidden" }
  }
  /^END changed=0 restored=0/ { done = 1 }
  END {
    if (!changed) { print "SKIP  no mode was changed. Are the displays on?"; exit 0 }
    check("the other displays keep their picture", !black)
    check("the window is visible", !hidden)
    check("afterwards the old mode is back and no display is captured", done && main == "free" && other == "free")
    exit failed
  }' "$work/out"
