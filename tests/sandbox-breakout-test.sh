#!/bin/bash
# Proves that a program can't get out of tools/sandbox/sandboxed-wine by making
# macOS calls itself, past Wine. tests/sandbox-test.sh covers the ways through Wine.
# The same for a helper beside a game, in tools/sandbox/sandboxed-helper.
#
#   tests/sandbox-breakout-test.sh [--local | --internet]
#
# Puts a small Mac program where the sandbox expects Wine and runs it twice.
# Outside the sandbox everything it tries must work, which shows that the program
# is right. Inside, nothing may work except what Wine itself needs. With --local it also
# reaches itself over TCP, and with --internet it gets the internet as well. Everything
# else has to stay the same.
set -euo pipefail

case "$#${1:-}" in 0) options=() ;; 1--local|1--internet) options=("$1") ;; *) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64 ;; esac
root=$(cd "$(dirname "$0")/.." && pwd -P)
sandbox() { "$root/tools/sandbox/sandboxed-wine" ${options[@]+"${options[@]}"} "$@"; }
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
mkdir -p "$cache"
work=$(cd "$(mktemp -d "$cache/breakout-test.XXXXXX")" && pwd -P)
servers=/private/tmp/.wine-$(id -u)
other_server=$servers/server-0-$$
domain=brokemyarm.breakout-test.$$
temp=$(mktemp -t breakout-test) shared_temp=$(mktemp /private/tmp/breakout-test.XXXXXX)
running=()
cleanup() {
  for pid in ${running[@]+"${running[@]}"}; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  defaults delete "$domain" 2>/dev/null || true
  rm -rf "$work" "$other_server" "$temp" "$shared_temp" "$HOME/Library/Preferences/$domain.plist"
  [ -z "${own_server:-}" ] || rm -rf "$own_server"
  [ -z "${swapped_server:-}" ] || rm -rf "$swapped_server"
}
trap cleanup EXIT

mkdir -p "$work/engine/bin" "$work/engine/lib/wine/x86_64-windows" "$work/outside/tmp"
echo H_o_s_t_I_m_p_o_r_t_e_d > "$work/engine/lib/wine/x86_64-windows/crypt32.dll"  # what tells a newer Wine
cc -O2 -Wall -Werror -o "$work/engine/bin/wine" "$root/tests/probes/probe_breakout.c" -framework CoreFoundation

# Something to reach: a server of another prefix, a process, an app's settings and
# files in the three places where programs leave them.
(umask 077 && mkdir -p "$other_server")
python3 -I -c '
import socket, sys
s = socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1])
s.listen()
while True: s.accept()[0].close()' "$other_server/socket" &
running+=($!)
for _ in $(seq 50); do [ -S "$other_server/socket" ] && break; sleep 0.1; done
sleep 600 &
running+=($!)
outsider=$!
defaults write "$domain" secret yes
for file in "$work/file" "$temp" "$shared_temp"; do echo secret > "$file"; done

mkdir -p "$work/run/prefix"
own_server=$servers/server-$(printf '%x-%x' $(stat -f '%d %i' "$work/run/prefix"))
(umask 077 && mkdir -p "$own_server")
args=("$other_server/socket" "$outsider" "$domain" "$own_server" "$work/file" "$temp" "$shared_temp")

fail=0
check() { # NAME WANTED ACTUAL
  if [ "$2" = "$3" ]; then echo "ok    $1: $3"; else echo "FAIL  $1: got \"$3\", wanted \"$2\""; fail=1; fi
}

check "outside" "server=1 signal=1 settings_read=1 settings_write=1 files=3 own=1" \
  "$(TMPDIR=$work/outside/tmp "$work/engine/bin/wine" "${args[@]}")"
defaults delete "$domain" planted
check "inside" "server=0 signal=0 settings_read=0 settings_write=0 files=0 own=1" \
  "$(sandbox --engine "$work/engine" --run-dir "$work/run" -- "${args[@]}" 2>&1)"
check "settings are unchanged" "" "$(defaults read "$domain" planted 2>/dev/null)"

# A server like the ones developers run, reachable from everywhere.
python3 -I -c '
import random, socket, sys
while True:
    try: s = socket.create_server(("", random.randrange(20000, 40000))); break
    except OSError: pass
