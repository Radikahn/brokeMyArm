#!/bin/bash
# Lets a real assistant use `bma mcp` the way a person would ask it to, and shows what
# it did: which tools it called, what failed, how much text came back and what it said.
#
# THIS USES YOUR OWN CLAUDE ACCOUNT, through the `claude` program. A task costs about as
# much as a short conversation. It doesn't say whether the answer was good: read it.
#
#   core/assistant-test.sh ENGINE_DIR OLD_ENGINE_DIR [--model MODEL] [TASK...]
#   core/assistant-test.sh --list
#
# Without TASK, it runs every task that opens no window. The others need a turn:
#
#   tools/test-turn core/assistant-test.sh ENGINE_DIR OLD_ENGINE_DIR --windows
#
# OLD_ENGINE_DIR is one with Wine 8.16, for the game that doesn't work with it. Games
# and transcripts go to $BMA_CACHE/assistant-test. The first run makes the games, which
# takes a few minutes. Delete the folder to make them again. A script answers the
# assistant's questions, so nothing waits for a person, and nothing touches your library.
set -euo pipefail

core=$(cd "$(dirname "$0")" && pwd -P)
[ "${1:-}" != --list ] || exec python3 -I "$core/assistant-test.py" --list
[ $# -ge 2 ] || { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(dirname "$core") engine=$(cd "$1" && pwd -P) old=$(cd "$2" && pwd -P)
shift 2
real=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$real/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
swift build --package-path "$core" --product bma >&2
bma=$(swift build --package-path "$core" --show-bin-path)/bma
work=$real/assistant-test
disk=/Volumes/TESTDisk gone=/Volumes/TESTOldDisk server=
cleanup() {
  [ -z "$server" ] || kill "$server" 2>/dev/null || true
  for one in "$disk" "$gone"; do [ ! -d "$one" ] || hdiutil detach "$one" -force -quiet || true; done
}
trap cleanup EXIT
export BMA_SANDBOX_TOOL=$root/tools/sandbox/sandboxed-wine
export BMA_CACHE=$work/cache BMA_RECIPES=$work/recipes BMA_BOTTLES=$work/library
unset BMA_APP

# A pretend game without a window. It's added with --window game, because Wine's desktop
# would be a window. What it does is decided when it's compiled.
game() { # folder name bits [compiler options]
  local out=$work/files/$1/$2.exe bits=$3; shift 3
  mkdir -p "$(dirname "$out")"
  "$cc/$bits-w64-mingw32-clang" -O2 -o "$out" "$core/assistant-test.c" "$@"
}
add() { "$bma" game add "$work/files/$1" --name "$1" --window game --engine "$(basename "$engine")" "${@:2}" >/dev/null; }

if [ ! -f "$work/ready" ]; then
  rm -rf "$work"
  mkdir -p "$work/cache/engines" "$work/files" "$work/recipes"
  # Copies, which take no space on APFS: an assistant can remove engines. The third one
  # isn't used by any game.
  for one in "$engine" "$old" "$real/engines/prebuilt-wine-11.23-dxmt-0.81"; do
    [ ! -d "$one" ] || cp -Rc "$one" "$work/cache/engines/"
  done
  cp -R "$root"/recipes/* "$work/recipes/"
  echo 'int moon_audio(void) { return 1; }' | "$cc/x86_64-w64-mingw32-clang" -x c -shared -o "$work/moonaudio.dll" -Wl,--out-implib,"$work/moonaudio.a" -
  game "Tiny Orbit" orbit x86_64 -DAUDIO "$work/moonaudio.a"
  game "Star Courier" courier x86_64 -DONLINE -lwinhttp
  game "Deep Miner" miner i686 -DNEW_WINE
  game "Moon Golf" golf x86_64 -DOPTIONS
  game "Talking Robot" robot x86_64 -DTALKS
  game "Galaxy Chess" chess x86_64
  dd if=/dev/urandom of="$work/files/Galaxy Chess/boards.dat" bs=1m count=300 2>/dev/null
  mkdir -p "$work/files/Pocket Pinball" "$work/files/Mods"
  "$cc/x86_64-w64-mingw32-clang" -O2 -mwindows -o "$work/files/Pocket Pinball/pinball.exe" "$root/tests/programs/window_d3d11.c" -ld3d11 -ldxgi -luuid -lgdi32 -luser32
  echo "faster robot" > "$work/files/Mods/faster.txt"

  for one in "Tiny Orbit" "Star Courier" "Talking Robot" "Galaxy Chess"; do add "$one"; done
  add "Moon Golf" -- -quality ultra
  "$bma" game add "$work/files/Deep Miner" --name "Deep Miner" --window game --engine "$(basename "$old")" >/dev/null
  # A game on a disk that isn't connected any more.
  hdiutil create -size 40m -fs APFS -volname "$(basename "$gone")" -quiet "$work/old.dmg"
  hdiutil attach -nobrowse -quiet "$work/old.dmg"
  game "Comet Racer" comet x86_64
  mkdir "$gone/Games"; cp -R "$work/files/Comet Racer" "$gone/Games/"; rm -r "$work/files/Comet Racer"
  "$bma" game add "$gone/Games/Comet Racer" --in-place --name "Comet Racer" --window game --engine "$(basename "$engine")" >/dev/null
  hdiutil detach "$gone" -quiet
  # The last run of this one is what the first task asks about.
  "$bma" game play "Tiny Orbit" >/dev/null 2>&1 || true
  "$bma" bottle create Moonbase --internet --engine "$(basename "$engine")" >/dev/null
  python3 -I "$core/assistant-test.py" --break "$work"
  "$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/moonbase.exe" "$core/assistant-test.c"
  for one in "$work"/library/*/data/prefix; do
    grep -q '"moonbase"' "$one/../../bottle.json" || continue
    mkdir -p "$one/drive_c/Program Files (x86)/Moonbase"
    cp "$work/moonbase.exe" "$one/drive_c/Program Files (x86)/Moonbase/"
  done
  hdiutil create -size 700m -fs APFS -volname "$(basename "$disk")" -quiet "$work/disk.dmg"
  touch "$work/ready"
fi

# The pretend launcher and what it downloads, from this Mac.
files=$work/server
if [ ! -d "$files" ]; then
  mkdir -p "$files/launcher/1" "$files/games/12/data"
  build() { "$cc/$1-w64-mingw32-clang" -O2 -mwindows -o "$2" "$root/tests/programs/moonbase.c" -lwinhttp -lbcrypt -ld3d11 -ldxgi -luuid -luser32 -ladvapi32; }
  build i686 "$files/launcher/1/moonbase.exe"
  build x86_64 "$files/launcher/1/moonweb.exe"
  cp "$files/launcher/1/moonbase.exe" "$files/launcher/1/moonservice.exe"
  cp "$files/launcher/1/moonbase.exe" "$work/files/MoonbaseSetup.exe"
  echo 1 > "$files/launcher/latest"
  "$cc/i686-w64-mingw32-clang" -O2 -o "$files/games/12/orbit.exe" "$root/tests/programs/orbit.c" -ld3d11 -ldxgi -luuid -lgdi32 -luser32
  dd if=/dev/urandom of="$files/games/12/data/level.bin" bs=1m count=8 2>/dev/null
  {
    printf 'name=Moon Lander\nfolder=Moon Lander\nprogram=orbit.exe\n'
    for file in orbit.exe data/level.bin; do
      printf 'file=%s|%s|%s\n' "${file//\//\\}" "$(stat -f %z "$files/games/12/$file")" "$(shasum -a 256 "$files/games/12/$file" | cut -d' ' -f1)"
    done
  } > "$files/games/12/list"
  mkdir "$work/certificates"
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/certificates/good.pem" -out "$work/certificates/good.crt" -days 30 -subj /CN=localhost 2>/dev/null
  cat "$work/certificates/good.crt" >> "$work/certificates/good.pem"
  for name in wrong-authority wrong-name expired; do cp "$work/certificates/good.pem" "$work/certificates/$name.pem"; done
fi
rm -f "$work/ports"
python3 -I "$root/tests/harness/launcher_server.py" "$files" "$work/certificates" "$work/ports" >/dev/null 2>&1 &
server=$!
for _ in $(seq 50); do [ -f "$work/ports" ] && break; sleep 0.1; done
mkdir -p "$work/recipes/moonbase"
cat > "$work/recipes/moonbase/launcher.json" <<JSON
{"version": 1, "id": "moonbase", "name": "Moonbase", "page": "https://moonbase.example/download",
 "installer": {"fileNames": ["MoonbaseSetup.exe"], "arguments": []},
 "programs": ["C:\\\\Program Files (x86)\\\\Moonbase\\\\moonbase.exe"],
 "arguments": [], "playArguments": ["-applaunch", "{id}"], "quitArguments": ["-shutdown"],
 "library": {"format": "steam", "folder": "C:\\\\Program Files (x86)\\\\Moonbase", "hidden": []},
 "browserArguments": {"moonweb.exe": "--in-process-gpu"}, "dllOverrides": {}, "environment": {},
 "registry": [{"key": "HKEY_CURRENT_USER\\\\Environment", "name": "MOONBASE_SERVER", "text": "http://127.0.0.1:$(awk '$1 == "http" { print $2 }' "$work/ports")"},
              {"key": "HKEY_CURRENT_USER\\\\Environment", "name": "MOONBASE_SECONDS", "text": "150"}]}
JSON
# A copy, so that a new build in the meantime doesn't change what is tested.
mkdir -p "$work/bin"
cp -f "$bma" "$(dirname "$bma")/bma-log" "$work/bin/"
[ -d "$disk" ] || hdiutil attach -nobrowse -quiet "$work/disk.dmg"
python3 -I "$core/assistant-test.py" "$work/bin/bma" "$work" "$disk" "$@"
