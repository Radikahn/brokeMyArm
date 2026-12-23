#!/bin/bash
# Whether the display stays on while a game is in front, but not for its launcher, and
# whether macOS leaves a covered launcher alone.
#
#   tools/test-turn tests/display-test.sh ENGINE_DIR
#
# Opens small windows for about four minutes, so take a turn for it. They run in the sandbox
# that lets programs use the internet, where they can't keep the display on themselves:
# bma-log does it, and "pmset -g assertions" shows it. The Mac has to be unlocked. The app
# that was in front comes back at the end.
#
# It takes the keyboard's focus, so it exits with 75 if someone has used the Mac within the
# last five minutes. Prints PASS or FAIL per check and exits 1 if any failed.
set -euo pipefail

[ $# = 1 ] || { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
idle=$(ioreg -c IOHIDSystem -r -d 1 | awk '/"HIDIdleTime"/ { print int($NF / 1e9); exit }')
[ "${idle:-0}" -ge 300 ] || { echo "someone used this Mac $idle s ago, so this doesn't run now" >&2; exit 75; }
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
swift build --package-path "$root/core" --product bma-log 2>&1 | tail -n 1
log=$(swift build --package-path "$root/core" --show-bin-path)/bma-log
work=$(mktemp -d "$cache/display-test.XXXXXX")
work=$(cd "$work" && pwd -P)
run=$work/run
before=
end() {
  [ -z "$before" ] || "$work/to_front" "$before" > /dev/null || true
  WINEPREFIX=$run/prefix "$engine/bin/wineserver" -k 2>/dev/null || true
  WINEPREFIX=$run/prefix "$engine/bin/wineserver" -w 2>/dev/null || true
  pkill -KILL -f 'display[^/]moon' || true
  if [ -n "${KEEP:-}" ]; then echo "kept $work"; else rm -rf "$work"; fi
}
trap end EXIT

mkdir -p "$run/prefix/drive_c" "$run/home" "$run/tmp"
export HOME=$run/home TMPDIR=$run/tmp WINEPREFIX=$run/prefix WINEDEBUG=${WINEDEBUG:-fixme-all}
export WINEDLLOVERRIDES="appwiz.cpl=;winemenubuilder.exe=d;winedbg.exe=d"
start=("$root/tools/sandbox/sandboxed-wine" --internet --engine "$engine" --run-dir "$run" --)
"${start[@]}" wineboot --init </dev/null 2>&1 | cat >> "$work/wine.log"
folder=$run/prefix/drive_c/display
mkdir "$folder"
"$cc/x86_64-w64-mingw32-clang" -O2 -mwindows -o "$folder/moongame.exe" "$root/tests/programs/front.c" -luser32
cp "$folder/moongame.exe" "$folder/moonlauncher.exe"
clang -O2 -Wno-deprecated-declarations -o "$work/to_front" "$root/tests/programs/to_front.m" -framework Cocoa -framework Carbon
read -r before name < <("$work/to_front")
echo "      in front before the test: $name"

failed=0
check() { # name command...
  local name=$1; shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; failed=1; fi
}
# Not through a pipe: "grep -q" stops reading at the first match, and pipefail then calls that a failure.
stays_on() { grep -q "pid $1(bma-log).*BrokeMyArm: a game is in front" <<< "$(pmset -g assertions)"; }
not() { ! "$@"; }
run() { # program role [full]: with a log, as BrokeMyArm starts it
  "${start[@]}" "C:\\display\\$1" "${@:2}" </dev/null 2>&1 | "$log" --display-on "$engine" --except moonlauncher.exe "$work/$2.log" &
  writer=$!
  pid=
  for _ in $(seq 100); do pid=$(pgrep -f "^C:.display.$1" | head -1) && [ -n "$pid" ] && break; sleep 0.2; done
  sleep 3
  "$work/to_front" "$pid" > /dev/null || { echo "couldn't bring $1 to the front" >&2; exit 1; }
  # It looks twice a minute.
  sleep 36
}

run moonlauncher.exe launcher; launcher_log=$writer
echo "      in front now: $("$work/to_front") (the launcher is $pid)"
check "the display may go off while a launcher is in front" not stays_on "$launcher_log"
controller=$(ioreg -r -c IOHIDDevice -d 1 -w0 | awk '/^\+-o/ { page = usage = 0 } /"PrimaryUsagePage" =/ { page = $NF } /"PrimaryUsage" =/ { usage = $NF }
  page == 1 && (usage == 4 || usage == 5) { print "yes"; exit }')
if [ -z "$controller" ]; then
  run moongame.exe game
  echo "      in front now: $("$work/to_front") (the program is $pid)"
  check "it may go off for a small window without a controller" not stays_on "$writer"
  pkill -f '^C:.display.moongame[.]exe'
  sleep 3
fi
run moongame.exe game full; game_log=$writer
echo "      in front now: $("$work/to_front") (the game is $pid)"
check "it stays on while a game in full screen is in front" stays_on "$game_log"
pkill -f '^C:.display.moongame[.]exe'
sleep 3
check "it may go off when the game has ended" not stays_on "$game_log"

# The launcher works 5 ms at a time and writes down how late it wakes up.
run moongame.exe game
sleep 40
read -r late _ < "$run/prefix/drive_c/late.txt"
echo "      after 80 s behind another window, 5 ms sleeps end $late ms late on average"
check "macOS doesn't slow a covered launcher down" test "${late%.*}" -lt 5
exit $failed
