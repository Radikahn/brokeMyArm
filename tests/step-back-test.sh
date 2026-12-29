#!/bin/bash
# Whether a game launcher steps back while a game is in front, and is back as soon as it
# isn't: the engine's feature "launchers-step-back".
#
#   tools/test-turn tests/step-back-test.sh ENGINE_DIR [--sandbox]
#
# Opens small windows for about half a minute, so take a turn for it. The launcher is
# tests/programs/front.c. --sandbox runs it in the one that lets programs use the internet.
# It looks at the priorities that macOS gives the launcher's threads, so it works on a busy
# Mac too. How much of it ran on the fast cores is only printed.
#
# Prints PASS or FAIL per check and exits 1 if any failed.
set -euo pipefail

[ $# -ge 1 ] || { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
sandbox=${2:-}
case $sandbox in ''|--sandbox) ;; *) exit 64 ;; esac
grep -q '"launchers-step-back"' "$engine/engine.json" 2>/dev/null || { echo "KNOWN launchers don't step back on this engine"; exit 0; }
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
work=$(mktemp -d "$cache/step-back-test.XXXXXX")
work=$(cd "$work" && pwd -P)
run=$work/run
end() {
  WINEPREFIX=$run/prefix "$engine/bin/wineserver" -k 2>/dev/null || true
  WINEPREFIX=$run/prefix "$engine/bin/wineserver" -w 2>/dev/null || true
  pkill -KILL -f 'step-back[^/]moon' || true
  if [ -n "${KEEP:-}" ]; then echo "kept $work"; else rm -rf "$work"; fi
}
trap end EXIT

mkdir -p "$run/prefix" "$run/home" "$run/tmp"
"$cc/x86_64-w64-mingw32-clang" -O2 -mwindows -o "$work/front.exe" "$root/tests/programs/front.c" -luser32
clang -O2 -o "$work/cores" "$root/tests/programs/cores.c"

export HOME=$run/home TMPDIR=$run/tmp WINEPREFIX=$run/prefix WINEDEBUG=${WINEDEBUG:-fixme-all}
export WINEDLLOVERRIDES="appwiz.cpl=;winemenubuilder.exe=d;winedbg.exe=d"
if [ -n "$sandbox" ]; then start=("$root/tools/sandbox/sandboxed-wine" --internet --engine "$engine" --run-dir "$run" --)
else start=("$engine/bin/wine"); fi
wine() { perl -e 'alarm shift; exec @ARGV' 60 "${start[@]}" "$@" </dev/null 2>&1 | cat >> "$work/wine.log"; }
wine wineboot --init
wine reg add 'HKCU\Software\Wine\AppDefaults\moonlauncher.exe' /v StepsBack /d y /f
folder=$run/prefix/drive_c/step-back
mkdir "$folder"
cp "$work/front.exe" "$folder/moonlauncher.exe"
cp "$work/front.exe" "$folder/moongame.exe"
cp "$work/front.exe" "$folder/moonsay.exe"
launcher='C:\step-back\moonlauncher.exe' game='C:\step-back\moongame.exe'

failed=0
expect() { # name back|normal
  local priority all fast pid good=
  sleep 1.5
  pid=$(pgrep -f 'step-back[^/]moonlauncher[.]exe' | head -1)
  read -r priority all fast < <("$work/cores" "$pid" 3)
  case $2 in back) [ "$priority" -le 20 ] && [ "$priority" -gt 0 ] && good=1 ;; normal) [ "$priority" -ge 31 ] && good=1 ;; esac
  if [ -n "$good" ]; then echo "PASS  $1"; else echo "FAIL  $1"; failed=1; fi
  echo "      priority $priority, $all% of a core, $fast% on the fast ones, 5 ms sleeps late by (average, worst, number): $(tr -d '\r' < "$run/prefix/drive_c/late.txt")"
}
say() { wine 'C:\step-back\moonsay.exe' say "$1"; }
# macOS slows down a program itself (App Nap) when nobody has looked at it for a while, sometimes
# after only 35 seconds. That looks like stepping back, but its 5 ms sleeps end 20 ms late, too.
# So no launcher here runs for longer than half a minute.
start_launcher() { wine "$launcher" launcher & sleep 3; }

start_launcher
expect "the launcher runs normally by itself" normal
wine "$game" game & sleep 2
expect "it steps back when a game opens" back
say launcher
expect "it's back while someone looks at it" normal
say game
expect "it steps back again when they return to the game" back
say end-game
expect "it's back when the game has ended" normal
say end
start_launcher
wine explorer /desktop=TEST-do-not-play,640x480 "$game" game & sleep 4
expect "it steps back for a game in a window of its own" back
pkill -f 'step-back[^/]moongame[.]exe' || true
expect "it's back when that game is killed" normal
say end
exit $failed
