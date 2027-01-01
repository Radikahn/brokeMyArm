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
#
# On Wine 11.23, 32-bit programs crash at random. A FAIL that matches that crash
# says so. It is still a FAIL, and nothing is retried.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin
work=$(mktemp -d "$cache/probes.XXXXXX")
stop_wine() { # ends everything in the probes' prefix and waits until it's gone
  WINEPREFIX=$work/run/prefix "$engine/bin/wineserver" -k 2>/dev/null || true
  WINEPREFIX=$work/run/prefix "$engine/bin/wineserver" -w 2>/dev/null || true
  # A probe that hangs without our wow64cpu fix outlives the server, and Rosetta
  # keeps a processor core busy in it. [^/] stands for a backslash, which only the
  # Windows programs themselves have there.
  pkill -KILL -f "$(basename "$work")[^/]bin" || true
}
trap 'stop_wine; rm -rf "$work"' EXIT
mkdir "$work/bin" "$work/run"

src=$root/tests/probes
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/d3d11-32.exe" "$src/probe_d3d11.c" -ld3d11 -ldxgi -ld3dcompiler -luuid
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/d3d11-64.exe" "$src/probe_d3d11.c" -ld3d11 -ldxgi -ld3dcompiler -luuid
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/d3d11-window-32.exe" "$src/probe_d3d11_window.c" -ld3d11 -luuid -luser32
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/d3d11-window-64.exe" "$src/probe_d3d11_window.c" -ld3d11 -luuid -luser32
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/d3d8-32.exe" "$src/probe_d3d8.c" -ld3d8 -lgdi32 -luser32
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/wow64-switch-32.exe" "$src/probe_wow64_switch.c" -lntdll
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/priority-64.exe" "$src/probe_priority.c" -lwinmm
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/quit-32.exe" "$src/probe_quit.c" -ld3d11 -ld3dcompiler -luuid
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/quit-64.exe" "$src/probe_quit.c" -ld3d11 -ld3dcompiler -luuid
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/latency-32.exe" "$src/probe_latency.c" -ld3d11 -ldxgi -luuid
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/latency-64.exe" "$src/probe_latency.c" -ld3d11 -ldxgi -luuid
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/modes-64.exe" "$src/probe_modes.c" -luser32
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/update-32.exe" "$src/probe_update.c" -ld3d11 -ld3dcompiler -ldxguid -luuid
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/update-64.exe" "$src/probe_update.c" -ld3d11 -ld3dcompiler -ldxguid -luuid
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/constants-32.exe" "$src/probe_constants.c" -ld3d11 -ld3dcompiler -ldxguid -luuid
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/constants-64.exe" "$src/probe_constants.c" -ld3d11 -ld3dcompiler -ldxguid -luuid
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/gl-end-64.exe" "$src/probe_gl_end.c" -lopengl32 -lgdi32 -luser32
"$cc/x86_64-w64-mingw32-clang" -O2 -o "$work/bin/suspend-64.exe" "$src/probe_suspend.c" -lntdll
"$cc/x86_64-w64-mingw32-clang" -O2 -DTWO_SIGNALS -o "$work/bin/two-signals-64.exe" "$src/probe_suspend.c" -lntdll
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/sandbox-32.exe" "$src/probe_sandbox.c" -lws2_32

# Without winedbg, a probe that crashes just ends, instead of opening a dialog.
# The seh trace is only there to recognise the known crash in a failed probe.
export WINEDEBUG=-all,+pid,+seh WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d;winedbg.exe=d" DXMT_LOG_LEVEL=none
failed=0
report() { # name status output
  if [ "$2" -eq 0 ]; then
    echo "PASS  $1"
  else
    echo "FAIL  $1 (exit status $2)"
    [ -z "$3" ] || sed 's/^/      /' <<< "$3"
    if [ -f "$work/$1.err" ]; then
      # Wine's and DXMT's own error lines, then whether this is the known crash.
      grep -E '(^|:)err:' "$work/$1.err" | grep -vE 'err:(ole|setupapi)' | tail -5 | sed 's/^/      /' || true
      python3 -I "$root/tests/harness/faults.py" "$engine" "$work/$1.err" | sed 's/^/      /' || true
    fi
    failed=1
  fi
}

run_probe() { # name [seconds]
  local status=0
  # macOS has no timeout command, so let perl's alarm stop a hung probe. The
  # alarm only stops Wine's loader. The program itself keeps running, and would
  # keep a pipe open, so its output goes to files and the server is told to end it.
  # They're in the run directory, because the sandbox lets it write only there.
  perl -e 'alarm shift; exec @ARGV' "${2:-180}" "$root/tools/sandbox/sandboxed-wine" --engine "$engine" \
    --run-dir "$work/run" --read "$work/bin" -- "Z:$work/bin/$1.exe" > "$work/run/out" 2> "$work/run/err" || status=$?
  if [ "$status" -eq 142 ]; then
    stop_wine
    echo "timed out after ${2:-180} seconds" >> "$work/run/out"
  fi
  cat "$work/run/out"
  cat "$work/run/err" >&2
  return "$status"
}

for probe in d3d11-32 d3d11-64 update-32 update-64 d3d8-32; do
  status=0
  out=$(run_probe "$probe" 2>"$work/$probe.err") || status=$?
  # Wine 8.16 crashes before the probe can print anything. 64-bit is fine, so
  # it's that version's early 32-bit support.
  if [ "$probe" = d3d8-32 ] && [ "$status" -ne 0 ] && [ -z "$out" ] &&
    [ "$(basename "$engine")" = prebuilt-wine-8.16-3shain-dxmt-0.81 ]; then
    echo "KNOWN $probe: 32-bit Direct3D 8 crashes at startup with this Wine"
  else
    report "$probe" "$status" "$out"
  fi
