#!/bin/bash
# Tests games on another disk with a real engine. A small disk image stands in for an
# external disk: games are copied to it, played where they are, installed on it and
# moved and removed again, with and without the sandbox. Moves are also killed halfway,
# and the disk is disconnected.
#
#   tools/test-turn core/folders-test.sh ENGINE_DIR [apfs|exfat|fat]
#
# The default is APFS, which runs everything. exFAT and FAT only check what differs there:
# copying, moving, and recognising a folder again after the disk was disconnected.
#
# Opens small windows for a few seconds each. The programs make no sound.
set -euo pipefail

[ $# -eq 1 ] || [ $# -eq 2 ] || { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
core=$(cd "$(dirname "$0")" && pwd -P)
root=$(dirname "$core")
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
case ${2:-apfs} in apfs) fs=APFS ;; exfat) fs=ExFAT ;; fat) fs='MS-DOS FAT32' ;; *) echo "Unknown format: $2" >&2; exit 64 ;; esac
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin

swift build --package-path "$core" --product bma >&2
bma=$(swift build --package-path "$core" --show-bin-path)/bma

work=$(mktemp -d "$cache/folders test.XXXXXX")
disk=$work/disk
mounted=''
cleanup() {
  for prefix in "$work"/bottles/*/data/prefix; do
    [ ! -d "$prefix" ] || { WINEPREFIX=$prefix "$engine/bin/wineserver" -k; WINEPREFIX=$prefix "$engine/bin/wineserver" -w; } 2>/dev/null || true
  done
  # Never delete into a disk that is still attached.
  if [ -n "$mounted" ] && ! hdiutil detach -quiet -force "$disk"; then
    echo "The test disk is still attached at $disk. Detach it, then delete $work." >&2
    return
  fi
  rm -rf "${work:?}"
}
trap cleanup EXIT
mkdir -p "$work/cache/engines" "$work/bin" "$work/disc" "$disk"
ln -s "$engine" "$work/cache/engines/"
export BMA_CACHE=$work/cache BMA_BOTTLES=$work/bottles

"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/drive.exe" "$root/tests/probes/probe_drive.c"
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/disc/setup.exe" "$root/tests/probes/probe_installer.c" -lole32 -lshell32 -luuid
printf '#include <windows.h>\nint main(void) { Sleep(INFINITE); }\n' | "$cc/x86_64-w64-mingw32-clang" -x c -o "$work/bin/sleep.exe" -
cp "$work/bin/sleep.exe" "$work/disc/payload.bin"
printf 'D:\n' > "$work/disc/into.txt"
mkdir "$work/disc on C"
cp "$work/disc/setup.exe" "$work/disc/payload.bin" "$work/disc on C/"
# A game that looks for itself where its installer put it.
"$cc/x86_64-w64-mingw32-clang" -x c -o "$work/bin/place.exe" - <<'END'
#include <windows.h>
#include <stdio.h>
int main(void) {
    WIN32_FIND_DATAA found;
    HANDLE list = FindFirstFileA("C:\\Program Files\\Test Game\\bin\\*.exe", &found);
    HANDLE file = CreateFileA("C:\\Program Files\\Test Game\\save.dat", GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    printf("found %s, %s\n", list == INVALID_HANDLE_VALUE ? "nothing" : found.cFileName, file == INVALID_HANDLE_VALUE ? "can't save" : "saved");
    return 0;
}
END

hdiutil create -quiet -size 700m -fs "$fs" -volname BMATEST "$work/disk.dmg"
attach() { hdiutil attach -quiet -nobrowse -mountpoint "$disk" "$work/disk.dmg"; mounted=1; }
attach
mkdir "$disk/copies" "$disk/moved" "$disk/own" "$disk/open" "$disk/installed" "$disk/own/TEST do not play in place"
cp "$work/bin/sleep.exe" "$disk/own/TEST do not play in place/play.exe"
for name in boxed open; do
  mkdir -p "$work/source/TEST do not play $name"
  cp "$work/bin/sleep.exe" "$work/source/TEST do not play $name/play.exe"
done

failed=0
# expect NAME EXIT_CODE TEXT COMMAND...: checks the exit code and that the output has TEXT.
expect() {
  local name=$1 code=$2 text=$3 status=0
  shift 3
  perl -e 'alarm shift; exec @ARGV' 90 "$@" > "$work/out" 2>&1 < /dev/null || status=$?
  if [ "$status" -eq "$code" ] && grep -qF -- "$text" "$work/out"; then
    echo "PASS  $name (exit $status)"
  else
    echo "FAIL  $name (exit $status, wanted $code with \"$text\")"
    sed 's/^/      /' "$work/out"
    failed=1
  fi
}
check() { # NAME COMMAND...
  local name=$1
  shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; failed=1; fi
}
plays() { # NAME GAME: starts it, sees that it stays running, and stops it
  local player state=1
  "$bma" game play "$2" > "$work/play" 2>&1 &
  player=$!
  for _ in $(seq 150); do
    "$bma" game list | grep -q "^$2 *running " && { state=0; break; }
    sleep 0.2
  done
  sleep 2
  [ $state -ne 0 ] || "$bma" game list | grep -q "^$2 *running " || state=1
  check "$1" test $state -eq 0
  [ $state -eq 0 ] || sed 's/^/      /' "$work/play"
  "$bma" stop "$2" > /dev/null 2>&1 || true
  wait "$player" 2>/dev/null || true
}

none() { [ -z "$(find "$@" -name '.bma-*' -print -quit)" ]; }
# killed NAME GAME BIG_FILE ARGUMENTS...: kills a move while it copies. The game has to stay where it was.
killed() {
  local name=$1 game=$2 big=$3 mover half=''
  shift 3
  "$bma" game move "$game" "$@" > "$work/out" 2>&1 &
  mover=$!
  for _ in $(seq 2000); do
    half=$(find "$disk/moved" "$work"/bottles/*/data/prefix/drive_c/Games -maxdepth 1 -name '.bma-*' -print -quit 2>/dev/null) || true
    [ -z "$half" ] || break
    sleep 0.01
  done
  sleep 0.05
  kill -9 $mover 2>/dev/null || true
  wait $mover 2>/dev/null || true
  check "$name: killed while it copied" test -n "$half" -a -e "$half" -a -f "$big"
}
moves() { # The same on every format, with the game "TEST do not play boxed" on the disk
  local game='TEST do not play boxed' c
  local old="$disk/copies/$game" new="$disk/moved/$game"
  # Big enough to be caught halfway.
  dd if=/dev/urandom of="$old/level.pak" bs=1m count=150 2>/dev/null
  local sum
  sum=$(shasum < "$old/level.pak")
  whole() { [ "$(shasum < "$1/level.pak")" = "$sum" ] && [ -f "$1/play.exe" ]; }

  expect "moving it to another folder of the disk" 0 "takes no space" "$bma" game move "$game" --to "$disk/moved"
  check "it's there, whole, and not in the old place" whole "$new"
  check "with nothing else" test ! -e "$old" -a "$(ls "$disk/moved")" = "$game"

  killed "into the bottle" "$game" "$new/level.pak" --to-bottle
  check "the game is still whole" whole "$new"
  expect "moving it into the bottle" 0 "Moved" "$bma" game move "$game" --to-bottle
  c=$(find "$work/bottles" -path "*/drive_c/Games/$game")
  check "it's in the bottle, whole, and not on the disk" whole "$c"
  check "without the hidden files of other disks" test -z "$(find "$c" -name '._*')"
  check "and nothing is left of either try" none "$disk/moved" "$work/bottles"
  check "the disk has only the empty folder" test -z "$(ls "$disk/moved")"

  killed "onto the disk" "$game" "$c/level.pak" --to "$disk/moved"
  check "the game in the bottle is still whole" whole "$c"
  hdiutil detach -quiet "$disk" && mounted=''
  expect "it's listed without the disk" 0 "C:\\Games\\$game" "$bma" game list
  attach
  expect "moving it onto the disk" 0 "Moved" "$bma" game move "$game" --to "$disk/moved"
  check "it's on the disk, whole" whole "$new"
  check "and gone from the bottle" test ! -e "$c"
  check "nothing is left of either try" none "$disk/moved" "$work/bottles"
}

