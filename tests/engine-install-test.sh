#!/bin/bash
# Checks that tools/fetch-prebuilt-engine.sh leaves nothing half done, whatever goes
# wrong. Takes about 20 seconds.
#
#   tests/engine-install-test.sh
#
# Runs a copy of the script that has the addresses, checksums and sizes of small
# made-up archives on a local server. Nothing reaches the internet, and everything
# is in a cache of its own. The full disk is a small disk image.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/engine-install-test.XXXXXX")
work=$(cd "$work" && pwd -P)
server='' disk=''
cleanup() {
  [ -z "$server" ] || { kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; } || true
  [ -z "$disk" ] || hdiutil detach -quiet -force "$disk" || true
  rm -rf "$work"
}
trap cleanup EXIT

# The archives, laid out like the real ones.
files=$work/files
mkdir -p "$files" "$work/make" && cd "$work/make"
engine_tree() {
  mkdir -p "$1"/{bin,share/wine/mono,lib/wine/{i386-windows,x86_64-windows,x86_64-unix}}
  printf '#!/bin/sh\n' > "$1/bin/wine" && chmod 755 "$1/bin/wine"
  head -c 3000000 /dev/urandom > "$1/lib/wine/x86_64-unix/ntdll.so"
}
engine_tree 'Wine Devel.app/Contents/Resources/wine' && tar cJf "$files/wine-devel-11.23-macos-x64.tar.xz" 'Wine Devel.app'
engine_tree old && tar czf "$files/wine.tar.gz" -C old .
own=$("$root/tools/fetch-prebuilt-engine.sh" --list | awk 'NR == 1 { print $2 }')
engine_tree "$own" && echo dxmt > "$own/lib/wine/x86_64-unix/winemetal" && tar cJf "$files/$own.tar.xz" "$own"
for arch in i386-windows x86_64-windows x86_64-unix; do mkdir -p dxmt/v0.81/$arch; echo dxmt > dxmt/v0.81/$arch/winemetal; done
tar czf "$files/dxmt-v0.81.tar.gz" -C dxmt v0.81
mkdir wine-mono-8.0.0 && echo mono > wine-mono-8.0.0/mono && tar cJf "$files/wine-mono-8.0.0-x86.tar.xz" wine-mono-8.0.0
mkdir llvm-mingw-20261215-ucrt-macos-universal && echo clang > llvm-mingw-20261215-ucrt-macos-universal/clang
tar cJf "$files/llvm-mingw-20261215-ucrt-macos-universal.tar.xz" llvm-mingw-20261215-ucrt-macos-universal
cd "$work"

# A server that is slow while the file "slow" exists.
cat > "$work/server.py" <<'PY'
import http.server, os, sys, time
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = os.path.join(sys.argv[1], os.path.basename(self.path))
        if not os.path.exists(path): return self.send_error(404)
        data = open(path, "rb").read()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        for start in range(0, len(data), 50000):
            self.wfile.write(data[start:start + 50000])
            if os.path.exists(sys.argv[2]): time.sleep(0.1)
    def log_message(self, *arguments): pass
    def handle_error(self, *arguments): pass
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.handle_error = lambda *arguments: None
print(server.server_port, flush=True)
server.serve_forever()
PY
python3 -I "$work/server.py" "$files" "$work/slow" > "$work/port" &
server=$!
until [ -s "$work/port" ]; do sleep 0.1; done
port=$(cat "$work/port")

# The same script with other downloads.
script=$work/fetch.sh
python3 -I - "$root/tools/fetch-prebuilt-engine.sh" "$files" "$port" > "$script" <<'PY'
import hashlib, os, re, sys
text, count = open(sys.argv[1]).read(), 0
def swap(match):
    global count
    count += 1
    name = os.path.basename(match[1])
    data = open(os.path.join(sys.argv[2], name), "rb").read()
    return f"'http://127.0.0.1:{sys.argv[3]}/{name}\n {hashlib.sha256(data).hexdigest()} {len(data)} {match[2]}'"
text = re.sub(r"'(https://\S+)\s+[0-9a-f]{64} \d+ (\S+)'", swap, text)
assert count == 6 and "https://" not in text, count
print(text, end="")
PY
chmod 755 "$script"

failures=0
check() { # what, command...
  local what=$1
  shift
  if "$@"; then echo "PASS $what"; else echo "FAIL $what"; failures=$((failures + 1)); fi
}
old=prebuilt-wine-8.16-3shain-dxmt-0.81 new=prebuilt-wine-11.23-dxmt-0.81
fresh() { rm -rf "$work/cache"; export BMA_CACHE=$work/cache; rm -f "$work/slow"; }
install() { "$script" --engine-only --progress "${1:-wine-8.16-3shain}" > "$work/out" 2>&1; }
complete() { [ -x "$BMA_CACHE/engines/$1/bin/wine" ] && [ -f "$BMA_CACHE/engines/$1/lib/wine/x86_64-unix/winemetal" ]; }
# Nothing but the lock, and what's named.
only() { [ "$(find "$BMA_CACHE" -mindepth 1 -maxdepth 2 ! -name engines ! -name .prebuilt.lock | sort)" = "${1:+$BMA_CACHE/engines/$1}" ]; }
says() { grep -q "$1" "$work/out"; }
fails_with() { if install; then return 1; fi; says "^failed	$1	" && only ''; }
wait_for() { for _ in $(seq 100); do ! grep -q "$1" "$2" || return 0; sleep 0.1; done; return 1; }

