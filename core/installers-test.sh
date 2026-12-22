#!/bin/bash
# Checks with a real engine, through bma: installers made with common tools, in
# the sandbox (7-Zip's official .exe, its own installer, and .msi, for Windows
# Installer; 7-Zip is free software), an installer that sits in Downloads, and a
# game that makes its own window ("let the game decide"). The windows are clicked
# through by tests/programs/press_buttons.c from inside Wine.
#
#   tools/test-turn core/installers-test.sh ENGINE_DIR
#
# Everything it creates goes in a temporary directory.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
core=$(cd "$(dirname "$0")" && pwd -P)
root=$(dirname "$core")
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin

fetch() { # url sha256
  local file=$cache/downloads/${1##*/}
  if [ ! -f "$file" ]; then
    mkdir -p "$cache/downloads"
    curl -fsSL -o "$file.part" "$1"
    mv "$file.part" "$file"
  fi
  if [ "$(shasum -a 256 "$file" | cut -d' ' -f1)" != "$2" ]; then
    echo "$file doesn't match its SHA-256. Delete it and try again." >&2
    exit 1
  fi
  echo "$file"
}
releases=https://github.com/ip7z/7zip/releases/download/26.06
exe=$(fetch $releases/7z2606-x64.exe 9b697f65ecc2d9b0152f5ee96d72dde522a7827690349d9307935dacf40f42ec)
msi=$(fetch $releases/7z2606-x64.msi 6dc822569e777d9a3ecd5ffcbc22b55600af87e6c5d9810a64e8566cf5a4af9f)

swift build --package-path "$core" --product bma >&2
bma=$(swift build --package-path "$core" --show-bin-path)/bma

work=$(mktemp -d "$cache/bma installers.XXXXXX")
cleanup() {
  for prefix in "$work"/bottles/*/data/prefix "$work"/bottles/.*/data/prefix; do
    [ ! -d "$prefix" ] || WINEPREFIX=$prefix "$engine/bin/wineserver" -k 2>/dev/null || true
  done
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/cache/engines" "$work/bin" "$work/disc-exe" "$work/disc-msi"
ln -s "$engine" "$work/cache/engines/"
export BMA_CACHE=$work/cache BMA_BOTTLES=$work/bottles
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/press.exe" "$root/tests/programs/press_buttons.c" -luser32
cp "$exe" "$work/disc-exe/setup.exe"
cp "$msi" "$work/disc-msi/setup.msi"
# The bottle's Wine server is the installer's, so it can read what the installer
# can and no more: the clicker goes next to each installer.
cp "$work/bin/press.exe" "$work/disc-exe/"
cp "$work/bin/press.exe" "$work/disc-msi/"

failed=0
for kind in exe msi; do
  name="TEST 7-Zip $kind"
  perl -e 'alarm shift; exec @ARGV' 240 "$bma" game install "$work/disc-$kind/setup.$kind" --name "$name" \
    --engine "$(basename "$engine")" > "$work/install" 2>&1 < /dev/null &
  install=$!
  # The bottle appears once Windows has been set up in it.
  for _ in $(seq 120); do
    "$bma" bottle list 2>/dev/null | grep -qF "$name" && break
    sleep 1
  done
  perl -e 'alarm shift; exec @ARGV' 150 "$bma" run "$name" "$work/disc-$kind/press.exe" -- 7-Zip 120 > "$work/press" 2>&1 < /dev/null || true
  status=0
  wait "$install" || status=$?
  if [ "$status" -eq 0 ] && grep -q '7zFM.exe' "$work/install" && "$bma" game list | grep -qF "$name"; then
    echo "PASS  7-Zip .$kind installs in the sandbox and is found"
    grep -E '^(Installed|Also installed)' "$work/install" | sed 's/^/      /'
    grep pressed "$work/press" | sed 's/^/      /'
  else
    echo "FAIL  7-Zip .$kind (exit $status)"
    sed 's/^/      /' "$work/install" "$work/press"
    failed=1
  fi
done
check() { # name command...
  local name=$1
  shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; sed 's/^/      /' "$work/out"; failed=1; fi
}

# The sandbox mustn't see Downloads, so bma copies an installer from there into
# the bottle. A home of our own stands in for the person's.
mkdir -p "$work/home/Downloads"
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/home/Downloads/setup.exe" "$root/tests/probes/probe_installer.c" -lole32 -lshell32 -luuid
# Its data file has to come with it.
cp "$work/bin/press.exe" "$work/home/Downloads/setup-1.bin"
installs_from_downloads() {
  CFFIXED_USER_HOME=$work/home perl -e 'alarm shift; exec @ARGV' 180 "$bma" game install "$work/home/Downloads/setup.exe" \
    --name "TEST downloaded" --engine "$(basename "$engine")" > "$work/out" 2>&1 < /dev/null \
    && grep -q 'bin\\play.exe' "$work/out" \
    && grep -rqF '/drive_c/BrokeMyArm Installer/setup.exe' "$work/bottles" --include='*setup.exe.log' \
    && [ -z "$(find "$work/bottles" -name 'BrokeMyArm Installer')" ] # the copy is gone afterwards
}
check "an installer in Downloads is copied into the bottle and installs" installs_from_downloads

mkdir -p "$work/own-window"
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/own-window/play.exe" "$root/tests/probes/probe_d3d11_window.c" -ld3d11 -luuid -luser32
# presents_on DESKTOP NAME WINDOW: adds the game with that window setting, plays
# it, and checks which desktop it found itself on.
presents_on() {
  "$bma" game add "$work/own-window" --name "$2" --program play.exe --window "$3" \
    --engine "$(basename "$engine")" > "$work/out" 2>&1 || return 1
  # The probe ends at once, which "game play" reports as a failure.
  perl -e 'alarm shift; exec @ARGV' 120 "$bma" game play "$2" >> "$work/out" 2>&1 < /dev/null || true
  tr -d '\r' < "$work/out" | grep -qx "desktop=$1" && grep -q 'presented=30' "$work/out"
}
check "a game that decides its window itself gets no Wine desktop" presents_on Default "TEST do not play own" game
# Without this fix, what a program prints in a Wine desktop is lost.
if grep -q '"desktop-output"' "$engine/engine.json" 2>/dev/null; then
  check "a game with a window size gets a Wine desktop" presents_on TEST-do-not-play-sized "TEST do not play sized" 1280x720
else
  echo "SKIP  a game with a window size: this engine doesn't have the desktop-output fix"
fi
exit $failed
