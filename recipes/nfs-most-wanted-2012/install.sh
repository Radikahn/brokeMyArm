#!/bin/bash
# Installs Need for Speed: Most Wanted (2012) from the owner's installer into a
# fresh Wine prefix, without running the installer's own program.
#
#   recipes/nfs-most-wanted-2012/install.sh SOURCE
#
# SOURCE is the .zip, or the directory that holds setup.exe, data0.bin and
# data2.bin. Nothing in it is changed. It stops if the game directory already has
# files in it, so a second run can't overwrite a game you have changed.
#
# The installer is Inno Setup 5.2.4 with FreeArc archives. Its program crashes
# under Rosetta 2 (see README.md), so this does by hand what its script does:
#   1. copies the files stored in setup.exe to the game directory (innoextract)
#   2. unpacks data0.bin, then data2.bin, over them with the installer's own
#      unarc.dll, driven by unarc-helper.c inside the sandbox
# It skips the installer's optional redistributables, shortcuts and uninstaller.
#
# Needs: innoextract (brew install innoextract) and about 14 GB of free space
# (4 GB for a copy of the installer, 5.6 GB for the game, and room to unpack).
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
. "$(dirname "$0")/common.sh"
command -v innoextract >/dev/null || { echo "install.sh: innoextract not found (brew install innoextract)" >&2; exit 69; }
check_prefix_engine

mkdir -p "$logs"
log=$logs/install.log
: > "$log"
say() { echo "$@" | tee -a "$log" >&2; }

real_folders "$game"
if [ -d "$game" ] && [ -n "$(ls -A "$game")" ]; then
  say "install.sh: $game already has files in it."
  say "Move it away or delete it, then run this again."
  exit 73
fi

# 1. Find the three installer files, unzipping a copy if we were given the archive.
if [ -f "$1" ]; then
  if [ ! -f "$home/installer/NFS Most Wanted 2012/data0.bin" ]; then
    say "unzipping $(basename "$1")"
    rm -rf "$home/installer.part"
    mkdir -p "$home/installer.part"
    unzip -q "$1" -d "$home/installer.part"
    rm -rf "$home/installer"
    mv "$home/installer.part" "$home/installer"
  fi
  src=$home/installer/NFS\ Most\ Wanted\ 2012
else
  src=$(cd "$1" && pwd -P)
fi
for f in setup.exe data0.bin data2.bin; do
  [ -f "$src/$f" ] || { say "install.sh: $src/$f is missing"; exit 66; }
done

# 2. The files stored in setup.exe itself: app/ (game files) and tmp/ (unarc.dll).
say "reading setup.exe"
rm -rf "$home/setup-files"
mkdir -p "$home/setup-files"
innoextract --silent --output-dir "$home/setup-files" "$src/setup.exe" >>"$log" 2>&1
[ -f "$home/setup-files/tmp/unarc.dll" ] || { say "install.sh: setup.exe has no unarc.dll"; exit 65; }

# 3. Build the helper next to unarc.dll. Scripts and tools stay out of the
#    directories that hold files from the installer.
mkdir -p "$tools"
"$cc" -O2 -Wall -o "$tools/unarc-helper.exe" "$recipe/unarc-helper.c"
cp "$home/setup-files/tmp/unarc.dll" "$tools/unarc.dll"

# 4. A fresh prefix, made inside the sandbox. The game lives beside it.
export WINEDEBUG=${WINEDEBUG:--all}
ensure_prefix

# 5. What the installer's [Files] section copies. The game directory is empty
#    and nothing has run in it yet, so this can't be led anywhere else.
say "copying the files stored in setup.exe"
cp -R "$home/setup-files/app/." "$game/"

# 6. What the installer's script unpacks, in its order, with its options.
for archive in data0.bin data2.bin; do
  say "unpacking $archive"
  out=$logs/unpack-$archive.log
  "$sandbox" --engine "$engine" --run-dir "$run" --read "$src" --read "$tools" -- \
    "Z:$tools/unarc-helper.exe" "Z:$tools/unarc.dll" x -o+ "-dp$game_dir_win\\" "Z:$src/$archive" 2>>"$log" |
    tr -d '\r' | tee "$out" >&2 || true
  tail -1 "$out" | grep -q '^FreeArcExtract returned 0,' || { say "install.sh: unpacking $archive failed, see $out and $log"; stop_wine; exit 1; }
done
stop_wine

say "installed: $game ($(du -sh "$game" | cut -f1))"
say "next: recipes/nfs-most-wanted-2012/play.sh"
