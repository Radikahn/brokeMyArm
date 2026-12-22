#!/bin/bash
# Tests games on another disk with a real engine. A small disk image stands in for an
# external disk: games are copied to it, played where they are, installed on it and
# removed again, with and without the sandbox. Then the disk is disconnected.
#
#   tools/test-turn core/folders-test.sh ENGINE_DIR [apfs|exfat|fat]
#
# The default is APFS, which runs everything. exFAT and FAT only check what differs there:
# copying, and recognising a folder again after the disk was disconnected.
#
# Opens small windows for a few seconds each. The programs make no sound.
set -euo pipefail

[ $# -eq 1 ] || [ $# -eq 2 ] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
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

hdiutil create -quiet -size 300m -fs "$fs" -volname BMATEST "$work/disk.dmg"
attach() { hdiutil attach -quiet -nobrowse -mountpoint "$disk" "$work/disk.dmg"; mounted=1; }
attach
mkdir "$disk/copies" "$disk/own" "$disk/open" "$disk/installed" "$disk/own/TEST do not play in place"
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
check "the files are gone" test ! -e "$disk/copies/$boxed"
check "the folder it was copied to stays" test -d "$disk/copies"
expect "removing without its files" 0 "Its files are still in" "$bma" game remove "$open"
check "they stay" test -f "$disk/open/$open/play.exe"

exit $failed
