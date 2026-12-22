#!/bin/bash
# Checks that a window can show what another process draws into it with Direct3D
# 11, which is how the browsers in Steam and the EA app work. Opens a window for
# about 45 seconds per round, so take a turn for it:
#
#   tools/test-turn engine/window-test/remote-test.sh ENGINE_DIR [normal|retina|local-64|local-32]...
#
# Without a round, it runs all: Wine's usual mode, its Retina mode, and a 64-bit and
# a 32-bit program that draw into child windows of their own. The first two each
# moves, resizes, hides and closes the window, and ends and crashes the processes
# on both sides. Prints PASS or FAIL per check and exits 1 if any failed.
#
# With the display on, it also reads the picture that macOS shows, and you can
# watch: coloured rectangles in a dark window that never flash, tear or stay behind
# when their window goes. For the first two rounds, the app that you run this from
# needs the permission to record the screen. With the display off, macOS draws
# nothing. Without a picture, it only checks where the other processes' layers are,
# and says so.
set -euo pipefail

[ $# -ge 1 ] || { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
here=$(cd "$(dirname "$0")" && pwd -P)
engine=$(cd "$1" && pwd -P)
shift
[ $# -gt 0 ] || set -- normal retina local-64 local-32
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$(echo "$cache"/toolchains/llvm-mingw-*/bin)
work=$(mktemp -d "$cache/remote-test.XXXXXX")
export WINEPREFIX=$work/prefix
# Wine shows a program's path with either kind of slash.
ours="$(basename "$work").remote-[36]"
end() {
  "$engine/bin/wineserver" -k 2>/dev/null || true
  "$engine/bin/wineserver" -w 2>/dev/null || true
  pkill -KILL -f "$ours" || true
  rm -rf "$work"
}
trap end EXIT
mkdir "$work/home"

asks() {
  osascript -l JavaScript -e "ObjC.import('CoreGraphics'); ObjC.bindFunction('CGPreflightScreenCaptureAccess', ['bool', []]); Number($1)"
}
remote_pictures=1 remote_checks=36 local_pictures=1 local_checks=19
if [ "$(asks '$.CGDisplayIsAsleep($.CGMainDisplayID())')" = 1 ]; then
  echo "The display is off: checking where the layers are, but not the picture."
  remote_pictures=0 remote_checks=21 local_pictures=0 local_checks=10
  export BMA_STEP_MS=800 SPY_SETTLE_MS=400
elif [ "$(asks '$.CGPreflightScreenCaptureAccess()')" != 1 ]; then
  echo "No permission to record the screen: checking where other processes' layers are, but not their picture."
  remote_pictures=0 remote_checks=21
fi

clang -arch x86_64 -fobjc-arc -Wno-deprecated-declarations -dynamiclib -framework Cocoa -framework ImageIO -framework QuartzCore \
  -o "$work/viewspy.dylib" "$here/viewspy.m"
for arch in i686:32 x86_64:64; do
  "$cc/${arch%:*}-w64-mingw32-clang" -O2 -o "$work/remote-${arch#*:}.exe" "$here/remote.c" -ld3d11 -ldxgi -lgdi32 -luser32 -luuid
done

# A scratch HOME keeps the new prefix from linking to your real folders.
export HOME=$work/home WINEDEBUG=${WINEDEBUG:--all} WINEDLLOVERRIDES="mscoree,mshtml,appwiz.cpl=;winemenubuilder.exe=d"
export DXMT_LOG_LEVEL=${DXMT_LOG_LEVEL:-none} DXMT_LOG_PATH=none DXMT_SHADER_CACHE_PATH=$work
"$engine/bin/wine" wineboot -i > /dev/null 2>&1
"$engine/bin/wineserver" -w

failed=0
for round in "$@"; do
  program=(remote-64.exe) checks=$remote_checks pictures=$remote_pictures others=$work/picture.png
  case $round in
    normal) retina=n scale=1 ;;
    retina) retina=y scale=0.5 ;;
    local-64 | local-32) retina=n scale=1 program=("remote-${round#local-}.exe" local) checks=$local_checks pictures=$local_pictures others= ;;
    *) echo "unknown round: $round" >&2; exit 64 ;;
  esac
  echo "== $round"
  "$engine/bin/wine" reg add 'HKCU\Software\Wine\Mac Driver' /v RetinaMode /d $retina /f > /dev/null 2>&1
  "$engine/bin/wineserver" -w
  # macOS has no timeout command, so let perl's alarm stop a hung program. perl
  # also sets the variable, because macOS removes it when it starts perl.
  env SPY_PICTURES=$pictures SPY_SCALE=$scale ${others:+"SPY_OTHERS=$others"} perl -e 'alarm shift; $ENV{DYLD_INSERT_LIBRARIES} = shift; exec @ARGV' 120 "$work/viewspy.dylib" \
    "$engine/bin/wine" "$work/${program[0]}" "${program[@]:1}" > "$work/out" 2>&1 || true
  # The last process that draws has to notice by itself that its window is gone.
  for _ in $(seq 50); do pgrep -qf "$ours" || break; sleep 0.2; done
  if pgrep -qf "$ours"; then
    echo "FAIL  a process went on drawing after its window's process had ended" >> "$work/out"
    pkill -KILL -f "$ours" || true
  else
    echo "PASS  every process that drew has ended" >> "$work/out"
  fi
  [ -z "${KEEP_LOG:-}" ] || cp "$work/out" "$KEEP_LOG.$round"
  grep -aE '^(SPY|HOST|DRAW|PASS|FAIL|      )' "$work/out" | sed -e 's/^SPY //' -e 's/^HOST \([PF]A[SI][SL]\)/\1/' || true
  passed=$(grep -acE '^(SPY |HOST )?PASS' "$work/out" || true)
  if grep -aqE '^(SPY |HOST )?FAIL' "$work/out" || ! grep -aq '^HOST DONE' "$work/out" || [ "$passed" != "$checks" ]; then
    echo "FAILED: $passed of $checks checks passed"
    failed=1
  fi
  "$engine/bin/wineserver" -w
done
exit $failed
