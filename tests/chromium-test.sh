#!/bin/bash
# Runs real Chromium on an engine: cefclient, the sample program of the Chromium Embedded
# Framework, which Steam, the EA app, Ubisoft Connect and Battle.net have built in. It shows
# a page of ours in the sandbox without internet, and this checks each step.
#
#   tools/test-turn tests/chromium-test.sh ENGINE_DIR [steam|ea|separate]...
#
# A way is how a launcher's browser draws: with Steam's switches, with the EA app's, or from
# a process of its own (see docs/launchers.md). Without one, it runs all three. CHROMIUM_BITS=32
# runs the 32-bit Chromium, and then leaves out the EA app's way: that app is a 64-bit program,
# and its way keeps Chromium's own sandbox, which ends the 32-bit one's page processes
# (SBOX_FATAL_CLOSEHANDLES). Opens windows for about half a minute per way. Downloads the pinned
# sample once, about 130 MB, to $BMA_CACHE/chromium-test. Needs the compiler that
# tools/fetch-prebuilt-engine.sh installs. KEEP=1 keeps the work folder.
#
# Clicks and keys come from Windows' SendInput, not from the Mac's mouse and keyboard. The
# picture is read inside the processes. It never reads what macOS shows, so for "separate" it
# proves that the page was drawn and that the window has a place for it, not that macOS shows
# it there. engine/window-test/remote-test.sh checks that link while the display is on.
#
# Prints PASS or FAIL per check and exits 1 if any failed.
set -euo pipefail

[ $# -ge 1 ] || { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
source=$(cd "$1" && pwd -P)
shift
if [ $# = 0 ]; then
  if [ "${CHROMIUM_BITS:-64}" = 32 ]; then set -- steam separate; else set -- steam ea separate; fi
fi
for way in "$@"; do case $way in steam|ea|separate) ;; *) echo "unknown way: $way" >&2; exit 64 ;; esac; done
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin

version='126.2.18+g3647d39+chromium-126.0.6478.183'
case ${CHROMIUM_BITS:-64} in
  64) platform=windows64 sum=a5807e9c2344d339c2ca66491819d0f2fc535e18767196c26afb9f8190c3b9d4 ;;
  32) platform=windows32 sum=fab490f5a5800c08233e93165747990210e7eddf70a6132f61b9ffe011092532 ;;
  *) exit 64 ;;
esac
name=cef_binary_${version}_${platform}_client
mkdir -p "$cache/chromium-test/dl" "$cache/chromium-test/cef"
archive=$cache/chromium-test/dl/$name.tar.bz2
if [ ! -f "$archive" ]; then
  curl -fL --silent --show-error -o "$archive.part" "https://cef-builds.spotifycdn.com/${name//+/%2B}.tar.bz2"
  mv "$archive.part" "$archive"
