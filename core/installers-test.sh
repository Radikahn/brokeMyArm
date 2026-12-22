#!/bin/bash
# Checks with a real engine, through bma: installers made with common tools, in
# the sandbox (7-Zip's official .exe, its own installer, and .msi, for Windows
# Installer; the setup programs of NSIS and Inno Setup, which many launchers and
# games are packed with; and the WiX Toolset's, a bundle with a .NET window like
# the EA app's, which only its silent mode can be driven through; all free
# software), an installer in Downloads, and a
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
# Both are 32-bit: NSIS is what Steam's installer is made with, and Inno Setup
# what GOG's are. WiX's bundle is the kind the EA app's installer is.
nsis=$(fetch "https://downloads.sourceforge.net/project/nsis/NSIS%203/3.13/nsis-3.13-setup.exe" db9a1038bbc0e53fef24f423fd609979bd578e942f1be1198db186d1c42652a3)
inno=$(fetch https://github.com/jrsoftware/issrc/releases/download/is-6_7_4/innosetup-6.7.4.exe a549929319f9120716677c685535ca4671e4b937b5fdc87e2585f32d8eb30e8c)
wix=$(fetch https://github.com/wixtoolset/wix3/releases/download/wix3141rtm/wix314.exe 6bf6d03d6923d9ef827ae1d943b90b42b8ebb1b0f68ef6d55f868fa34c738a29)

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
mkdir -p "$work/cache/engines" "$work/bin"
ln -s "$engine" "$work/cache/engines/"
export BMA_CACHE=$work/cache BMA_BOTTLES=$work/bottles
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/press.exe" "$root/tests/programs/press_buttons.c" -luser32

failed=0
# installs WHAT FILE TITLE PROGRAM [CLOSE...]: installs FILE, clicking through the
# windows whose title contains TITLE, and checks that PROGRAM was found. CLOSE
# are the titles of what the installer starts when it's done.
installs() {
  local what=$1 file=$2 title=$3 program=$4 name="TEST $1" disc="$work/disc $1" install status=0
  shift 4
  mkdir "$disc"
  cp "$file" "$disc/setup.${file##*.}"
  # The bottle's Wine server is the installer's, so it can read what the installer
  # can and no more: the clicker goes next to each installer.
  cp "$work/bin/press.exe" "$disc/"
  perl -e 'alarm shift; exec @ARGV' 240 "$bma" game install "$disc/setup.${file##*.}" --name "$name" \
    --engine "$(basename "$engine")" > "$work/install" 2>&1 < /dev/null &
  install=$!
  # The bottle appears once Windows has been set up in it.
  for _ in $(seq 120); do
    "$bma" bottle list 2>/dev/null | grep -qF "$name" && break
    sleep 1
  done
  perl -e 'alarm shift; exec @ARGV' 150 "$bma" run "$name" "$disc/press.exe" -- "$title" 120 "$@" > "$work/press" 2>&1 < /dev/null &
  local press=$!
  wait "$install" || status=$?
  if [ "$status" -eq 0 ] && grep -q "$program" "$work/install" && "$bma" game list | grep -qF "$name"; then
    echo "PASS  $what installs in the sandbox and is found"
    grep -E '^(Installed|Also installed)' "$work/install" | sed 's/^/      /'
    wait "$press" || true
    grep pressed "$work/press" | sed 's/^/      /'
  else
    echo "FAIL  $what (exit $status)"
    wait "$press" || true
    sed 's/^/      /' "$work/install" "$work/press" | tail -60
    failed=1
  fi
}
installs "7-Zip .exe" "$exe" 7-Zip 7zFM.exe
installs "7-Zip .msi" "$msi" 7-Zip 7zFM.exe
installs NSIS "$nsis" NSIS 'NSIS.*\.exe' "NSIS Menu" "NSIS User Manual"
installs "Inno Setup" "$inno" Setup 'Compil32.exe\|ISCC.exe' "Inno Setup Compiler" Welcome
# A WiX "Burn" bundle shows its window with .NET, which draws its own buttons, so
# nothing here can press them. This checks that the .NET code gets as far as
# looking at what's installed, and that the bundle's silent mode installs.
wix_installs() {
  local name="TEST WiX" disc="$work/disc WiX" install ready='' status=0
  mkdir "$disc"
  cp "$wix" "$disc/setup.exe"
  perl -e 'alarm shift; exec @ARGV' 240 "$bma" game install "$disc/setup.exe" --name "$name" \
    --engine "$(basename "$engine")" > "$work/out" 2>&1 < /dev/null &
  install=$!
  for _ in $(seq 120); do
    if grep -rqs --include='WiX*.log' 'Detect complete, result: 0x0' "$work/bottles"; then ready=1; break; fi
    sleep 1
  done
  [ -z "$ready" ] || perl -e 'alarm shift; exec @ARGV' 180 "$bma" run "$name" "$disc/setup.exe" -- /quiet /norestart \
    >> "$work/out" 2>&1 < /dev/null || status=$?
  # The bundle's own window is still open, and the installation waits for it.
  for prefix in "$work"/bottles/*/data/prefix; do WINEPREFIX=$prefix "$engine/bin/wineserver" -k 2>/dev/null || true; done
  wait "$install" || true
  [ -n "$ready" ] && [ "$status" -eq 0 ] && find "$work/bottles" -name candle.exe | grep -q .
}

check() { # name command...
  local name=$1
  shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; sed 's/^/      /' "$work/out"; failed=1; fi
}

check "WiX's bundle runs its .NET code in the sandbox, and installs silently" wix_installs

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
