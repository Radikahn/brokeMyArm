#!/bin/bash
# Runs a pretend game launcher on an engine: tests/programs/moonbase.c does what
# makes real launchers difficult, and this checks each step.
#
#   tools/test-turn tests/launcher-test.sh ENGINE_DIR [32|64] [--sandbox]
#
# The number picks the launcher's bitness, 32 by default. Opens two small windows,
# so take a turn for it. Needs the compiler that tools/fetch-prebuilt-engine.sh
# installs. The programs are our own and download from this Mac: nothing reaches the
# internet. They run without the sandbox, or with --sandbox in the one that lets
# programs use the internet, where they have to get just as far.
#
# Prints PASS or FAIL per check and exits 1 if any failed. KNOWN marks something
# that engines can't do yet and that has another way around it.
set -euo pipefail

[ $# -ge 1 ] || { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
bits=${2:-32}
sandbox=${3:-}
case $sandbox in ''|--sandbox) ;; *) exit 64 ;; esac
case $bits in 32) arch=i686 programs="Program Files (x86)" ;; 64) arch=x86_64 programs="Program Files" ;; *) exit 64 ;; esac
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
work=$(mktemp -d "$cache/launcher-test.XXXXXX")
work=$(cd "$work" && pwd -P)
run=$work/run
server=
end() {
  [ -z "$server" ] || { kill "$server" && wait "$server"; } 2>/dev/null || true
  WINEPREFIX=$run/prefix "$engine/bin/wineserver" -k 2>/dev/null || true
  WINEPREFIX=$run/prefix "$engine/bin/wineserver" -w 2>/dev/null || true
  pkill -KILL -f 'Moonbase[^/]moon|common[^/]Tiny Orbit' || true
  if [ -n "${KEEP:-}" ]; then echo "kept $work"; else rm -rf "$work"; fi
}
trap end EXIT

# --- What the server has ------------------------------------------------------
src=$root/tests/programs files=$work/files
mkdir -p "$files/launcher/1" "$files/launcher/2" "$files/games/12/data" "$work/certificates" "$run/prefix" "$run/home" "$run/tmp" "$work/Mac games"
build() { # arch output defines...
  local arch=$1 out=$2; shift 2
  "$cc/$arch-w64-mingw32-clang" -O2 -mwindows "$@" -o "$out" "$src/moonbase.c" -lwinhttp -lbcrypt -ld3d11 -ldxgi -luuid -luser32 -ladvapi32
}
build "$arch" "$files/launcher/1/moonbase.exe"
build "$arch" "$files/launcher/2/moonbase.exe" -DVERSION=2
cp "$files/launcher/1/moonbase.exe" "$files/launcher/1/moonservice.exe"
# Steam's browser is a 64-bit program, whatever Steam itself is.
build x86_64 "$files/launcher/1/moonweb.exe"
cp "$files/launcher/1/moonbase.exe" "$work/MoonbaseSetup.exe"
echo 1 > "$files/launcher/latest"
"$cc/$arch-w64-mingw32-clang" -O2 -o "$files/games/12/orbit.exe" "$src/orbit.c" -ld3d11 -ldxgi -luuid -lgdi32 -luser32
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/https-64.exe" "$root/tests/probes/probe_https.c" -lwinhttp -lcrypt32
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/https-32.exe" "$root/tests/probes/probe_https.c" -lwinhttp -lcrypt32
dd if=/dev/urandom of="$files/games/12/data/level.bin" bs=1m count=48 2>/dev/null
{
  printf 'name=Tiny Orbit\nfolder=Tiny Orbit\nprogram=orbit.exe\n'
  for file in orbit.exe data/level.bin; do
    path=$files/games/12/$file
    printf 'file=%s|%s|%s\n' "${file//\//\\}" "$(stat -f %z "$path")" "$(shasum -a 256 "$path" | cut -d' ' -f1)"
  done
} > "$files/games/12/list"