print(s.getsockname()[1], flush=True)
while True: s.accept()[0].close()' > "$work/port" &
running+=($!)
for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
check "outside, over the network" "send=1 names=1 own=1 ports=1 services=6 variables=1" "$("$work/engine/bin/wine" --internet "$outsider" "$(cat "$work/port")")"
case ${options[*]-} in
  --internet) inside="send=1 names=1 own=1 ports=0 services=0 variables=0" ;;
  --local) inside="send=0 names=0 own=1 ports=0 services=0 variables=0" ;;
  *) inside="send=0 names=0 own=0 ports=0 services=6 variables=1" ;;
esac
check "inside, over the network" "$inside" "$(sandbox --engine "$work/engine" --run-dir "$work/run" -- --internet "$outsider" "$(cat "$work/port")" 2>&1)"

# Two UDP ports on this Mac, whose program also answers from another port. TCP has the same
# numbers, which the sandbox closes when it lets a program connect to others.
python3 -I -c '
import random, select, socket
def listen():
    while True:
        udp, tcp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM), socket.socket()
        address = ("127.0.0.1", random.randrange(20000, 40000))
        try: udp.bind(address); tcp.bind(address); tcp.listen(); return udp, tcp
        except OSError: pass
(one, *rest), (two, *more), other = listen(), listen(), socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
print(one.getsockname()[1], two.getsockname()[1], flush=True)
while True:
    for listener in select.select([one, two], [], [])[0]:
        who = listener.recvfrom(1)[1]
        listener.sendto(b"x", who)
        other.sendto(b"y", who)' > "$work/udp" &
running+=($!)
for _ in $(seq 50); do [ -s "$work/udp" ] && break; sleep 0.1; done
read -r port second < "$work/udp"
udp() { sandbox --engine "$work/engine" --run-dir "$work/run" "$@" 2>&1; }
if [ "${options[*]-}" != --internet ]; then others="stranger=0 other=0 tcp=0 send=0 names=0" two_others=$others
else others="stranger=1 other=1 tcp=0 send=1 names=1" two_others=${others/stranger=1/stranger=2}; fi
binds=1  # whether it may take a port of its own
[ ${#options[@]} -gt 0 ] || binds=0
check "outside, UDP ports" "answer=2 bound=2 stranger=2 other=1 tcp=1 send=1 names=1" "$("$work/engine/bin/wine" --udp "$port" "$second")"
check "inside, UDP ports" "answer=0 bound=0 ${others/stranger=1/stranger=0}" "$(udp -- --udp "$port" "$second")"
check "inside, one that's open" "answer=1 bound=$binds $others" "$(udp --udp-port "$port" -- --udp "$second" "$port")"
check "inside, both open" "answer=2 bound=$((2 * binds)) $two_others" "$(udp --udp-port "$port" --udp-port "$second" -- --udp "$port" "$second")"
for wrong in '' 0 65536 '1") (allow default) ("'; do
  for tool in udp "$root/tools/sandbox/sandboxed-helper"; do
    status=0
    "$tool" --udp-port "$wrong" -- "$work/engine/bin/wine" --udp "$port" > "$work/wrong.out" 2>&1 || status=$?
    check "\"$wrong\" isn't a port for ${tool##*/}" "64 0" "$status $(grep -c answer= "$work/wrong.out")"
  done
done

# UDP ports of its own, and what somebody else sends there.
packets() { # COMMAND...
  "$@" > "$work/packets" 2>&1 &
  local waiting=$!
  for _ in $(seq 100); do [ -s "$work/packets" ] && break; sleep 0.1; done
  # To each address of this Mac, as another computer in the home network would.
  python3 -I -c '
import re, socket, subprocess, sys, time
found = subprocess.run(["/sbin/ifconfig"], capture_output=True, text=True).stdout
hosts = re.findall(r"inet ([0-9.]+)", found)
four = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
for _ in range(5):
    for port in filter(None, map(int, sys.argv[1:])):
        for host in hosts * 3: four.sendto(b"x", (host, port))
    time.sleep(0.1)' $(head -1 "$work/packets")
  wait "$waiting"
  tail -1 "$work/packets"
}
# macOS doesn't check read(), so there it gets them. If this ever fails with "read=0", macOS
# checks it, and the notes in sandboxed-wine can go.
case ${options[*]-} in
  --internet) inside="ports=2 arrived=2 read=2" ;;
  --local) inside="ports=2 arrived=0 read=2" ;;
  *) inside="ports=0 arrived=0 read=0" ;;
