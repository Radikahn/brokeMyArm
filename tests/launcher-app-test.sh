#!/bin/bash
# Goes through a launcher the way a person does, through `bma`: install it with a
# games folder on another disk, list its games, play one, quit the game and then
# the launcher. The launcher is our pretend one, tests/programs/moonbase.c.
#
#   tools/test-turn tests/launcher-app-test.sh ENGINE_DIR [--no-sandbox]
#
# All of it runs in the sandbox with internet, or with --no-sandbox without one.
#
# The engine has to be in $BMA_CACHE/engines and have browser switches. Opens small
# windows, so take a turn for it. Needs the compiler that
# tools/fetch-prebuilt-engine.sh installs. Nothing reaches the internet.
set -euo pipefail

case $#-${2:-} in 1-|2---no-sandbox) ;; *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64 ;; esac
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
swift build --package-path "$root/core" >/dev/null
bma=$(swift build --package-path "$root/core" --show-bin-path)/bma
work=$(mktemp -d "$cache/launcher-app-test.XXXXXX")
volume=BMALauncherTest$$
disk=/Volumes/$volume
export BMA_BOTTLES=$work/bottles BMA_RECIPES=$work/recipes
server= bottle=Moonbase no_sandbox=${2:-}
end() {
  "$bma" stop "$bottle" >/dev/null 2>&1 || true
  [ -z "$server" ] || { kill "$server" && wait "$server"; } 2>/dev/null || true
  pkill -KILL -f 'Moonbase[^/]moon|common[^/]Tiny Orbit' || true
  if [ -d "$disk" ]; then hdiutil detach "$disk" -quiet || hdiutil detach "$disk" -force -quiet || true; fi
  if [ -n "${KEEP:-}" ]; then echo "kept $work"; else rm -rf "$work"; fi
}
trap end EXIT

src=$root/tests/programs files=$work/files
mkdir -p "$work/download" "$files/launcher/1" "$files/games/12/data" "$work/recipes/moonbase"
build() { "$cc/$1-w64-mingw32-clang" -O2 -mwindows -o "$2" "$src/moonbase.c" -lwinhttp -lbcrypt -ld3d11 -ldxgi -luuid -luser32 -ladvapi32; }
build i686 "$files/launcher/1/moonbase.exe"
cp "$files/launcher/1/moonbase.exe" "$files/launcher/1/moonservice.exe"
build x86_64 "$files/launcher/1/moonweb.exe"
cp "$files/launcher/1/moonbase.exe" "$work/download/MoonbaseSetup.exe"
echo 1 > "$files/launcher/latest"
"$cc/i686-w64-mingw32-clang" -O2 -o "$files/games/12/orbit.exe" "$src/orbit.c" -ld3d11 -ldxgi -luuid -lgdi32 -luser32
dd if=/dev/urandom of="$files/games/12/data/level.bin" bs=1m count=8 2>/dev/null
{
  printf 'name=Tiny Orbit\nfolder=Tiny Orbit\nprogram=orbit.exe\n'
  for file in orbit.exe data/level.bin; do
    path=$files/games/12/$file
    printf 'file=%s|%s|%s\n' "${file//\//\\}" "$(stat -f %z "$path")" "$(shasum -a 256 "$path" | cut -d' ' -f1)"
  done
} > "$files/games/12/list"

mkdir "$work/certificates"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/certificates/good.pem" -out "$work/certificates/good.crt" -days 2 -subj /CN=localhost 2>/dev/null
cat "$work/certificates/good.crt" >> "$work/certificates/good.pem"
for name in wrong-authority wrong-name expired; do cp "$work/certificates/good.pem" "$work/certificates/$name.pem"; done
python3 -I "$root/tests/harness/launcher_server.py" "$files" "$work/certificates" "$work/ports" &
server=$!
for _ in $(seq 50); do [ -f "$work/ports" ] && break; sleep 0.1; done
[ -f "$work/ports" ] || { echo "the test server didn't start" >&2; exit 1; }
url=http://127.0.0.1:$(awk '$1 == "http" { print $2 }' "$work/ports")

