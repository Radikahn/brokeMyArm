#!/bin/bash
# Checks that threads and programs that wait for each other never lose a wake-up, with
# Wine's fast sync (msync) and without: tests/programs/sync_stress.c, killing Wine's
# server in the middle, and two prefixes at the same time, also in the sandbox.
#
#   tests/sync-test.sh ENGINE_DIR [on|off]... [--soak SECONDS] [--only NAME,...]
#
# Without "on" or "off" it does both. --soak runs everything at once for that long as
# well, in 32 and 64 bits together. Opens no window. Uses several processor cores, so
# take a turn for it: tools/test-turn tests/sync-test.sh "$engine"
#
# Prints ok or FAIL per check. Exits 1 if any failed.
set -euo pipefail

usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine='' modes=() soak=0 only=all
while [ $# -gt 0 ]; do
  case $1 in
    on|off) modes+=("$1") ;;
    --soak) [ $# -ge 2 ] || usage; soak=$2; shift ;;
    --only) [ $# -ge 2 ] || usage; only=${2//,/ }; shift ;;
    -*) usage ;;
    *) [ -z "$engine" ] || usage; engine=$(cd "$1" && pwd -P) ;;
  esac
  shift
done
[ -n "$engine" ] || usage
[ ${#modes[@]} -gt 0 ] || modes=(on off)

cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
work=$(cd "$(mktemp -d "$cache/sync-test.XXXXXX")" && pwd -P)
prefixes=("$work/prefix" "$work/one/prefix" "$work/two/prefix")
# Every Windows program of this test, also Wine's own, such as services.exe. Their names
# don't say which prefix they are from, but the files they have open do.
programs() {
  local pids
  pids=$(pgrep -f '[.]exe' | paste -sd, - || true)
  [ -z "$pids" ] || lsof -a -p "$pids" -Fpn 2> /dev/null | awk -v work="$work/" '/^p/ { pid = substr($0, 2) } /^n/ && index($0, work) && !seen[pid]++ { print pid }' || true
}
stop() {
  local prefix
  for prefix in "${prefixes[@]}"; do
    [ -d "$prefix" ] || continue
    WINEPREFIX=$prefix "$engine/bin/wineserver" -k 2> /dev/null || true
    WINEPREFIX=$prefix "$engine/bin/wineserver" -w 2> /dev/null || true
  done
  programs | xargs kill -KILL 2> /dev/null || true
}
trap 'stop; rm -rf "$work"' EXIT
mkdir -p "$work/home" "$work/bin"
for arch in i686:32 x86_64:64; do
  "$cc/${arch%:*}-w64-mingw32-clang" -Wall -O2 -o "$work/bin/sync-${arch#*:}.exe" "$root/tests/programs/sync_stress.c" -lwinmm
done

# A scratch HOME keeps the new prefix from linking to your real folders.
export HOME=$work/home WINEPREFIX=$work/prefix WINEDEBUG=${WINEDEBUG:-err+all,fixme-all} WINEDLLOVERRIDES="mscoree,mshtml,appwiz.cpl=;winemenubuilder.exe=d"
failed=0
report() { echo "$1  $2"; [ "$1" = ok ] || failed=1; }
# macOS has no timeout command, so let perl's alarm stop a hung program.
limited() { perl -e 'alarm shift; exec @ARGV' "$@"; }
show() { tr -d '\r' < "$1" | sed "s/^/$2  /"; }
server_dir() { printf '/private/tmp/.wine-%d/server-%x-%x' "$(id -u)" $(stat -f '%d %i' "$WINEPREFIX"); }
count() { programs | wc -l | tr -d ' '; }

for mode in "${modes[@]}"; do
  if [ "$mode" = on ]; then unset WINEMSYNC; else export WINEMSYNC=0; fi
  "$engine/bin/wine" wineboot -i > /dev/null 2>&1
  "$engine/bin/wineserver" -w

  # The name that the server offers its memory under says whether it really is on.
  "$engine/bin/wineserver" -p60 2> "$work/server"
  if [ -s "$work/server" ]; then report FAIL "the server said: $(cat "$work/server")"; fi
  service=$(server_dir); service=wine-${service##*/server-}-msync
  case $(launchctl print "gui/$(id -u)" 2> /dev/null) in *"$service"*) now=on ;; *) now=off ;; esac
  if [ $now = "$mode" ]; then report ok "fast sync is $mode"; else report FAIL "fast sync is $now, not $mode"; fi

  for bits in 32 64; do
    status=0
    # shellcheck disable=SC2086
    limited 1200 "$engine/bin/wine" "$work/bin/sync-$bits.exe" $only > "$work/out" 2> "$work/err" || status=$?
    show "$work/out" "$mode $bits"
    [ $status = 0 ] || report FAIL "$mode $bits: exit status $status"
    if [ -n "$(grep -E 'err:|msync' "$work/err" | grep -vE 'winebth|winemenubuilder')" ]; then report FAIL "$mode $bits: errors"; sort "$work/err" | uniq -c | sort -rn | head -5; fi
  done
  stop

  # Nothing may stay behind when the server goes away under programs that wait. Without
  # fast sync, a program whose main thread sleeps doesn't notice that the server died.
  for signal in -k $([ "$mode" = off ] || echo -KILL); do
    for bits in 32 64; do "$engine/bin/wine" "$work/bin/sync-$bits.exe" soak 60 > "$work/soak-$bits" 2> /dev/null & done
    for _ in $(seq 100); do [ "$(cat "$work"/soak-?? | grep -c RUNNING)" = 2 ] && break; sleep 0.2; done
    sleep 2
    before=$(count)
    if [ $signal = -k ]; then "$engine/bin/wineserver" -k; else kill -KILL $(lsof -t "$(server_dir)/lock"); fi
    for _ in $(seq 50); do [ "$(count)" = 0 ] && break; sleep 0.1; done
    if [ "$before" -ge 4 ] && [ "$(count)" = 0 ]; then report ok "$mode: $before programs end when the server is stopped with $signal"
    else report FAIL "$mode: $(count) of $before programs are left after the server was stopped with $signal"; fi
    stop
    wait
  done

  # The other way round: programs that are killed from outside, all at once, while each
  # waits for news of another one. If the server went with them, it would lose what
  # programs had written to the registry in the last half minute.
  "$engine/bin/wineserver" -p60 2> "$work/server"
  server=$(lsof -t "$(server_dir)/lock")
  # In a shell of their own, which doesn't report that they were killed.
  for i in 1 2 3 4 5 6 7 8; do ("$engine/bin/wine" "$work/bin/sync-64.exe" watches > "$work/watches-$i" 2> /dev/null &); done
  for _ in $(seq 100); do [ "$(cat "$work"/watches-? | grep -c RUNNING)" = 8 ] && break; sleep 0.2; done
  before=$(count)
  programs | xargs kill -KILL
  sleep 1
  if [ "$before" -ge 16 ] && [ "$(lsof -t "$(server_dir)/lock")" = "$server" ]; then report ok "$mode: the server is still there after $before programs were killed at once"
  else report FAIL "$mode: the server is gone after $before programs were killed at once: $(cat "$work/server")"; fi
  stop

  # Two prefixes at once, whose programs use the same names, each in its own sandbox.
  for bottle in one two; do
    (
      if [ $bottle = one ]; then options=() bits=32; else options=(--internet) bits=64; fi
      "$root/tools/sandbox/sandboxed-wine" --engine "$engine" --run-dir "$work/$bottle" --read "$work/bin" ${options[@]+"${options[@]}"} -- wineboot -i > /dev/null 2>&1
      limited 120 "$root/tools/sandbox/sandboxed-wine" --engine "$engine" --run-dir "$work/$bottle" --read "$work/bin" ${options[@]+"${options[@]}"} \
        -- "$work/bin/sync-$bits.exe" processes killed abandoned < /dev/null 2>&1 | cat > "$work/$bottle.out"  # a sandboxed program can't write to this file itself
    ) &
  done
  wait
  for bottle in one two; do
    grep -E '^(ok|FAIL)' "$work/$bottle.out" > "$work/$bottle.checks" || true
    show "$work/$bottle.checks" "$mode, prefix $bottle"
    if grep -q FAIL "$work/$bottle.out" || [ "$(grep -c '^ok' "$work/$bottle.out")" != 3 ]; then report FAIL "$mode, prefix $bottle"; tail -5 "$work/$bottle.out"; fi
  done
  stop

  if [ "$soak" -gt 0 ]; then
    for bits in 32 64; do "$engine/bin/wine" "$work/bin/sync-$bits.exe" soak "$soak" > "$work/soak-$bits" 2> "$work/soak-$bits.err" & done
    wait
    for bits in 32 64; do
      show "$work/soak-$bits" "$mode $bits" | tail -2
      grep -q '^ok' "$work/soak-$bits" || report FAIL "$mode $bits: soak"
    done
    stop
  fi
done
exit $failed