done

# Without our change to wow64cpu.dll this crashes or hangs, usually without
# printing anything. When it passes, it takes a few seconds.
status=0
out=$(run_probe wow64-switch-32 60 2>/dev/null) || status=$?
if [ "$status" -ne 0 ] && [[ $(basename "$engine") == prebuilt-* ]]; then
  echo "KNOWN wow64-switch-32: 32-bit programs can crash at random with this Wine (docs/feasibility.md says why)"
else
  report wow64-switch-32 "$status" "$out"
fi

# Without our change to Wine's server, macOS runs these threads on its slow cores.
status=0
out=$(run_probe priority-64 60 2>/dev/null) || status=$?
if [ "$status" -ne 0 ] && [ "$(basename "$engine")" = prebuilt-wine-11.23-dxmt-0.81 ]; then
  echo "KNOWN priority-64: threads with a low priority are slow with this Wine, which makes the sound of some games repeat"
else
  report priority-64 "$status" "$out"
fi

# DXMT 0.81 freed shaders that were still being compiled when a program quit.
for probe in quit-32 quit-64; do
  status=0
  out=$(run_probe "$probe" 2>"$work/$probe.err") || status=$?
  if [ "$status" -ne 0 ] && [[ $(basename "$engine") == prebuilt-* ]]; then
    echo "KNOWN $probe: a program that quits while its shaders are compiled can hang or crash with this DXMT"
  else
    report "$probe" "$status" "$out"
  fi
done

# DXMT 0.81 waited for each frame when a game asked for the default latency with a 0.
for probe in latency-32 latency-64; do
  status=0
  out=$(run_probe "$probe" 2>"$work/$probe.err") || status=$?
  if [ "$status" -ne 0 ] && ! grep -q '"default-frame-latency"' "$engine/engine.json" 2>/dev/null; then
    echo "KNOWN $probe: some games run at half their speed with this DXMT, such as Need for Speed: Most Wanted"
  else
    report "$probe" "$status" "$out"
  fi
done

# DXMT 0.81 gave a shader that reads past the end of its constants whatever is in that memory.
for probe in constants-32 constants-64; do
  status=0
  out=$(run_probe "$probe" 2>"$work/$probe.err") || status=$?
  if [ "$status" -ne 0 ] && ! grep -q '"past-constants"' "$engine/engine.json" 2>/dev/null; then
    echo "KNOWN $probe: parts of a picture can be missing for a moment with this DXMT, such as a bonnet in Need for Speed: Most Wanted"
  else
    report "$probe" "$status" "$out"
  fi
done

# Without our change to Wine, games are offered all rates that a display has.
status=0
out=$(run_probe modes-64 60 2>"$work/modes-64.err") || status=$?
if [ "$status" -ne 0 ] && ! grep -q '"even-display-rates"' "$engine/engine.json" 2>/dev/null; then
  echo "KNOWN modes-64: games can choose a rate like 100 Hz with this Wine, on which 60 frames a second aren't even"
else
  report modes-64 "$status" "$out"
fi

# Without our change to Wine, the main thread can use an OpenGL context once more after its end.
status=0
out=$(run_probe gl-end-64 60 2>"$work/gl-end-64.err") || status=$?
if [ "$status" -ne 0 ] && ! grep -q '"opengl-context-end"' "$engine/engine.json" 2>/dev/null; then
  echo "KNOWN gl-end-64: programs can crash at random with this Wine when they delete an OpenGL context, mostly at their start"
else
  report gl-end-64 "$status" "$out"
fi

# Without our change to Wine, a thread that is suspended on its way out of a system call is shown with registers of Wine's own.
status=0
out=$(run_probe suspend-64 60 2>"$work/suspend-64.err") || status=$?
if [ "$status" -ne 0 ] && ! grep -q '"suspended-registers"' "$engine/engine.json" 2>/dev/null; then
  echo "KNOWN suspend-64: programs that suspend their threads can crash at random with this Wine, as browsers, launchers and garbage collectors do"
else
  report suspend-64 "$status" "$out"
fi

# Without our change to Wine, a thread can't be suspended at the very moment when it raises a signal of its own.
status=0
out=$(run_probe two-signals-64 60 2>"$work/two-signals-64.err") || status=$?
if [ "$status" -ne 0 ] && ! grep -q '"two-signals-at-once"' "$engine/engine.json" 2>/dev/null; then
  echo "KNOWN two-signals-64: programs that suspend their threads can crash with this Wine when those also use exceptions"
else
  report two-signals-64 "$status" "$out"
fi

# DXMT says why it can't open a window on stderr, so keep that and let it speak.
for probe in d3d11-window-32 d3d11-window-64; do
  status=0
  out=$(DXMT_LOG_LEVEL=error DXMT_LOG_PATH=none MVK_CONFIG_LOG_LEVEL=1 run_probe "$probe" 2>"$work/$probe.err") || status=$?
  if [ "$status" -ne 0 ] && [ "$(basename "$engine")" = prebuilt-wine-11.23-dxmt-0.81 ] &&
    grep -q 'no exported symbols needed by DXMT' "$work/$probe.err"; then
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

for reach in local internet; do
  status=0
  out=$("$root/tests/sandbox-breakout-test.sh" "--$reach" 2>&1) || status=$?
  report "sandbox-breakout-$reach" "$status" "$out"
done
exit $failed