fresh
install || true
check "installs Wine 8.16 and leaves nothing else" only $old
check "Wine 8.16 is complete, with Mono" eval "complete $old && [ -f '$BMA_CACHE/engines/$old/share/wine/mono/wine-mono-8.0.0/mono' ]"
check "says how far it is and when it's done" eval "says '^downloading	' && says '^unpacking$' && says '^done	.*$old$'"
check "does nothing the second time" eval "install && [ \"\$(cat '$work/out')\" = 'done	$BMA_CACHE/engines/$old' ]"
rm -rf "$BMA_CACHE/engines/$old/share/wine/mono/wine-mono-8.0.0"
check "adds Mono to an engine without it" eval "install && [ -f '$BMA_CACHE/engines/$old/share/wine/mono/wine-mono-8.0.0/mono' ]"
check "installs Wine 11.23 too" eval "install wine-11.23 && complete $new && complete $old"
fresh
check "installs our own and leaves nothing else" eval "install wine-12.0-rc3 && complete $own && only $own"
check "our own is the first in the list" [ "$("$script" --list | head -1 | cut -f1)" = wine-12.0-rc3 ]

fresh
check "without options, prints only the directory" [ "$("$script" 2> /dev/null)" = "$BMA_CACHE/engines/$new" ]
check "without options, keeps the downloads and the compiler" \
  [ "$(ls "$BMA_CACHE/downloads" | wc -l | tr -d ' ') $(ls "$BMA_CACHE/toolchains")" = "3 llvm-mingw-20261215-ucrt-macos-universal" ]
rm -rf "$BMA_CACHE/engines/$new"
check "uses downloads that are there" eval "install wine-11.23 && ! says '^downloading' && complete $new"
echo bad > "$BMA_CACHE/downloads/wine-8.16-3shain.tar.gz"
check "replaces a damaged one without touching it" eval "install && complete $old && [ \"\$(cat '$BMA_CACHE/downloads/wine-8.16-3shain.tar.gz')\" = bad ]"

fresh
cp "$files/dxmt-v0.81.tar.gz" "$work/good"
echo changed >> "$files/dxmt-v0.81.tar.gz"
check "wrong checksum" fails_with checksum
if "$script" > /dev/null 2>&1; then echo "FAIL a script gets an error too"; failures=$((failures + 1)); fi
check "a wrong download isn't kept" [ ! -e "$BMA_CACHE/downloads/dxmt-v0.81.tar.gz" ]
fresh
rm "$files/dxmt-v0.81.tar.gz"
check "a download that's gone" fails_with download
cp "$work/good" "$files/dxmt-v0.81.tar.gz"
sed "s/127.0.0.1:$port/127.0.0.1:1/" "$script" > "$work/offline.sh" && chmod 755 "$work/offline.sh"
check "offline" eval "script='$work/offline.sh'; fails_with offline; result=\$?; script='$work/fetch.sh'; [ \$result = 0 ]"

# Starts the script by itself, so that $! is the script and not a shell around it.
start() { : > "$work/out"; "$script" --engine-only --progress wine-8.16-3shain > "$work/out" 2>&1 & running=$!; }
fresh
touch "$work/slow"
start
wait_for '^downloading	[1-9]' "$work/out"
kill -TERM $running
wait $running 2>/dev/null || true
check "cancelled" eval "only '' && ! says '^failed'"
check "cancelled: nothing keeps running" eval "! pgrep -f '$work/cache' > /dev/null"

# What happens when the app quits: nobody reads the pipe any more.
"$script" --engine-only --progress wine-8.16-3shain 2>&1 | grep -m 1 -q '^downloading	[1-9]' || true
check "nobody reads any more" only ''

start
wait_for '^downloading	[1-9]' "$work/out"
kill -KILL $running
wait $running 2>/dev/null || true
check "killed: no engine appears" eval "! ls -d '$BMA_CACHE'/engines/prebuilt-* > /dev/null 2>&1"
rm "$work/slow"
check "killed: the next one cleans up and works" eval "install && complete $old && only $old"

fresh
touch "$work/slow"
start
wait_for '^downloading	[1-9]' "$work/out"
"$script" --engine-only --progress wine-8.16-3shain > "$work/second" 2>&1 & second=$!
wait_for '^waiting' "$work/second" && rm "$work/slow"
first_status=0 second_status=0
wait $running || first_status=$?
wait $second || second_status=$?
check "two at once" eval "[ $first_status$second_status = 00 ] && complete $old && only $old && ! grep -q '^downloading' '$work/second'"

fresh
hdiutil create -quiet -size 6m -fs HFS+ -volname bma-engine-test "$work/disk.dmg"
mkdir "$work/mount"
hdiutil attach -quiet -nobrowse -mountpoint "$work/mount" "$work/disk.dmg"
disk=$work/mount
export BMA_CACHE=$disk/cache
# The archives take 3 MB, and so does what's in them.
head -c 1500000 /dev/zero > "$disk/filler"
check "a disk that's full while unpacking" fails_with space
head -c 3500000 /dev/zero > "$disk/filler"
check "a disk that's full while downloading" fails_with space

[ $failures = 0 ] || { echo "$failures failed"; exit 1; }
