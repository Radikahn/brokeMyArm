#!/bin/bash
# Builds the probes in tests/probes and runs them against an engine.
#
#   tests/run-probes.sh ENGINE_DIR
#
# Needs the compiler that tools/fetch-prebuilt-engine.sh installs.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
work=$(mktemp -d "$cache/probes.XXXXXX")
trap 'WINEPREFIX=$work/run/prefix "$engine/bin/wineserver" -k 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir "$work/bin"

src=$root/tests/probes
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/d3d11-32.exe" "$src/probe_d3d11.c" -ld3d11 -ldxgi -ld3dcompiler -luuid
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/d3d11-64.exe" "$src/probe_d3d11.c" -ld3d11 -ldxgi -ld3dcompiler -luuid
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/d3d8-32.exe" "$src/probe_d3d8.c" -ld3d8 -lgdi32 -luser32
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/sandbox-32.exe" "$src/probe_sandbox.c" -lws2_32

export WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d" DXMT_LOG_LEVEL=none
failed=0
report() { # name status output
  if [ "$2" -eq 0 ]; then echo "PASS  $1"; else echo "FAIL  $1"; sed 's/^/      /' <<< "$3"; failed=1; fi
}

for probe in d3d11-32 d3d11-64 d3d8-32; do
  status=0
  # macOS has no timeout command, so let perl's alarm stop a hung probe.
  out=$(perl -e 'alarm shift; exec @ARGV' 180 "$root/tools/sandbox/sandboxed-wine" --engine "$engine" \
    --run-dir "$work/run" --read "$work/bin" -- "Z:$work/bin/$probe.exe" 2>/dev/null) || status=$?
  report "$probe" "$status" "$out"
done

status=0
out=$("$root/tests/sandbox-test.sh" "$engine" "$work/bin/sandbox-32.exe" 2>&1) || status=$?
report sandbox "$status" "$out"
exit $failed
