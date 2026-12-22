#!/bin/bash
# Checks that a 64-bit program in the sandbox sees AVX only if ROSETTA_ADVERTISE_AVX=1
# asks for it, and that AVX's registers keep their values while exceptions and other
# threads interrupt it (tests/programs/avx.c). See docs/feasibility.md.
#
#   tests/avx-test.sh ENGINE_DIR
#
# Opens no window, and takes about 20 seconds.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
work=$(mktemp -d "$cache/avx-test.XXXXXX")
stop_wine() { # ends everything in the test's prefix and waits until it's gone
  WINEPREFIX=$work/run/prefix "$engine/bin/wineserver" -k 2>/dev/null || true
  WINEPREFIX=$work/run/prefix "$engine/bin/wineserver" -w 2>/dev/null || true
}
trap 'stop_wine; rm -rf "$work"' EXIT
mkdir "$work/bin"
"$cc/x86_64-w64-mingw32-clang" -O1 -mavx2 -o "$work/bin/avx-64.exe" "$root/tests/programs/avx.c"

unset ROSETTA_ADVERTISE_AVX
export WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d;winedbg.exe=d"
failed=0
run() { # what it has to see, then variables
  local seen=$1 status=0 out; shift
  out=$(env "$@" perl -e 'alarm shift; exec @ARGV' 120 "$root/tools/sandbox/sandboxed-wine" --engine "$engine" \
    --run-dir "$work/run" --read "$work/bin" -- "Z:$work/bin/avx-64.exe" 3 2> "$work/err") || status=$?
  if grep -q "^$seen" <<< "$out" && [ "$status" -eq 0 ]; then
    echo "PASS  ${*:-without the variable}: it sees $seen, and the registers keep their values"
  else
    echo "FAIL  ${*:-without the variable}: not $seen, or a value was lost (exit status $status)"
    failed=1
  fi
  sed 's/^/      /' <<< "$out"
  stop_wine
}
run "avx 0 avx2 0"
run "avx 1 avx2 1" ROSETTA_ADVERTISE_AVX=1
exit $failed