# The variables are in the registry, because the sandbox drops those of ours.
cat > "$work/recipes/moonbase/launcher.json" <<JSON
{"version": 1, "id": "moonbase", "name": "Moonbase", "page": "https://moonbase.example/download",
 "installer": {"fileNames": ["MoonbaseSetup.exe"], "arguments": []},
 "programs": ["C:\\\\Program Files (x86)\\\\Moonbase\\\\moonbase.exe"],
 "arguments": [], "playArguments": ["-applaunch", "{id}"], "quitArguments": ["-shutdown"],
 "library": {"format": "steam", "folder": "C:\\\\Program Files (x86)\\\\Moonbase", "hidden": []},
 "browserArguments": {"moonweb.exe": "--in-process-gpu"}, "dllOverrides": {},
 "environment": {},
 "registry": [{"key": "HKEY_CURRENT_USER\\\\Environment", "name": "MOONBASE_SERVER", "text": "$url"},
              {"key": "HKEY_CURRENT_USER\\\\Environment", "name": "MOONBASE_SECONDS", "text": "60"}]}
JSON

hdiutil create -size 100m -fs APFS -volname "$volume" -quiet "$work/disk.dmg"
hdiutil attach -nobrowse -quiet "$work/disk.dmg"

failed=0
# "grep -q" reads from a variable here, not from a pipe: it stops at the first match, and
# pipefail then calls it a failure when the program before it wanted to write more.
check() { local name=$1; shift; if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; failed=1; fi; }
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
games() { limit 20 "$bma" launcher games "$bottle" 2>&1 || true; }
wait_games() { # pattern [seconds]
  for _ in $(seq $((${2:-30} * 2))); do grep -q -- "$1" <<< "$(games)" && return; sleep 0.5; done
  return 1
}
moonbase='C:\Program Files (x86)\Moonbase\moonbase.exe'
log() { cat "$BMA_BOTTLES"/*/data/prefix/drive_c/moonbase.log 2>/dev/null || true; }
logged() { for _ in $(seq $((${2:-30} * 5))); do grep -qF "$1" <<< "$(log)" && return; sleep 0.2; done; return 1; }

check "bma installs the launcher with its games folder" \
  limit 90 "$bma" launcher install moonbase "$work/download/MoonbaseSetup.exe" --games-folder "$disk/Games" --engine "$(basename "$engine")" $no_sandbox
check "the launcher runs" wait_games "Moonbase: running"
if [ -z "$no_sandbox" ]; then
  contained() { grep -q "running (sandbox, internet)" <<< "$("$bma" bottle list)"; }
  check "it runs in the sandbox with internet" contained
fi
check "its browser draws" logged "page drawn from its own process: ok"
limit 30 "$bma" run "$bottle" "$moonbase" -- -library 'D:\Moonbase Library' >/dev/null 2>&1 || true
check "it uses the games folder" logged 'library 1 is D:\Moonbase Library, with free space'
limit 30 "$bma" run "$bottle" "$moonbase" -- -install 12 1 >/dev/null 2>&1 || true
check "the game is listed as ready" wait_games "Tiny Orbit  *ready"
check "the game is on the other disk" test -f "$disk/Games/Moonbase Library/steamapps/common/Tiny Orbit/orbit.exe"
limit 30 "$bma" launcher play "$bottle" "Tiny Orbit" >/dev/null 2>&1 || true
check "the launcher starts the game" wait_games "Tiny Orbit  *running"
limit 30 "$bma" launcher quit "$bottle" --game "Tiny Orbit" || true
check "the game ends" wait_games "Tiny Orbit  *ready"
check "the launcher still runs" wait_games "Moonbase: running" 5
# A window of its own: Wine then draws the game on a screen of that size.
limit 30 "$bma" launcher window "$bottle" "Tiny Orbit" 1024x768 || true
limit 30 "$bma" launcher play "$bottle" "Tiny Orbit" >/dev/null 2>&1 || true
check "and runs in it" wait_games "Tiny Orbit  *running"
check "with a window of its own, the game sees a screen of that size" logged "orbit: the screen is 1024x768"
limit 30 "$bma" launcher quit "$bottle" --game "Tiny Orbit" || true
check "and that game ends too" wait_games "Tiny Orbit  *ready"
limit 30 "$bma" launcher quit "$bottle" || true
check "the launcher quits" wait_games "Moonbase: not running"
if grep -q '"cross-process-windows"' "$engine/engine.json"; then
  limit 30 "$bma" launcher browser "$bottle" separate-process || true
  limit 30 "$bma" launcher open "$bottle" >/dev/null 2>&1 || true
  check "without switches, its browser draws from a second process" logged "page drawn from a second process: ok"
  limit 30 "$bma" launcher quit "$bottle" || true
  check "and the launcher quits again" wait_games "Moonbase: not running"
fi
[ "$failed" = 0 ] || { echo "--- moonbase.log"; log; echo "--- bma logs"; "$bma" logs "$bottle" 2>&1 | tail -40; echo "--- games"; games; }
exit $failed
