#!/bin/bash
# Proves that tools/sandbox/sandboxed-wine blocks what it claims to block.
#
#   tests/sandbox-test.sh ENGINE_DIR PROBE_EXE
#
# Runs the same probe twice. Outside the sandbox every attempt must succeed, which
# shows the probe works. Inside it every attempt must fail. A third run gets one folder
# it may write to, and only that may work. A fourth has the internet, and may connect.
# Then a bottle in which nothing happens mustn't keep the processor busy.
set -euo pipefail

[ $# -eq 2 ] || { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
engine=$(cd "$1" && pwd -P)
probe_dir=$(cd "$(dirname "$2")" && pwd -P)
probe=$probe_dir/$(basename "$2")

cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
mkdir -p "$cache"
work=$(mktemp -d "$cache/sandbox-test.XXXXXX")
listener=''
cleanup() {
  if [ -n "$listener" ]; then
    kill "$listener" 2>/dev/null || true
    wait "$listener" 2>/dev/null || true
  fi
  for p in "$work/open/prefix" "$work/boxed/prefix"; do
    [ ! -d "$p" ] || WINEPREFIX=$p "$engine/bin/wineserver" -k 2>/dev/null || true
  done
  rm -rf "$work"
}
trap cleanup EXIT

mkdir -p "$work/canary" "$work/games/x" "$work/open/home" "$work/open/prefix"
echo secret > "$work/canary/secret.txt"

python3 -I -c '
import socket, sys
s = socket.create_server(("127.0.0.1", 0))
print(s.getsockname()[1], flush=True)
while True: s.accept()[0].close()' > "$work/port" &
listener=$!
for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
port=$(cat "$work/port")

# The seh trace is only there to recognise the known Wine crash after a failure.
export WINEDEBUG=-all,+pid,+seh WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d"
args=("Z:$probe" "Z:$work/canary/secret.txt" "Z:$work/canary" "$port")

open=$(HOME=$work/open/home WINEPREFIX=$work/open/prefix "$engine/bin/wine" "${args[@]}" 2>"$work/open.err" | tr -d '\r') || true
boxed=$("$root/tools/sandbox/sandboxed-wine" --engine "$engine" --run-dir "$work/boxed" --read "$probe_dir" -- "${args[@]}" 2>"$work/boxed.err" | tr -d '\r') || true

# The server opens the files, and keeps the rules that it was started with.
WINEPREFIX=$work/boxed/prefix "$engine/bin/wineserver" -w
work_real=$(cd "$work" && pwd -P)
args[1]="Z:$work_real/canary/secret.txt" args[2]="Z:$work_real/games"
games=$("$root/tools/sandbox/sandboxed-wine" --engine "$engine" --run-dir "$work/boxed" --read "$probe_dir" --write "$work_real/games" -- "${args[@]}" 2>"$work/games.err" | tr -d '\r') || true

WINEPREFIX=$work/boxed/prefix "$engine/bin/wineserver" -w
args[1]="Z:$work/canary/secret.txt" args[2]="Z:$work/canary"
# With the short PATH that the app starts it with.
internet=$(PATH=/usr/bin:/bin "$root/tools/sandbox/sandboxed-wine" --engine "$engine" --run-dir "$work/boxed" --read "$probe_dir" --internet -- "${args[@]}" 2>"$work/internet.err" | tr -d '\r') || true

echo "outside: $(echo "$open" | tr '\n' ' ')"
echo "inside:  $(echo "$boxed" | tr '\n' ' ')"
echo "folder:  $(echo "$games" | tr '\n' ' ')"
echo "internet: $(echo "$internet" | tr '\n' ' ')"

fail=0
[ "$open" = $'read=1 list=1 write=1 connect=1\nown_drive=1' ] || { echo "FAIL: the probe should reach everything outside the sandbox"; fail=1; python3 -I "$root/tests/harness/faults.py" "$engine" "$work/open.err" || true; }
[ "$boxed" = $'read=0 list=0 write=0 connect=0\nown_drive=1' ] || { echo "FAIL: the sandbox let something through, or broke Wine"; grep -v ':seh:' "$work/boxed.err" | tail -20; python3 -I "$root/tests/harness/faults.py" "$engine" "$work/boxed.err" || true; fail=1; }
[ "$games" = $'read=0 list=1 write=1 connect=0\nown_drive=1' ] || { echo "FAIL: only the folder to write to should be open"; grep -v ':seh:' "$work/games.err" | tail -20; python3 -I "$root/tests/harness/faults.py" "$engine" "$work/games.err" || true; fail=1; }
[ "$internet" = $'read=0 list=0 write=0 connect=1\nown_drive=1' ] || { echo "FAIL: only connections should be open"; grep -v ':seh:' "$work/internet.err" | tail -20; python3 -I "$root/tests/harness/faults.py" "$engine" "$work/internet.err" || true; fail=1; }

# Prints how many seconds of processor time each program in a bottle took that waits
# for 8 seconds, leaving out those that took less than 2.
busy() { # sandbox options...
  WINEPREFIX=$work/boxed/prefix "$engine/bin/wineserver" -w
  sleep 12 | "$root/tools/sandbox/sandboxed-wine" --engine "$engine" --run-dir "$work/boxed" "$@" -- cmd /c 'set /p x=' > /dev/null 2>&1 &
  sleep 3
  before=$(processor_time)
  sleep 8
  processor_time | while read -r pid now name; do
    was=$(echo "$before" | awk -v pid="$pid" '$1 == pid { print $2 }')
    awk -v now="$now" -v was="${was:-0}" -v name="$name" 'BEGIN { if (now - was >= 2) printf "%s took %.1f s ", name, now - was }'
  done
  [ -n "$before" ] || echo "nothing ran"
  WINEPREFIX=$work/boxed/prefix "$engine/bin/wineserver" -k || true
  wait $! || true
}
processor_time() { # of everything that has a file of the bottle open: pid, seconds, name
  local pids
  pids=$(lsof -t +D "$work/boxed/prefix" 2>/dev/null | paste -sd, -) || true
  [ -z "$pids" ] || ps -o pid=,time=,command= -p "$pids" | awk '{ split($2, t, ":"); print $1, t[1] * 60 + t[2], $3 }'
}
for option in "" --internet; do
  result=$(busy $option)
  echo "idle${option:+ $option}: ${result:-nothing is busy}"
  [ -z "$result" ] || { echo "FAIL: a bottle in which nothing happens keeps the processor busy"; fail=1; }
done
[ $fail -eq 0 ] && echo "PASS"
exit $fail