# --- Certificates: a good one, and three that have to be refused ----------------
(
  cd "$work/certificates"
  authority() { openssl req -x509 -newkey rsa:2048 -nodes -keyout "$1.key" -out "$1.crt" -days 30 -subj "/CN=BrokeMyArm test $1" 2>/dev/null; }
  certificate() { # name authority host days
    openssl req -newkey rsa:2048 -nodes -keyout "$1.key" -out "$1.csr" -subj "/CN=$3" 2>/dev/null
    printf 'subjectAltName=DNS:%s\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' "$3" > "$1.ext"
    openssl x509 -req -in "$1.csr" -CA "$2.crt" -CAkey "$2.key" -CAcreateserial -out "$1.crt" $4 -extfile "$1.ext" 2>/dev/null
    cat "$1.key" "$1.crt" > "$1.pem"
  }
  authority trusted; authority unknown
  certificate good trusted localhost "-days 30"
  certificate wrong-authority unknown localhost "-days 30"
  certificate wrong-name trusted other.example "-days 30"
  # One that ended years ago takes the longer way.
  certificate expired trusted localhost "-days 1"
  mkdir issued; touch index.txt
  printf '[ca]\ndefault_ca=x\n[x]\ndatabase=index.txt\nnew_certs_dir=issued\nserial=trusted.srl\ndefault_md=sha256\npolicy=p\n[p]\ncommonName=supplied\n' > ca.conf
  openssl ca -batch -config ca.conf -in expired.csr -cert trusted.crt -keyfile trusted.key -extfile expired.ext -out expired.crt \
    -startdate 200101000000Z -enddate 210101000000Z -notext 2>/dev/null
  cat expired.key expired.crt > expired.pem
  openssl x509 -in trusted.crt -outform der -out trusted.der
)
python3 -I "$root/tests/harness/launcher_server.py" "$files" "$work/certificates" "$work/ports" &
server=$!
for _ in $(seq 50); do [ -f "$work/ports" ] && break; sleep 0.1; done
[ -f "$work/ports" ] || { echo "the test server didn't start" >&2; exit 1; }
port() { awk -v name="$1" '$1 == name { print $2 }' "$work/ports"; }

# --- Windows --------------------------------------------------------------------
export HOME=$run/home TMPDIR=$run/tmp WINEPREFIX=$run/prefix WINEDEBUG=${WINEDEBUG:-fixme-all} DXMT_LOG_PATH=none DXMT_LOG_LEVEL=error
export WINEDLLOVERRIDES="appwiz.cpl=;winemenubuilder.exe=d;winedbg.exe=d"
if [ -n "$sandbox" ]; then
  start=("$root/tools/sandbox/sandboxed-wine" --internet --engine "$engine" --run-dir "$run" --read "$work" --write "$work/Mac games" --)
else start=("$engine/bin/wine"); fi
wine() { perl -e 'alarm shift; exec @ARGV' 120 "${start[@]}" "$@" >> "$work/wine.log" 2>&1; }
wine wineboot --init
# In the registry, because the sandbox drops variables of ours.
wine reg add 'HKCU\Environment' /v MOONBASE_SERVER /d "http://127.0.0.1:$(port http)" /f
WINEPREFIX=$run/prefix "$engine/bin/wineserver" -w
log=$run/prefix/drive_c/moonbase.log
launcher="C:\\$programs\\Moonbase\\moonbase.exe"
ln -s "$work/Mac games" "$WINEPREFIX/dosdevices/g:"

failed=0
check() { # name command...
  local name=$1; shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; failed=1; fi
}
wait_for() { # text [seconds]
  for _ in $(seq $((${2:-40} * 5))); do grep -qF "$1" "$log" 2>/dev/null && return; sleep 0.2; done
  return 1
}
processes() { pgrep -f "Moonbase[^/]$1[.]exe" | wc -l | tr -d ' '; }
flags() { sed -n 's/.*"StateFlags"[^0-9]*\([0-9]*\).*/\1/p' "$1" 2>/dev/null; }

# --- HTTPS -----------------------------------------------------------------------
good=https://localhost:$(port good)/launcher/latest
for size in 32 64; do
  "${start[@]}" "$work/https-$size.exe" "$good" > "$work/https" 2>> "$work/wine.log" || true
  "${start[@]}" "$work/https-$size.exe" --trust "Z:$work/certificates/trusted.der" "$good" "https://localhost:$(port wrong-authority)/launcher/latest" \
    "https://localhost:$(port wrong-name)/launcher/latest" "https://localhost:$(port expired)/launcher/latest" >> "$work/https" 2>> "$work/wine.log" || true
  # Only this prefix trusted it, and the next round starts without it again.
  wine reg delete 'HKLM\Software\Microsoft\SystemCertificates\Root\Certificates' /f || true
  tr -d '\r' < "$work/https" | sed "s/^/      https-$size: /"
  check "https-$size: a good certificate is accepted, and only once its authority is trusted" \
    test "$(cut -d' ' -f1 "$work/https" | head -2 | xargs)" = "refused ok"
  check "https-$size: another authority, another name and an old certificate are refused" \
    test "$(cut -d' ' -f1 "$work/https" | tail -n +3 | xargs)" = "refused refused refused"
