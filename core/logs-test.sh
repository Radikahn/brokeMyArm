#!/bin/bash
# Tests what bma says about running programs and what it logs, with a real engine.
#
#   core/logs-test.sh ENGINE_DIR
#
# Opens a small window for a few seconds, four times, so take a turn with
# tools/test-turn. Needs the compiler that tools/fetch-prebuilt-engine.sh installs.
# Everything it creates goes in a temporary directory.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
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
  "$clang" -O2 -o "$work/bin/prints-${arch%%:*}.exe" "$root/tests/programs/prints_lines.c"
  printf '#include <windows.h>\nint main(void) { Sleep(INFINITE); }\n' | "$clang" -x c -o "$work/bin/game-${arch%%:*}.exe" -
done
# The two kinds of Windows programs, which get their output in different ways.
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/prints-console.exe" "$root/tests/programs/prints_lines.c"
"$cc/i686-w64-mingw32-clang" -O2 -mwindows -o "$work/bin/prints-gui.exe" "$root/tests/programs/prints_lines.c"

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

log_of() { # BOTTLE: its newest log
  "$bma" logs "$1" --list | head -n 1
}
size_of() { cat "$1" "$1".0* 2>/dev/null | wc -c | tr -d ' '; }
finished() { # LOG: waits until nobody writes to it any more
  for _ in $(seq 150); do pgrep -f "bma-log.*$(basename "$1")" > /dev/null || return 0; sleep 0.1; done
  return 1
}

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

  # What a program prints comes out of bma as it was, and goes in the log with a time and its name.
  "$bma" run "$mode" "$work/bin/prints-64.exe" -- 1000 > "$work/out" 2>&1 < /dev/null || true
  check "$mode: bma shows the output as it is" grep -q '^line 999: ' "$work/out"
  check "$mode: the log says when and which program" grep -Eq '^20[0-9-]{8} [0-9:.]{12} \[prints-64.exe\] line 999: ' "$(log_of "$mode")"
  check "$mode: the log leaves out the list of modules" eval '! grep -q :loaddll: "$(log_of "$mode")"'
  start "$mode" "$work/bin/launcher-64.exe" --detailed-log -- end "Z:$work/bin/game-32.exe"
  check "$mode: start with a detailed log" runs "$mode" game-32.exe
  sleep 0.5
  log=$(log_of "$mode")
  check "$mode: Wine's messages of one program" grep -q '\[launcher-64.exe\] [0-9a-f]*:[0-9a-f]*:[a-z]*:' "$log"
  check "$mode: and of one that it started" grep -q '\[game-32.exe\] [0-9a-f]*:[0-9a-f]*:[a-z]*:' "$log"
  "$bma" stop "$mode" > /dev/null

  # With a window size, the program runs in Wine's desktop.
  for kind in console gui; do
    name="TEST do not play $mode $kind"
    mkdir "$work/$name"
    cp "$work/bin/prints-$kind.exe" "$work/$name/prints.exe"
    "$bma" game add "$work/$name" --name "$name" --bottle "$mode" --window 320x240 > /dev/null
    "$bma" game play "$name" > "$work/out" 2>&1 < /dev/null || true
    log=$(log_of "$mode")
    finished "$log" || true
    if grep -q ' line 999: ' "$log"; then
      echo "PASS  $mode: the log has what a $kind program prints in a window of a chosen size"
    elif grep -q '"desktop-output"' "$engine/engine.json" 2>/dev/null; then
      echo "FAIL  $mode: the log misses what a $kind program prints in a window of a chosen size"
      failed=1
    else
      echo "KNOWN $mode: the log misses what a $kind program prints in a window of a chosen size"
    fi
    "$bma" stop "$mode" > /dev/null 2>&1 || true
  done

  # 600,000 lines are 45 MB. The program and its log carry on without bma.
  "$bma" run "$mode" "$work/bin/prints-64.exe" -- 600000 60000 > "$work/out" 2>&1 < /dev/null &
  runner=$!
  check "$mode: a program that prints a lot" runs "$mode" prints-64.exe
  kill -9 $runner
  check "$mode: it carries on without bma" runs "$mode" prints-64.exe
  log=$(log_of "$mode")
  check "$mode: it ends" runs "$mode"
  check "$mode: so does its log" finished "$log"
  check "$mode: the log has the beginning" grep -q ' line 0: ' "$log"
  check "$mode: and the end" grep -q 'printed 600000 lines' "$(ls "$log".0* | tail -n 1)"
  size=$(size_of "$log")
  check "$mode: and isn't larger than it may be ($size bytes)" [ "$size" -lt 17500000 ]
done
wait
exit $failed