id=$(basename "$engine")
if [ "$fs" != APFS ]; then
  game='TEST do not play boxed' copy="$disk/copies/TEST do not play boxed"
  eject() { hdiutil detach -quiet "$disk" && mounted=''; }
  add() { expect "$1" 0 "Added \"$game\"" "$bma" game add "$work/source/$game" --name "$game" --copy-to "$disk/copies" --engine "$id"; }
  add "a game is copied to the $fs disk"
  check "it has its name, with no temporary folder left" test -f "$copy/play.exe" -a -z "$(find "$disk/copies" -name '.bma-*')"
  eject; attach
  expect "after connecting again its folder is still ours" 0 "Deleted" "$bma" game remove "$game" --delete-files
  check "and is gone" test ! -e "$copy"

  add "it is copied for moving"
  moves
  expect "a moved game is ours to delete" 0 "Deleted" "$bma" game remove "$game" --delete-files

  add "it is copied again"
  eject; attach
  mv "$copy" "$copy moved" && mkdir "$copy" && touch "$copy/theirs"
  expect "a folder that took its place is not deleted" 1 "won't delete them" "$bma" game remove "$game" --delete-files
  check "it is still there" test -f "$copy/theirs"

  # FAT may give a new folder the number that a deleted one had.
  rm -rf "${copy:?}" "${copy:?} moved"
  eject; attach
  mkdir "$copy" && touch "$copy/theirs"
  expect "a folder made after it was deleted is not deleted" 1 "won't delete them" "$bma" game remove "$game" --delete-files
  check "it is still there" test -f "$copy/theirs"
  exit $failed