done

# --- The launcher ---------------------------------------------------------------
wine "$work/MoonbaseSetup.exe"
check "the installer downloads the launcher and starts it" wait_for "moonbase: version 1 runs, $bits-bit"
check "the launcher starts its service and talks to it" wait_for "moonbase: its service says: ready"
wait_for "moonweb: page drawn" || true
if grep -q '"cross-process-windows"' "$engine/engine.json" 2>/dev/null; then
  check "its browser draws from a second process" grep -q "page drawn from a second process: ok" "$log"
elif grep -q "page drawn from a second process: ok" "$log"; then echo "PASS  its browser draws from a second process"
else echo "KNOWN its browser can't draw from a second process: $(grep -F 'page drawn' "$log" | tail -1)"; fi

echo 2 > "$files/launcher/latest"
wine "$launcher" -shutdown
check "a second start hands over its arguments, and the launcher ends" wait_for "moonbase: ends"
sleep 2
check "its browser ends with it" test "$(processes moonweb)" = 0

# --- Switches for its browser ------------------------------------------------------
if grep -q '"browser-arguments"' "$engine/engine.json" 2>/dev/null; then
  browser_arguments() { wine reg add "HKCU\\Software\\Wine\\AppDefaults\\$1" /v BrowserArguments /d "$2" /f; }
  said() { "${start[@]}" cmd /c "cmd.exe /c echo $1" 2>> "$work/wine.log" | tr -d '\r' | sed 's/ *$//'; }
  browser_arguments cmd.exe --added
  check "a program gets the switches from the registry" test "$(said one)" = "one --added"
  check "a browser's helper process doesn't get them" test "$(said --type=gpu)" = "--type=gpu"
  wine reg delete 'HKCU\Software\Wine\AppDefaults\cmd.exe' /f
  browser_arguments moonweb.exe --in-process-gpu
fi

"${start[@]}" "$launcher" -library 'G:\Moonbase Library' >> "$work/wine.log" 2>&1 &
check "it updates itself and starts again" wait_for "moonbase: version 2 runs"
if grep -q '"browser-arguments"' "$engine/engine.json" 2>/dev/null; then
  check "with a switch from the registry, its browser draws" wait_for "page drawn from its own process: ok"
else echo "KNOWN this engine can't give its browser switches"; fi
check "it keeps its arguments, and uses a library on another drive" wait_for 'library 1 is G:\Moonbase Library, with free space'

"${start[@]}" "$launcher" -install 12 1 >> "$work/wine.log" 2>&1 &
manifest="$work/Mac games/Moonbase Library/steamapps/appmanifest_12.acf"
seen=
for _ in $(seq 100); do [ "$(flags "$manifest")" = 1049602 ] && { seen=1; break; }; sleep 0.05; done
check "a download shows in the library's files" test -n "$seen"
check "the game is moved into place" wait_for "installed game 12" 60
check "the game's files are in a folder on the Mac" cmp "$files/games/12/data/level.bin" "$work/Mac games/Moonbase Library/steamapps/common/Tiny Orbit/data/level.bin"

MOONBASE_GAME= wine 'G:\Moonbase Library\steamapps\common\Tiny Orbit\orbit.exe' || true
check "the game refuses to run by itself" wait_for "orbit: only runs from its launcher"
wine start moon://run/12
check "a link has the launcher start the game" wait_for "moonbase: started game 12"
check "the game may play, and finds its files" wait_for "orbit: may play, $bits-bit, its data is 50331648 bytes"
check "the game draws and ends" wait_for "orbit: ends"
check "the launcher notices" wait_for "moonbase: game 12 ended"
check "the launcher still runs" test "$(processes moonbase)" = 1
check "only one launcher ever ran at a time" test "$(grep -c 'moonbase: version' "$log")" = 2
if [ -n "$sandbox" ]; then
  SECONDS=0
  wine start 'https://localhost/' || true
  wine start 'nothing-knows-this://run/12' || true
  check "links that only the Mac could open are refused at once" test "$SECONDS" -lt 20
fi
wine "$launcher" -shutdown
sleep 2
check "everything ends" test "$(processes 'moon[a-z]*')" = 0
{ grep FAILED "$log" | grep -v "page drawn" || true; } | sed 's/^/      /'
[ "$failed" = 0 ] || { echo "--- moonbase.log"; cat "$log"; }
exit $failed
