#!/bin/bash
# Builds the probes in tests/probes and runs them against an engine.
#
#   tests/run-probes.sh ENGINE_DIR
#
# Needs the compiler that tools/fetch-prebuilt-engine.sh installs. The window
# probes briefly open a small window.
#
# Prints PASS or FAIL per probe and exits 1 if any failed. KNOWN marks a
# limitation of a ready-made engine that we already know about: it isn't a pass,
# and it doesn't change the exit code.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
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
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/d3d11-window-32.exe" "$src/probe_d3d11_window.c" -ld3d11 -luuid -luser32
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/d3d11-window-64.exe" "$src/probe_d3d11_window.c" -ld3d11 -luuid -luser32
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/d3d8-32.exe" "$src/probe_d3d8.c" -ld3d8 -lgdi32 -luser32
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/sandbox-32.exe" "$src/probe_sandbox.c" -lws2_32

export WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d" DXMT_LOG_LEVEL=none
failed=0
report() { # name status output
  if [ "$2" -eq 0 ]; then echo "PASS  $1"; else echo "FAIL  $1"; sed 's/^/      /' <<< "$3"; failed=1; fi
}

run_probe() { # name
  # macOS has no timeout command, so let perl's alarm stop a hung probe.
  perl -e 'alarm shift; exec @ARGV' 180 "$root/tools/sandbox/sandboxed-wine" --engine "$engine" \
    --run-dir "$work/run" --read "$work/bin" -- "Z:$work/bin/$1.exe"
}

for probe in d3d11-32 d3d11-64 d3d8-32; do
  status=0
  out=$(run_probe "$probe" 2>/dev/null) || status=$?
  # Wine 8.16 crashes before the probe can print anything. 64-bit is fine, so
  # it's that version's early 32-bit support.
  if [ "$probe" = d3d8-32 ] && [ "$status" -ne 0 ] && [ -z "$out" ] &&
    [ "$(basename "$engine")" = prebuilt-wine-8.16-3shain-dxmt-0.81 ]; then
    echo "KNOWN $probe: 32-bit Direct3D 8 crashes at startup with this Wine"
  else
    report "$probe" "$status" "$out"
  fi
done

# DXMT says why it can't open a window on stderr, so keep that and let it speak.
for probe in d3d11-window-32 d3d11-window-64; do
  status=0
  out=$(DXMT_LOG_LEVEL=error DXMT_LOG_PATH=none MVK_CONFIG_LOG_LEVEL=1 run_probe "$probe" 2>&1) || status=$?
  if [ "$status" -ne 0 ] && [ "$(basename "$engine")" = prebuilt-wine-11.23-dxmt-0.81 ] &&
    grep -q 'no exported symbols needed by DXMT' <<< "$out"; then
    echo "KNOWN $probe: DXMT can't draw in a window with this Wine (winemac.so doesn't export what it needs)"
  else
    report "$probe" "$status" "$out"
  fi
done

status=0
out=$("$root/tests/sandbox-test.sh" "$engine" "$work/bin/sandbox-32.exe" 2>&1) || status=$?
report sandbox "$status" "$out"

status=0
out=$("$root/tests/sandbox-breakout-test.sh" 2>&1) || status=$?
report sandbox-breakout "$status" "$out"
exit $failed