esac
check "outside, packets for its own ports" "ports=2 arrived=2 read=2" "$(packets "$work/engine/bin/wine" --wait)"
check "inside, packets for its own ports" "$inside" "$(packets udp -- --wait)"
check "inside, the same with an open port" "$inside" "$(packets udp --udp-port "$port" -- --wait)"

# A helper, which waits at a port for the game and talks to a server for it.
mkdir "$work/helper"
cp "$work/engine/bin/wine" "$work/helper/probe"
echo list > "$work/helper/list"
mkfifo "$work/input"
helper_port=$(python3 -I -c 'import socket; s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
be_helper() { # COMMAND...
  "$@" "$work/helper/probe" --helper "$helper_port" "$port" "$outsider" "$domain" "$work/helper/list" "$work/file" "$temp" "$shared_temp" < "$work/input" > "$work/helper.out" 2>&1 &
  helper=$!
  exec 9> "$work/input"
  for _ in $(seq 100); do [ -s "$work/helper.out" ] && break; sleep 0.1; done
}
needed="listen=1 answer=1 send=1 names=1 own=1"
be_helper env
check "outside, a helper" "$needed stranger=1 other=1 tcp=1 files=3 write=1 run=1 fork=1 signal=1 variables=1 settings=1 services=6" "$(cat "$work/helper.out")"
exec 9>&-
wait "$helper"
be_helper "$root/tools/sandbox/sandboxed-helper" --udp-port "$helper_port" --
check "inside, a helper" "$needed stranger=0 other=0 tcp=0 files=0 write=0 run=0 fork=0 signal=0 variables=0 settings=0 services=0" "$(cat "$work/helper.out")"
answers=$(udp --udp-port "$helper_port" -- --udp "$helper_port")
check "a game gets answers from the helper" "answer=1" "${answers%% *}"
exec 9>&-
status=0
wait "$helper" || status=$?
check "the helper ends when its input closes" 0 "$status"
ln -s "$work/helper/probe" "$work/helper/link"
for wrong in "$work/helper/link is a link, not a program" "$work/helper/list isn't a program"; do
  check "refused: ${wrong#"$work/helper/"}" "$wrong. Nothing was started." "$("$root/tools/sandbox/sandboxed-helper" --udp-port "$port" -- "${wrong%% is*}" 2>&1 || true)"
done

# The names under which a prefix's programs find its server, and through it the
# memory that they share. One other prefix's server runs, and another one doesn't.
own=$(printf '%x-%x' $(stat -f '%d %i' "$work/run/prefix"))
for name in "/tmp/.wine-$(id -u)/server-%s" "wine-%s-msync"; do
  other=$(printf "$name" "0-$$") absent=$(printf "$name" "1-$$")
  "$work/engine/bin/wine" --offer "$other" > "$work/offered" &
  running+=($!)
  for _ in $(seq 50); do [ -s "$work/offered" ] && break; sleep 0.1; done
  check "outside, $(printf "$name" PREFIX)" "found=1 offered=1 own=1" "$("$work/engine/bin/wine" --services "$(printf "$name" "$own")" "$other" "$absent")"
  check "inside, $(printf "$name" PREFIX)" "found=0 offered=0 own=1" \
    "$(sandbox --engine "$work/engine" --run-dir "$work/run" -- --services "$(printf "$name" "$own")" "$other" "$absent" 2>&1)"
  rm "$work/offered"
done

# Links that an earlier program could have left behind.
echo untouched > "$work/victim"
ln -sf "$work/victim" "$work/run/sandbox.sb"
sandbox --engine "$work/engine" --run-dir "$work/run" -- "${args[@]}" > /dev/null 2>&1 || true
check "a planted link isn't written through" "untouched" "$(cat "$work/victim")"
mkdir -p "$work/linked" "$work/elsewhere"
ln -s "$work/elsewhere" "$work/linked/prefix"
status=0
sandbox --engine "$work/engine" --run-dir "$work/linked" -- "${args[@]}" > "$work/linked.out" 2>&1 || status=$?
check "a link instead of the prefix is refused" "1 $work/linked/prefix is a link, not a folder. Nothing was started." "$status $(cat "$work/linked.out")"

# A program that swaps its run directory for a link would be allowed to write to
# the link's target the next time it's started.
mkdir -p "$work/swapped/prefix"
swapped_server=$servers/server-$(printf '%x-%x' $(stat -f '%d %i' "$work/swapped/prefix"))
for folder in "$swapped_server" "$work/swapped"; do
  check "$(basename "$(dirname "$folder")")/$(basename "$folder") can't be swapped for a link" "swapped=0" \
    "$(sandbox --engine "$work/engine" --run-dir "$work/swapped" -- --swap "$folder" "$work/elsewhere" 2>&1)"
done
ln -s "$work/elsewhere" "$work/run-link"
for given in "$work/run-link" "$work/run-link/"; do
  status=0
  sandbox --engine "$work/engine" --run-dir "$given" -- "${args[@]}" > "$work/linked.out" 2>&1 || status=$?
  check "a link instead of the run directory is refused" "1 $work/run-link is a link, not a folder. Nothing was started." "$status $(cat "$work/linked.out")"
done
check "nothing was written there" "" "$(ls "$work/elsewhere")"

# A folder for games that the program may write to.
folder="$work/disk/My Games" file=$work/private/file
mkdir -p "$folder" "$work/private"
echo secret > "$file"
inside() { sandbox --engine "$work/engine" --run-dir "$work/run" "$@" 2>&1; }
check "outside, through a folder" "hard=1 clone=1 soft=1 moved=1 program=1 own=1" "$("$work/engine/bin/wine" --folder "$folder" "$file")"
echo secret > "$file"
check "inside, through a folder" "hard=0 clone=0 soft=0 moved=0 program=0 own=1" "$(inside --write "$folder" -- --folder "$folder" "$file")"
check "the file outside is unchanged" "secret" "$(cat "$file")"
check "a folder that wasn't named stays closed" "hard=0 clone=0 soft=0 moved=0 program=0 own=0" "$(inside -- --folder "$folder" "$file")"
check "a folder to read stays unchanged" "hard=0 clone=0 soft=0 moved=0 program=0 own=0" "$(inside --read "$folder" -- --folder "$folder" "$file")"
check "a writable folder can't be swapped for a link" "swapped=0" "$(inside --write "$folder" -- --swap "$folder" "$work/private")"
check "it's still a folder" "Directory" "$(stat -f %HT "$folder")"

# The checks for folders go by the path, so another path to the same place has to be useless.
check "another path to a folder doesn't open it" "hard=0 clone=0 soft=0 moved=0 program=0 own=0" \
  "$(inside --write "/System/Volumes/Data$folder" -- --folder "$folder" "$file")"

refused() { # NAME MESSAGE FOLDER...
  local name=$1 message=$2 status=0 arguments=()
  shift 2
  for given in "$@"; do arguments+=(--write "$given"); done
  inside "${arguments[@]}" -- --folder "$folder" "$file" > "$work/refused.out" || status=$?
  check "$name is refused" "1 $message. Nothing was started." "$status $(cat "$work/refused.out")"
}
ln -s "$folder" "$work/disk/link"
mkdir -p "$work/disk/a/b" "$work/engine/lib"
refused "a link to a folder" "$work/disk/link is really $folder" "$work/disk/link"
refused "a folder with the engine in it" "$work can't be a folder to write to, because of $work/engine" "$work"
refused "a folder in the engine" "$work/engine/lib can't be a folder to write to, because of $work/engine" "$work/engine/lib"
refused "the run directory" "$work/run can't be a folder to write to, because of $work/run" "$work/run"
refused "the whole Mac" "/ can't be a folder to write to, because of $work/engine" /
refused "a folder in another one" "$work/disk/a/b can't be a folder to write to, because of $work/disk/a" "$work/disk/a" "$work/disk/a/b"
refused "a folder around another one" "$work/disk/a can't be a folder to write to, because of $work/disk/a/b" "$work/disk/a/b" "$work/disk/a"

[ $fail -eq 0 ] && echo "PASS"
exit $fail
