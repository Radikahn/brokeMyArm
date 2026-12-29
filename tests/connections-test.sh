#!/bin/bash
# Checks two things that stop Steam on some Macs or after a while: the list of
# connections has the right ports, also when macOS says them late (Wine bug 60704),
# and a program can offer more than 63 objects to others (Wine bug 55705). And that
# a program in a sandbox without internet hears that no network is connected.
#
#   tools/test-turn tests/connections-test.sh ENGINE_DIR
#
# Opens no window, but measures time, so take a turn for it. Takes about a minute.
# Everything is our own and stays on this Mac. Prints PASS or FAIL per check, and the
# times. Exits 1 if any check failed.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
work=$(mktemp -d "$cache/connections-test.XXXXXX")
export WINEPREFIX=$work/prefix
name=$(basename "$work")
stop() {
  "$engine/bin/wineserver" -k 2>/dev/null || true
  "$engine/bin/wineserver" -w 2>/dev/null || true
  pkill -KILL -f "$name.(many|port)-" || true
}
trap 'stop; rm -rf "$work"' EXIT
mkdir "$work/home"

for arch in i686:32 x86_64:64; do
  "$cc/${arch%:*}-w64-mingw32-clang" -O2 -o "$work/port-${arch#*:}.exe" "$root/tests/programs/local_port.c" -lws2_32 -liphlpapi
  "$cc/${arch%:*}-w64-mingw32-clang" -O2 -o "$work/many-${arch#*:}.exe" "$root/tests/programs/many_objects.c" -lole32 -luuid
  mkdir -p "$work/programs"
  "$cc/${arch%:*}-w64-mingw32-clang" -O2 -o "$work/programs/online-${arch#*:}.exe" "$root/tests/programs/is_online.c" \
    -lole32 -luuid -lwininet -lws2_32 -liphlpapi -lsensapi
done
clang -arch x86_64 -dynamiclib -o "$work/late_port.dylib" "$root/tests/programs/late_port.c"

# A scratch HOME keeps the new prefix from linking to your real folders.
export HOME=$work/home WINEDEBUG=${WINEDEBUG:--all} WINEDLLOVERRIDES="mscoree,mshtml,appwiz.cpl=;winemenubuilder.exe=d"
"$engine/bin/wine" wineboot -i > /dev/null 2>&1
"$engine/bin/wineserver" -w

failed=0
report() { # ok text
  if [ "$1" = 1 ]; then echo "PASS  $2"; else echo "FAIL  $2"; failed=1; fi
}
# macOS has no timeout command, so let perl's alarm stop a hung program.
limited() { perl -e 'alarm shift; exec @ARGV' "$@"; }

# --- Ports --------------------------------------------------------------------
for late in "" late; do
  stop
  if [ -n "$late" ]; then DYLD_INSERT_LIBRARIES=$work/late_port.dylib "$engine/bin/wineserver" -p60; fi
  for bits in 32 64; do
    ok=0
    out=$(limited 30 "$engine/bin/wine" "$work/port-$bits.exe" 2>/dev/null | tr -d '\r') && ok=1
    report $ok "$bits-bit, macOS says the port ${late:+too }${late:-at once}: ${out:-no answer}"
  done
done
stop

# --- Offline ------------------------------------------------------------------
# macOS refuses every connection in a sandbox without internet, but the Mac's adapters stay
# up. A program that hears of a network looks for its servers in vain and doesn't go offline.
sandboxed() { # bits options...
  local bits=$1
  shift
  limited 60 "$root/tools/sandbox/sandboxed-wine" --engine "$engine" --run-dir "$work/boxed" --read "$work/programs" "$@" \
    -- "$work/programs/online-$bits.exe" 2>/dev/null | tr -d '\r' | grep '^list=' || echo "no answer"
  WINEPREFIX=$work/boxed/prefix "$engine/bin/wineserver" -w
}
for bits in 32 64; do
  out=$(sandboxed $bits)
  ok=0; [ "$out" != "list=0,0 wininet=0 alive=0 awareness=0 adapters=1,1" ] || ok=1
  report $ok "$bits-bit, sandbox without internet: $out"
done
if route -n get default > /dev/null 2>&1; then
  for bits in 32 64; do
    out=$(sandboxed $bits --internet)
    ok=0; case $out in "list=1,1 wininet=1 alive=1 awareness="[!0]*" adapters=1,1") ok=1 ;; esac
    report $ok "$bits-bit, sandbox with internet: $out"
  done
else
  echo "SKIP  sandbox with internet: this Mac is offline itself"
fi

# --- Objects ------------------------------------------------------------------
processor_time() { # hundredths of a second, of the server and both programs
  ps -axo time=,command= | grep -E "$engine/bin/wineserver|$name.many-" | grep -v grep |
    awk '{ split($1, t, /[:.]/); sum += t[1] * 6000 + t[2] * 100 + t[3] } END { print sum + 0 }'
}
objects() { # count bits client-bits
  local out=$work/out what="$2-bit program, $1 objects, used by a $3-bit one" pid ok=0 idle= before=0
  : > "$out"
  limited 60 "$engine/bin/wine" "$work/many-$2.exe" "$1" "$(cygpath "$work/many-$3.exe")" > "$out" 2>/dev/null &
  pid=$!
  while kill -0 $pid 2>/dev/null && ! grep -q '^IDLE' "$out"; do sleep 0.2; done
  if grep -q '^IDLE' "$out"; then
    sleep 1
    before=$(processor_time)
    sleep 5
    idle=$(($(processor_time) - before))
  fi
  wait $pid 2>/dev/null && grep -q '^DONE' "$out" && ok=1
  tr -d '\r' < "$out" > "$out.text"
  if [ $ok = 1 ]; then
    report 1 "$what"
    grep -E '^(first|longest|each)' "$out.text" | sed 's/^/        /'
    # The time before shows that the right processes were measured.
    if [ "$before" -gt 0 ] && [ "$idle" -le 10 ]; then ok=1; else ok=0; fi
    report $ok "  idle afterwards: $((idle * 10)) ms of processor time in 5 seconds, $((before * 10)) ms before that"
  else
    report 0 "$what: stopped after $(grep -c '^OFFERED' "$out.text") objects, $(grep '^USED' "$out.text" || echo 'none used')"
  fi
  stop
}
cygpath() { echo "Z:${1//\//\\}"; }

objects 10 64 64
objects 10 32 32
objects 70 64 64
objects 70 32 64
objects 300 64 32
exit $failed
