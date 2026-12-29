#!/bin/bash
# Whether a launcher's game that has a window of its own ("Desktop" in the registry, see
# engine/README.md) goes there with all of its threads. If only the first one goes, a game that
# opens its window in another thread hears of no key: the engine's fix "whole-program-desktop".
#
#   tests/own-desktop-test.sh ENGINE_DIR
#
# Opens no window: Windows' desktops are Wine's own, and it runs without the Mac driver.
# Prints PASS or FAIL per check and exits 1 if any failed.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
grep -q '"whole-program-desktop"' "$engine/engine.json" 2>/dev/null || { echo "KNOWN a launcher's game with a window of its own may hear of no key on this engine"; exit 0; }
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
work=$(cd "$(mktemp -d "$cache/own-desktop-test.XXXXXX")" && pwd -P)
end() {
  WINEPREFIX=$work/prefix "$engine/bin/wineserver" -k 2>/dev/null || true
  WINEPREFIX=$work/prefix "$engine/bin/wineserver" -w 2>/dev/null || true
  if [ -n "${KEEP:-}" ]; then echo "kept $work"; else rm -rf "$work"; fi
}
trap end EXIT

mkdir -p "$work/home" "$work/tmp"
export HOME=$work/home TMPDIR=$work/tmp WINEPREFIX=$work/prefix WINEDEBUG=${WINEDEBUG:-fixme-all}
export WINEDLLOVERRIDES="appwiz.cpl=;winemenubuilder.exe=d;winedbg.exe=d"
wine() { perl -e 'alarm shift; exec @ARGV' 90 "$engine/bin/wine" "$@" </dev/null 2>> "$work/wine.log" | tr -d '\r'; }
wine wineboot --init
wine reg add 'HKCU\Software\Wine\Drivers' /v Graphics /d null /f > /dev/null
# No size for the desktop: without a driver, explorer hangs when it has to make one with a size.
for bits in 32 64; do
  wine reg add "HKCU\\Software\\Wine\\AppDefaults\\game$bits.exe\\Explorer" /v Desktop /d TEST-do-not-play /f > /dev/null
done
WINEPREFIX=$work/prefix "$engine/bin/wineserver" -w

folder=$work/prefix/drive_c/desktops
mkdir "$folder"
for arch in i686:32 x86_64:64; do
  "$cc/${arch%:*}-w64-mingw32-clang" -O2 -o "$folder/game${arch#*:}.exe" "$root/tests/programs/two_threads.c"
  cp "$folder/game${arch#*:}.exe" "$folder/plain${arch#*:}.exe"
done

failed=0
check() { # NAME WANTED PROGRAM...
  local name=$1 wanted=$2 out
  shift 2
  out=$(wine "$@" | tail -1)
  if [ "$out" = "$wanted" ]; then echo "PASS  $name: $out"; else echo "FAIL  $name: got \"$out\", wanted \"$wanted\""; failed=1; fi
}
on() { echo "first=$1 second=$1 early=$1 attached=1 front=1 key=1"; }
for bits in 32 64; do
  launcher="C:\\desktops\\plain$bits.exe" game="C:\\desktops\\game$bits.exe"
  check "$bits-bit, a program that a launcher starts" "$(on Default)" "$launcher" start "$launcher"
  check "$bits-bit, a game with a window of its own" "$(on TEST-do-not-play)" "$launcher" start "$game"
  check "$bits-bit, the same game started from here" "$(on TEST-do-not-play)" "$game"
  check "$bits-bit, a program that the game starts" "$(on TEST-do-not-play)" "$game" start "$launcher"
done
exit $failed