fi
[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" = "$sum" ] || { echo "checksum mismatch: $archive" >&2; exit 1; }
sample=$cache/chromium-test/cef/$platform-126
if [ ! -x "$sample/Release/cefclient.exe" ]; then
  unpacked=$(mktemp -d "$cache/chromium-test/cef/unpack.XXXXXX")
  tar xf "$archive" -C "$unpacked" --strip-components 1
  rm -rf "$sample"
  mv "$unpacked" "$sample"
fi

work=$(mktemp -d "$cache/chromium-test/run.XXXXXX")
work=$(cd "$work" && pwd -P)
# Our own processes have the work folder in their command line.
ours="$(basename "$work")"
engine=$work/engine
stop() { # prefix
  WINEPREFIX=$1 "$engine/bin/wineserver" -k 2>/dev/null || true
  WINEPREFIX=$1 "$engine/bin/wineserver" -w 2>/dev/null || true
}
end() {
  for prefix in "$work"/*/prefix; do [ ! -d "$prefix" ] || stop "$prefix"; done
  pkill -KILL -f "$ours.*cefclient[.]exe" || true
  if [ -n "${KEEP:-}" ]; then echo "kept $work"; else rm -rf "$work"; fi
}
trap end EXIT

cp -Rc "$source" "$engine"
cp -Rc "$sample/Release" "$work/cef"
mv "$engine/bin/wine" "$engine/bin/wine.real"
clang -arch x86_64 -o "$engine/bin/wine" "$root/tests/harness/chromium_wrap.c"
clang -arch x86_64 -fobjc-arc -dynamiclib -framework Cocoa -framework QuartzCore -framework Metal -framework IOSurface \
  -o "$engine/bin/chromium_spy.dylib" "$root/tests/harness/chromium_spy.m"
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/driver.exe" "$root/tests/programs/chromium_driver.c" -luser32

export WINEDEBUG=${WINEDEBUG:--all} DXMT_LOG_LEVEL=none DXMT_LOG_PATH=none MVK_CONFIG_LOG_LEVEL=1
export WINEDLLOVERRIDES='winemenubuilder.exe,winedbg.exe=d'
run=$work/base
sb() { # seconds program...
  local limit=$1; shift
  perl -e 'alarm shift; exec @ARGV' "$limit" "$root/tools/sandbox/sandboxed-wine" --engine "$engine" --run-dir "$run" --read "$work/cef" -- "$@"
}
mkdir -p "$run"
WINEDLLOVERRIDES="mscoree,mshtml,appwiz.cpl=;$WINEDLLOVERRIDES" sb 90 wineboot -i > /dev/null 2>&1
sb 30 reg add 'HKCU\Software\Wine\Drivers' /v Audio /d '' /f > /dev/null
stop "$run/prefix"

switches() { # recipe program
  python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["browserArguments"][sys.argv[2]])' "$root/recipes/$1/launcher.json" "$2"
}
failed=0
check() { # ok what
  if [ "$1" = 0 ]; then echo "PASS  $2"; else echo "FAIL  $2"; failed=1; fi
}

for way in "$@"; do
  echo "== $way, ${CHROMIUM_BITS:-64}-bit Chromium 126"
  case $way in
    steam) args=$(switches steam steamwebhelper.exe) ;;
    ea) args=$(switches ea-app EADesktop.exe) ;;
    separate) args=--no-sandbox ;;
  esac
  run=$work/$way
  cp -Rc "$work/base" "$run"
  mkdir -p "$run/prefix/drive_c/test" "$run/spy"
  cp "$root"/tests/programs/chromium/*.html "$work/driver.exe" "$run/prefix/drive_c/test/"
  export WINESPY_DIR=$run/spy
  printf 'REGEDIT4\r\n\r\n[HKEY_CURRENT_USER\\Software\\Wine\\AppDefaults\\cefclient.exe]\r\n"BrowserArguments"="%s"\r\n' "$args" |
    sb 30 regedit /S -
  # Wine adds the switches only when a Windows program starts the browser.
  sb 80 start /b /wait /unix "$work/cef/cefclient.exe" --url=file:///C:/test/page.html \
    --enable-logging --log-file='C:\test\chrome.log' > "$run/out" 2>&1 &
  browser=$!
  sb 70 'C:\test\driver.exe' 2 2>/dev/null | while IFS= read -r line; do
    line=${line%$'\r'}
    case $line in
      MARK*) echo "${line#MARK }" > "$run/spy/.ask"; mv "$run/spy/.ask" "$run/spy/ask" ;;
      *) echo "$line" | tee -a "$run/checks" ;;
    esac
  done || true
  [ "$(grep -c '^PASS' "$run/checks" 2>/dev/null || true)" = 9 ] || failed=1

  # The window after its size changed, and what is in it.
  layers=$(awk '/^resized: window "TEST-do-not-play c=.* visible/ { inside = 1; next } /^[^ ]/ { inside = 0 } inside' "$run"/spy/spy-*.txt 2>/dev/null || true)
  # The page's own size is the window's, without the browser's toolbar.
  size=$(sed -nE 's/.*(CAMetalLayer|CALayerHost|NSViewBackingLayer) \{\{0, 0\}, \{([0-9]+), ([0-9]+)\}\}.*/\2x\3/p' <<<"$layers" | head -1)
  drawn=$(grep -lE "^  drawable $size has-page" "$run"/spy/spy-*.txt 2>/dev/null || true)
  inwindow=$(grep -lE '^resized: window "TEST-do-not-play c=' "$run"/spy/spy-*.txt 2>/dev/null || true)
  ok=1
  case $way in
    steam) if grep -q 'iosurface has-page' <<<"$layers"; then ok=0; fi; check $ok "the page is in the window's picture" ;;
    ea) if grep -q CAMetalLayer <<<"$layers" && grep -qxF "$inwindow" <<<"$drawn"; then ok=0; fi
        check $ok "the page is in a Metal layer of the window" ;;
    separate) if grep CALayerHost <<<"$layers" | grep -qv hidden && [ -n "$drawn" ] && ! grep -qxF "$inwindow" <<<"$drawn"; then ok=0; fi
        check $ok "another process drew the page, and the window shows that process's layer (not seen on the screen)" ;;
  esac
  ok=0; ! grep -aq 'Render process terminated' "$run/prefix/drive_c/test/chrome.log" 2>/dev/null || ok=1
  check $ok "no page process died"
  wait "$browser" 2>/dev/null || true
  sleep 1
  ok=0; ! pgrep -qf "$ours.*cefclient[.]exe" || ok=1
  check $ok "no process is left after closing"
  stop "$run/prefix"
  pkill -KILL -f "$ours.*cefclient[.]exe" || true
done
exit $failed
