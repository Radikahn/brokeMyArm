#!/bin/bash
# Checks that an engine keeps named keys (tests/probes/probe_ncrypt.c), in 32 and
# 64-bit, and that their files can be read by the Mac's user alone.
#
#   tests/ncrypt-test.sh ENGINE_DIR
#
# Opens no window. Ready-made engines don't keep named keys.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
work=$(mktemp -d "$cache/ncrypt-test.XXXXXX")
stop_wine() { # ends everything in the test's prefix and waits until it's gone
  WINEPREFIX=$work/run/prefix "$engine/bin/wineserver" -k 2>/dev/null || true
  WINEPREFIX=$work/run/prefix "$engine/bin/wineserver" -w 2>/dev/null || true
}
trap 'stop_wine; rm -rf "$work"' EXIT
mkdir "$work/bin"

"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/ncrypt-32.exe" "$root/tests/probes/probe_ncrypt.c" -lncrypt
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/ncrypt-64.exe" "$root/tests/probes/probe_ncrypt.c" -lncrypt

export WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d;winedbg.exe=d"
failed=0
run() { # program mode
  local status=0 out
  out=$(perl -e 'alarm shift; exec @ARGV' 180 "$root/tools/sandbox/sandboxed-wine" --engine "$engine" \
    --run-dir "$work/run" --read "$work/bin" -- "Z:$work/bin/$1.exe" "$2" 2> "$work/err") || status=$?
  stop_wine # the next run finds the keys with a new server
  if [ "$status" -eq 0 ]; then
    echo "PASS  $1 $2"
  else
    echo "FAIL  $1 $2 (exit status $status)"
    sed 's/^/      /' <<< "$out"
    failed=1
  fi
}

# Each finds what the other made: what is stored doesn't depend on the bitness.
for pair in "ncrypt-32 ncrypt-64" "ncrypt-64 ncrypt-32"; do
  read -r first second <<< "$pair"
  run "$first" create
  files=$(find "$work/run" -path '*/Microsoft/Crypto/Keys/*' -type f)
  modes=$(while read -r file; do [ -z "$file" ] || stat -f %Lp "$file"; done <<< "$files" | sort | uniq -c | tr -s ' ')
  if [ "$modes" = " 2 600" ]; then
    echo "PASS  two key files, readable by their owner alone"
  else
    echo "FAIL  key files (count and mode):$modes"
    failed=1
  fi
  run "$second" again
done
exit $failed
