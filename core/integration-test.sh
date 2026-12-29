#!/bin/bash
# Tests bma end to end: creates bottles with a real engine and runs the programs
# in tests/probes through it.
#
#   core/integration-test.sh ENGINE_DIR
#
# Needs the compiler that tools/fetch-prebuilt-engine.sh installs. Everything it
# creates goes in a temporary directory, never in the real bottles directory.
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
core=$(cd "$(dirname "$0")" && pwd -P)
root=$(dirname "$core")
engine=$(cd "$1" && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin

swift build --package-path "$core" --product bma >&2
bma=$(swift build --package-path "$core" --show-bin-path)/bma
[ -x "$bma" ] || { echo "bma wasn't built" >&2; exit 1; }

# The space checks that paths are passed on in one piece.
work=$(mktemp -d "$cache/bma test.XXXXXX")
listener=''
# Processes of this test whose arguments or environment contain TEXT, as "PID COMMAND ENVIRONMENT".
ours() { ps -Ewwaxo pid=,command= | grep -F "WINEPREFIX=$work/" | grep -F -- "$1" | grep -v grep || true; }
cleanup() {
  if [ -n "$listener" ]; then
    kill "$listener" 2>/dev/null || true
    wait "$listener" 2>/dev/null || true
  fi
  for prefix in "$work"/bottles/*/data/prefix "$work"/bottles/.*/data/prefix; do
    [ ! -d "$prefix" ] || WINEPREFIX=$prefix "$engine/bin/wineserver" -k 2>/dev/null || true
  done
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/cache/engines" "$work/bin" "$work/canary" "$work/relay"
ln -s "$engine" "$work/cache/engines/"
export BMA_CACHE=$work/cache BMA_BOTTLES=$work/bottles

src=$root/tests/probes
for arch in 32:i686 64:x86_64; do
  bits=${arch%%:*} clang=$cc/${arch#*:}-w64-mingw32-clang
  "$clang" -O2 -o "$work/bin/d3d11-$bits.exe" "$src/probe_d3d11.c" -ld3d11 -ldxgi -ld3dcompiler -luuid
  "$clang" -O2 -o "$work/bin/d3d11-window-$bits.exe" "$src/probe_d3d11_window.c" -ld3d11 -luuid -luser32
  mkdir -p "$work/disc-$bits"
  "$clang" -O2 -o "$work/disc-$bits/setup.exe" "$src/probe_installer.c" -lole32 -lshell32 -luuid
  "$clang" -O2 -o "$work/bin/sandbox-$bits.exe" "$src/probe_sandbox.c" -lws2_32
  printf '#include <windows.h>\nint main(void) { Sleep(INFINITE); }\n' | "$clang" -x c -o "$work/bin/sleep-$bits.exe" -
  printf 'int main(void) { *(volatile int *)16 = 1; }\n' | "$clang" -x c -o "$work/bin/crash-$bits.exe" -
done
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/d3d8-32.exe" "$src/probe_d3d8.c" -ld3d8 -lgdi32 -luser32
"$cc/i686-w64-mingw32-clang" -O2 -o "$work/bin/port-32.exe" "$root/tests/programs/asks_port.c" -lws2_32
clang -O2 -o "$work/relay/answers" "$root/tests/programs/answers_port.c"

failed=0
known=0
# Wine 11.23 sometimes crashes in 32-bit programs, with or without bma. Only the
# crash that this pattern describes is excused, and it's always reported.
known_crash=''
# expect NAME EXIT_CODE TEXT COMMAND...: checks the exit code and that the output has TEXT.
expect() {
  local name=$1 code=$2 text=$3 status=0
  shift 3
  # macOS has no timeout command, so let perl's alarm stop a hung command.
  perl -e 'alarm shift; exec @ARGV' 180 "$@" > "$work/out" 2>&1 < /dev/null || status=$?
  if [ "$status" -eq "$code" ] && grep -qF -- "$text" "$work/out"; then
    echo "PASS  $name (exit $status)"
  elif [ -n "$known_crash" ] && grep -qE -- "$known_crash" "$work/out"; then
    echo "KNOWN ENGINE CRASH  $name (exit $status)"
    grep -E -- "$known_crash" "$work/out" | sed 's/^/      /'
    known=1
  else
    echo "FAIL  $name (exit $status, wanted $code with \"$text\")"
    sed 's/^/      /' "$work/out"
    failed=1
  fi
}
check() { # NAME COMMAND...
  local name=$1
  shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; failed=1; fi
}
bottle_dir() { "$bma" bottle list | awk -v n="$1  " 'index($0, n) == 1 { sub(/^.*  \//, "/"); print }'; }
no_outside_links() { # every link in the Windows user folders has to stay in the bottle
  [ -d "$1/data/prefix/drive_c/users" ] && [ -z "$(find "$1/data/prefix/drive_c" -type l ! -lname "$1/*")" ]
}
wait_for_log() { # BOTTLE PROGRAM LINE, which can come after `bma run` has ended
  for _ in $(seq 100); do "$bma" logs "$1" --program "$2" | grep -qxF -- "$3" && return 0; sleep 0.1; done
  "$bma" logs "$1" | tail -5
  return 1
}
wait_for_state() { # BOTTLE STATE
  for _ in $(seq 100); do "$bma" bottle list | grep -q "^$1 .* $2  " && return 0; sleep 0.1; done
  return 1
}

wait_for_game() { # GAME STATE
  for _ in $(seq 300); do "$bma" game list | grep -q "^$1 *$2 " && return 0; sleep 0.1; done
  "$bma" game list
  return 1
}

# Starts creating a bottle and kills bma with SIGNAL while Windows is being set up.
interrupt_create() { # SIGNAL
  "$bma" bottle create "Interrupted" > /dev/null 2>&1 &
  local creating=$!
  for _ in $(seq 300); do [ -z "$(ours wineserver)" ] || break; sleep 0.1; done
  [ -n "$(ours wineserver)" ] || return 1
  kill "-$1" "$creating"
  wait "$creating" 2>/dev/null || true
}
nothing_left() {
  for _ in $(seq 50); do
    [ -n "$(ours /.creating-)" ] || [ -n "$(find "$work/bottles" -maxdepth 1 -name '.creating-*')" ] || return 0
    sleep 0.1
  done
  ours /.creating- | cut -c1-200
  return 1
}

# Wine starts a window that asks to download Mono or Gecko if it doesn't find the
# version it wants. bma keeps that window from opening, but the log shows the attempt.
no_install_request() { # BOTTLE_DIR
  local log="$1/logs/0000 setup.log"
  grep -q CreateProcess "$log" || { echo "the setup log doesn't show which programs ran"; return 1; }
  ! grep -E 'install_(mono|gecko)' "$log" | cut -c1-200 | grep .
}

had_wine=$([ -e "$HOME/.wine" ] && echo yes || echo no)

expect "engine is found" 0 "$(basename "$engine")" "$bma" engines
check "closing the terminal interrupts create" interrupt_create HUP
check "nothing is left of it" nothing_left
check "create is killed" interrupt_create KILL
expect "create a bottle" 0 'Created "First one"' "$bma" bottle create "First one" --no-sandbox
expect "second bottle with the same name" 1 "already a bottle" "$bma" bottle create "first ONE"
check "the next create cleans up after a killed one" nothing_left
first=$(bottle_dir "First one")
check "Wine didn't ask to install Mono or Gecko" no_install_request "$first"
check "bottle is in the temporary directory" test -d "$work/bottles/$(basename "$first")/data/prefix/drive_c/windows"
check "no links to personal folders" no_outside_links "$first"

# Some engines include DXMT but can't show its picture in a window, so bma turns it
# down there. The probes draw off screen, which works everywhere with --force.
dxmt=()
if "$bma" methods | grep -q '^dxmt: .*(not working)'; then
  dxmt=(--method dxmt --force)
  expect "DXMT that can't open windows is refused" 125 "in a window" "$bma" run "First one" "$work/bin/d3d11-32.exe" --method dxmt
  expect "DXMT that can't open windows isn't recommended" 125 "no graphics method" "$bma" run "First one" "$work/bin/d3d11-32.exe"
else
  expect "32-bit DirectX 11 in a window" 0 "PASS presented" "$bma" run "First one" "$work/bin/d3d11-window-32.exe"
  expect "64-bit DirectX 11 in a window" 0 "PASS presented" "$bma" run "First one" "$work/bin/d3d11-window-64.exe"
fi
expect "32-bit DirectX 11" 0 "PASS shaders ran" "$bma" run "First one" "$work/bin/d3d11-32.exe" ${dxmt[@]+"${dxmt[@]}"}
expect "64-bit DirectX 11" 0 "PASS shaders ran" "$bma" run "First one" "$work/bin/d3d11-64.exe" ${dxmt[@]+"${dxmt[@]}"}
if "$bma" methods --for "$work/bin/d3d8-32.exe" | grep -q '^wine: .*(recommended)'; then
  # Two places in Wine 11.23's wow64cpu.dll. Other builds have other addresses.
  if [ "$("$engine/bin/wine" --version)" = wine-11.23 ]; then
    known_crash='read access to (00002EC5 at address [0-9A-F]*1135|00002DC1 at address [0-9A-F]*1239) '
  fi
  expect "32-bit DirectX 8" 0 "PASS D3D8 draw" "$bma" run "First one" "$work/bin/d3d8-32.exe"
  known_crash=''
else
  expect "DirectX 8 is refused where it crashes" 125 "crash when they start" "$bma" run "First one" "$work/bin/d3d8-32.exe"
fi
expect "32-bit exit code is passed on" 64 "usage: probe_sandbox" "$bma" run "First one" "$work/bin/sandbox-32.exe"
expect "64-bit exit code is passed on" 64 "usage: probe_sandbox" "$bma" run "First one" "$work/bin/sandbox-64.exe"
expect "unsuitable method is refused" 125 "The program uses DirectX 8" "$bma" run "First one" "$work/bin/d3d8-32.exe" --method dxmt
expect "missing method is refused" 125 "Not installed" "$bma" run "First one" "$work/bin/d3d11-64.exe" --method d3dmetal
expect "log is kept" 0 "usage: probe_sandbox" "$bma" logs "First one"

echo secret > "$work/canary/secret.txt"
python3 -I -c '
import socket
s = socket.create_server(("127.0.0.1", 0))
print(s.getsockname()[1], flush=True)
while True: s.accept()[0].close()' > "$work/port" &
listener=$!
for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
reach=(-- "Z:$work/canary/secret.txt" "Z:$work/canary" "$(cat "$work/port")")
expect "32-bit program reaches files and network without the sandbox" 1 "read=1 list=1 write=1 connect=1" "$bma" run "First one" "$work/bin/sandbox-32.exe" "${reach[@]}"
expect "32-bit program is contained by --sandbox" 0 "read=0 list=0 write=0 connect=0" "$bma" run "First one" "$work/bin/sandbox-32.exe" --sandbox "${reach[@]}"
expect "64-bit program is contained by --sandbox" 0 "read=0 list=0 write=0 connect=0" "$bma" run "First one" "$work/bin/sandbox-64.exe" --sandbox "${reach[@]}"
expect "DirectX 11 in the sandbox" 0 "PASS shaders ran" "$bma" run "First one" "$work/bin/d3d11-64.exe" --sandbox ${dxmt[@]+"${dxmt[@]}"}
expect "bottle stays sandboxed without --sandbox" 0 "read=0 list=0 write=0 connect=0" "$bma" run "First one" "$work/bin/sandbox-64.exe" "${reach[@]}"

"$bma" run "First one" "$work/bin/sleep-64.exe" > /dev/null 2>&1 &
sleeper=$!
check "bottle shows as running" wait_for_state "First one" "running (sandbox)"
# Wine's server opens files for all programs, in the sandbox of the first one.
mkdir "$work/other tools"
cp "$work/bin/sandbox-64.exe" "$work/other tools/tool.exe"
expect "a second program from the same folder runs" 0 "read=0 list=0 write=0 connect=0" "$bma" run "First one" "$work/bin/sandbox-64.exe" "${reach[@]}"
expect "one from another folder is refused with a reason" 125 "Stop the bottle first, or put the program in the bottle" "$bma" run "First one" "$work/other tools/tool.exe" "${reach[@]}"
expect "sandbox can't be turned off while programs run" 1 "still running" "$bma" bottle sandbox "First one" off
expect "running bottle isn't duplicated" 1 "still running" "$bma" bottle duplicate "First one" "Copy"
expect "running bottle isn't deleted" 1 "still running" "$bma" bottle delete "First one" --yes
expect "stop" 0 "Stopped" "$bma" stop "First one"
wait "$sleeper" && status=0 || status=$?
check "bma run ends when the bottle is stopped (exit $status)" test "$status" -ne 0
expect "the other folder's program runs once the bottle is stopped" 0 "read=0 list=0 write=0 connect=0" "$bma" run "First one" "$work/other tools/tool.exe" "${reach[@]}"
"$bma" stop "First one" > /dev/null
expect "stop again" 0 "wasn't running" "$bma" stop "First one"
expect "turn the sandbox off" 0 '"First one": No sandbox.' "$bma" bottle sandbox "First one" off
expect "sandbox is off" 1 "read=1 list=1 write=1 connect=1" "$bma" run "First one" "$work/bin/sandbox-64.exe" "${reach[@]}"

"$bma" run "First one" "$work/bin/sleep-32.exe" > /dev/null 2>&1 &
sleeper=$!
check "32-bit program is running" wait_for_state "First one" "running"
expect "sandboxed and normal programs aren't mixed" 125 "already running without the sandbox" "$bma" run "First one" "$work/bin/sandbox-64.exe" --sandbox
kill -TERM "$sleeper"
wait "$sleeper" && status=0 || status=$?
check "interrupting bma run ends the program (exit $status)" wait_for_state "First one" "stopped"

expect "duplicate" 0 'to "Copy"' "$bma" bottle duplicate "First one" "Copy"
copy=$(bottle_dir "Copy")
check "copy has no links to the original" no_outside_links "$copy"
expect "program runs in the copy" 0 "PASS shaders ran" "$bma" run "Copy" "$work/bin/d3d11-32.exe" ${dxmt[@]+"${dxmt[@]}"}
expect "rename" 0 'to "Second"' "$bma" bottle rename "Copy" "Second"
expect "stop the copy" 0 "topped" "$bma" stop "Second"

# Games: the same calls as in the app, in a Windows desktop and in the sandbox.
for bits in 32 64; do
  game="TEST do not play $bits"
  mkdir -p "$work/installed/$game/Redist"
  cp "$work/bin/sleep-$bits.exe" "$work/installed/$game/play me.exe"
  cp "$work/bin/crash-$bits.exe" "$work/installed/$game/crash.exe"
  cp "$work/bin/sleep-32.exe" "$work/installed/$game/Redist/vcredist_x86.exe"
  expect "$bits-bit game is added" 0 "Added \"$game\"" "$bma" game add "$work/installed/$game" --name "$game" --program "play me.exe" --engine "$(basename "$engine")"
  check "$bits-bit game is copied" test -f "$(bottle_dir "$game")/data/prefix/drive_c/Games/$game/play me.exe"
  "$bma" game play "$game" > "$work/play" 2>&1 &
  player=$!
  check "$bits-bit game shows as running" wait_for_game "$game" running
  sleep 3
  check "$bits-bit game runs in a desktop" pgrep -qf "explorer(\.exe)? /desktop=TEST-do-not-play-$bits,1280x720 C:"
  check "$bits-bit game is still running" wait_for_game "$game" running
  expect "$bits-bit game isn't started a second time" 125 "is already running" "$bma" game play "$game"
  expect "$bits-bit game is stopped" 0 "Stopped" "$bma" stop "$game"
  wait "$player" 2>/dev/null || true
  check "$bits-bit game shows as stopped" wait_for_game "$game" stopped
  "$bma" game play "$game" > "$work/play" 2>&1 &
  player=$!
  check "$bits-bit game plays again" wait_for_game "$game" running
  sleep 2
  kill -KILL "$player"
  wait "$player" 2>/dev/null || true
  sleep 1
  check "$bits-bit game carries on after bma is gone" wait_for_game "$game" running
  expect "$bits-bit game can still be stopped" 0 "Stopped" "$bma" stop "$game"
  expect "a crash of a $bits-bit game is added" 0 'Added "TEST crash' "$bma" game add "$work/installed/$game" --name "TEST crash $bits" --program crash.exe --bottle "$game"
  expect "a crash of a $bits-bit game is explained" 1 "TEST crash $bits crashed" "$bma" game play "TEST crash $bits"
  expect "a $bits-bit game is renamed" 0 "to \"TEST renamed $bits\"" "$bma" game rename "TEST crash $bits" "TEST renamed $bits"
  expect "$bits-bit bottle stops" 0 "topped" "$bma" stop "$game"
done

# Installers: the installer's folder can be read, and its shortcut says what the game is.
for bits in 32 64; do
  game="TEST installed $bits"
  cp "$work/bin/sleep-$bits.exe" "$work/disc-$bits/payload.bin"
  expect "$bits-bit installer installs a game" 0 'bin\play.exe' "$bma" game install "$work/disc-$bits/setup.exe" --name "$game" --engine "$(basename "$engine")"
  expect "$bits-bit installed game is listed" 0 "$game" "$bma" game list
  check "$bits-bit game got its shortcut's arguments" grep -q 'the shortcut' "$(bottle_dir "$game")/bottle.json"
  "$bma" game play "$game" > "$work/play" 2>&1 &
  player=$!
  check "$bits-bit installed game runs" wait_for_game "$game" running
  expect "$bits-bit installed game is stopped" 0 "Stopped" "$bma" stop "$game"
  wait "$player" 2>/dev/null || true
done
rm "$work/disc-64/payload.bin"
expect "a failed installer is reported" 1 "It installed no programs" "$bma" game install "$work/disc-64/setup.exe" --name "TEST failed" --engine "$(basename "$engine")"

# The choice for a new bottle. The program run afterwards shows what everything in it can reach.
reaches="read=1 list=1 write=1 connect=1" contained="read=0 list=0 write=0 connect=0"
cp "$work/bin/sleep-64.exe" "$work/disc-64/payload.bin"
expect "create a bottle with the sandbox" 0 'Created "TEST boxed"' "$bma" bottle create "TEST boxed" --engine "$(basename "$engine")"
expect "a new bottle is contained" 0 "$contained" "$bma" run "TEST boxed" "$work/bin/sandbox-64.exe" "${reach[@]}"
expect "give it the internet" 0 '"TEST boxed": Sandbox with internet.' "$bma" bottle sandbox "TEST boxed" internet
expect "with internet, it reaches the network but no files" 1 "read=0 list=0 write=0 connect=1" "$bma" run "TEST boxed" "$work/bin/sandbox-64.exe" "${reach[@]}"
expect "take the internet away" 0 '"TEST boxed": Sandbox.' "$bma" bottle sandbox "TEST boxed" on
expect "it's contained again" 0 "$contained" "$bma" run "TEST boxed" "$work/bin/sandbox-64.exe" "${reach[@]}"
# A port on this Mac, and a helper that answers there while something runs in the bottle.
udp=$(python3 -I -c 'import socket; s = socket.socket(type=socket.SOCK_DGRAM); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
expect "open a port, with a helper" 0 "\"$work/relay/answers\" $udp" "$bma" bottle ports "TEST boxed" "$udp" --helper "$work/relay/answers" -- "$udp"
expect "a program talks to the helper" 0 "answer: you said hello" "$bma" run "TEST boxed" "$work/bin/port-32.exe" -- "$udp"
check "the helper got it" wait_for_log "TEST boxed" answers "got: hello"
check "the helper is asked to end after the program" wait_for_log "TEST boxed" answers "my input has ended"
check "the helper is gone" test -z "$(pgrep -f "$work/relay/answers")"
expect "otherwise it's contained" 0 "$contained" "$bma" run "TEST boxed" "$work/bin/sandbox-64.exe" "${reach[@]}"
expect "close the port" 0 "has no ports" "$bma" bottle ports "TEST boxed" --none
expect "the port is closed" 1 "error 10013" "$bma" run "TEST boxed" "$work/bin/port-32.exe" -- "$udp"
# Launchers start with Windows and stay. One that did so here would keep the change waiting.
cp "$work/bin/sleep-64.exe" "$(bottle_dir "TEST boxed")/data/prefix/drive_c/launcher.exe"
expect "a program starts with Windows" 0 "" "$bma" run "TEST boxed" 'C:\windows\system32\reg.exe' -- add 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run' /v Launcher /d 'C:\launcher.exe'
ln -s "$engine" "$work/cache/engines/another-engine"
expect "change the engine of its bottle" 0 '"TEST boxed" uses another-engine now' "$bma" bottle engine "TEST boxed" another-engine
check "its settings are still there" grep -q '"Launcher"="C:\\\\launcher.exe"' "$(bottle_dir "TEST boxed")/data/prefix/user.reg"
rm "$work/cache/engines/another-engine"
expect "a game is contained" 0 "$contained" "$bma" run "TEST do not play 64" "$work/bin/sandbox-64.exe" "${reach[@]}"
expect "an installed game is contained" 0 "$contained" "$bma" run "TEST installed 64" "$work/bin/sandbox-64.exe" "${reach[@]}"
expect "a game is added without the sandbox" 0 'Added "TEST open game"' "$bma" game add "$work/installed/TEST do not play 64" --name "TEST open game" --program "play me.exe" --no-sandbox --engine "$(basename "$engine")"
expect "a game without the sandbox reaches files and network" 1 "$reaches" "$bma" run "TEST open game" "$work/bin/sandbox-64.exe" "${reach[@]}"
expect "asking for the sandbox in a bottle that has it off is refused" 64 "keeps its sandbox setting" "$bma" game add "$work/installed/TEST do not play 64" --bottle "TEST open game" --program "play me.exe" --sandbox
expect "an installer runs without the sandbox" 0 'bin\play.exe' "$bma" game install "$work/disc-64/setup.exe" --name "TEST open" --no-sandbox --engine "$(basename "$engine")"
expect "what it installed reaches files and network" 1 "$reaches" "$bma" run "TEST open" "$work/bin/sandbox-64.exe" "${reach[@]}"
open=$(bottle_dir "TEST open")
check "a bottle without the sandbox has no links to personal folders" no_outside_links "$open"
# A program that ran without the sandbox can leave links behind. They mustn't help a later one.
ln -s "$work/canary" "$open/data/prefix/drive_c/outside"
expect "turn the sandbox on later" 0 '"TEST open": Sandbox.' "$bma" bottle sandbox "TEST open" on
expect "a link doesn't lead out of the sandbox" 0 "$contained" "$bma" run "TEST open" "$work/bin/sandbox-64.exe" -- 'C:\outside\secret.txt' 'C:\outside' "$(cat "$work/port")"
mv "$open/data/prefix/drive_c" "$open/data/prefix/moved"
ln -s "$work/canary" "$open/data/prefix/drive_c"
expect "a link in place of drive C is refused" 125 "it's a link" "$bma" run "TEST open" "$work/bin/sandbox-64.exe" "${reach[@]}"

ln -s "$work/canary" "$first/data/prefix/drive_c/outside"
expect "delete" 0 'Deleted "First one"' "$bma" bottle delete "First one" --yes
check "bottle is gone" test ! -e "$first"
check "delete didn't follow a link" test -f "$work/canary/secret.txt"
check "~/.wine wasn't created" test "$had_wine" = "$([ -e "$HOME/.wine" ] && echo yes || echo no)"
[ $known -eq 0 ] || echo "The engine crashed in a known way, so not everything was tested. Run this again to get a full result."
exit $failed
