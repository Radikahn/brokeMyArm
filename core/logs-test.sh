#!/bin/bash
# Tests what bma says about running programs, with a real engine.
#
#   core/logs-test.sh ENGINE_DIR
#
# Opens no windows. Needs the compiler that tools/fetch-prebuilt-engine.sh installs.
# Everything it creates goes in a temporary directory.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
core=$(cd "$(dirname "$0")" && pwd -P)
root=$(dirname "$core")
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin

swift build --package-path "$core" --product bma >&2
bma=$(swift build --package-path "$core" --show-bin-path)/bma

work=$(mktemp -d "$cache/bma logs test.XXXXXX")
cleanup() {
  for prefix in "$work"/bottles/*/data/prefix; do
    [ -d "$prefix" ] || continue
    WINEPREFIX=$prefix "$engine/bin/wineserver" -k 2>/dev/null || true
    WINEPREFIX=$prefix perl -e 'alarm shift; exec @ARGV' 20 "$engine/bin/wineserver" -w 2>/dev/null || true
  done
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/cache/engines" "$work/bin"
ln -s "$engine" "$work/cache/engines/"
export BMA_CACHE=$work/cache BMA_BOTTLES=$work/bottles

for arch in 32:i686 64:x86_64; do
  clang=$cc/${arch#*:}-w64-mingw32-clang
  "$clang" -O2 -o "$work/bin/launcher-${arch%%:*}.exe" "$root/tests/programs/starts_program.c"
  printf '#include <windows.h>\nint main(void) { Sleep(INFINITE); }\n' | "$clang" -x c -o "$work/bin/game-${arch%%:*}.exe" -
done

failed=0
check() { # NAME COMMAND...
  local name=$1
  shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; failed=1; fi
}
# What runs: the Windows path of each program, in order of their names.
programs() { "$bma" ps "$1" 2>/dev/null | sed 's/.*  //' | sort; }
runs() { # BOTTLE FILE...: waits until exactly these files of $work/bin run
  local bottle=$1 wanted='' file
  shift
  for file in "$@"; do wanted+="Z:$(printf '%s' "$work/bin/$file" | tr / '\\')"$'\n'; done
  wanted=$(printf '%s' "$wanted" | sort)
  for _ in $(seq 150); do [ "$(programs "$bottle")" = "$wanted" ] && return 0; sleep 0.1; done
  echo "      wanted:"; echo "$wanted"; echo "      running:"; "$bma" ps "$bottle" --all 2>&1
  return 1
}
start() { "$bma" run "$@" > "$work/out" 2>&1 < /dev/null & }

for mode in sandboxed normal; do
  flag=''
  [ "$mode" = sandboxed ] || flag=--no-sandbox
  "$bma" bottle create "$mode" $flag > /dev/null
  check "$mode: nothing runs in a new bottle" runs "$mode"
  start "$mode" "$work/bin/game-64.exe"
  check "$mode: a 64-bit program" runs "$mode" game-64.exe
  start "$mode" "$work/bin/launcher-64.exe" -- stay "Z:$work/bin/game-32.exe"
  check "$mode: a 32-bit program that a 64-bit one started" runs "$mode" game-64.exe launcher-64.exe game-32.exe
  check "$mode: quit one program" "$bma" quit "$mode" game-64.exe
  check "$mode: the others still run" runs "$mode" launcher-64.exe game-32.exe
  check "$mode: quit a launcher" "$bma" quit "$mode" launcher-64.exe
  check "$mode: its game still runs" runs "$mode" game-32.exe
  start "$mode" "$work/bin/launcher-32.exe" -- end "Z:$work/bin/game-64.exe" "C:\\windows\\notepad.exe"
  check "$mode: a program that claims to be another one" runs "$mode" game-32.exe game-64.exe
  "$bma" ps "$mode" --all | grep -q 'C:.windows.system32.services.exe' && echo "PASS  $mode: parts of Windows" || { echo "FAIL  $mode: parts of Windows"; failed=1; }
  check "$mode: stop" "$bma" stop "$mode"
  check "$mode: nothing runs afterwards" runs "$mode"
done
wait
exit $failed