fi
boxed='TEST do not play boxed' open='TEST do not play open' place='TEST do not play in place' installed='TEST do not play installed'

expect "a sandboxed game is copied to the disk" 0 "Added \"$boxed\"" "$bma" game add "$work/source/$boxed" --name "$boxed" --copy-to "$disk/copies" --engine "$id"
check "its files are on the disk" test -f "$disk/copies/$boxed/play.exe"
plays "it plays there in the sandbox" "$boxed"
expect "the drive works in the sandbox" 0 "ok    the folder can be deleted" "$bma" run "$boxed" "$work/bin/drive.exe" -- D

moves
plays "it plays after moving" "$boxed"

expect "a game is copied for a bottle without the sandbox" 0 "Added \"$open\"" "$bma" game add "$work/source/$open" --name "$open" --copy-to "$disk/open" --no-sandbox --engine "$id"
plays "it plays there without the sandbox" "$open"
expect "the drive works without the sandbox" 0 "ok    the folder can be deleted" "$bma" run "$open" "$work/bin/drive.exe" -- D
expect "one folder can't serve both" 1 "runs without the sandbox" "$bma" game add "$work/source/$boxed" --name "TEST mixed" --copy-to "$disk/open" --engine "$id"

expect "a game is added where it is" 0 "Added \"$place\"" "$bma" game add "$disk/own/$place" --name "$place" --in-place --engine "$id"
plays "it plays where it is" "$place"
expect "its files are not ours to delete" 1 "won't delete them" "$bma" game remove "$place" --delete-files
check "so they are still there" test -f "$disk/own/$place/play.exe"

expect "an installer installs to the disk" 0 'D:\Test Game\bin\play.exe' "$bma" game install "$work/disc/setup.exe" --name "$installed" --folder "$disk/installed" --engine "$id"
check "the installed files are on the disk" test -f "$disk/installed/Test Game/bin/play.exe"
plays "the installed game plays" "$installed"

expect "an installer installs to C:" 0 'C:\Program Files\Test Game\bin\play.exe' "$bma" game install "$work/disc on C/setup.exe" --name "TEST do not play on C" --engine "$id"
expect "its game moves to the disk" 0 "Moved" "$bma" game move "TEST do not play on C" --to "$disk/moved"
plays "it plays there" "TEST do not play on C"
expect "and is still where its installer put it" 0 "found play.exe, saved" "$bma" run "TEST do not play on C" "$work/bin/place.exe"
check "which is on the disk" test -f "$disk/moved/Test Game/save.dat"
expect "it moves back" 0 "Moved" "$bma" game move "TEST do not play on C" --to-bottle
plays "it plays in the bottle" "TEST do not play on C"
expect "a game that is where it was added moves, and its folder stays" 0 "The old copy is still in" "$bma" game move "$place" --to-bottle
check "both are there" test -f "$disk/own/$place/play.exe" -a -n "$(find "$work/bottles" -path "*/Games/$place/play.exe")"
expect "one installed on the disk can't lose its path" 1 "its installer wrote down" "$bma" game move "$installed" --to-bottle

hdiutil detach -quiet "$disk" && mounted=''
gone="the folder isn't there"
expect "the drive is listed as missing" 0 "$gone" "$bma" folder list "$boxed"
expect "playing without the disk says why" 125 "$gone" "$bma" game play "$boxed"
expect "so does an installed game" 125 "$gone" "$bma" game play "$installed"
expect "deleting files without the disk says why" 1 "$gone" "$bma" game remove "$boxed" --delete-files
expect "adding to a disk that is gone says why" 1 "there is no such folder" "$bma" game add "$work/source/$boxed" --name "TEST gone" --copy-to "$disk/copies" --engine "$id"

attach
plays "after connecting the disk again the game plays" "$boxed"
expect "removing with its files" 0 "Deleted" "$bma" game remove "$boxed" --delete-files
check "the files are gone" test ! -e "$disk/moved/$boxed"
check "the folder it was in stays" test -d "$disk/moved"
expect "removing without its files" 0 "Its files are still in" "$bma" game remove "$open"
check "they stay" test -f "$disk/open/$open/play.exe"

exit $failed
