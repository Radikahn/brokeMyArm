#!/bin/bash
# Tests tools/test-turn. Uses a copy that has a lock of its own and takes a pretend game
# for the owner's, so it's never in the way of a real turn. Needs no engine and opens no
# window. Takes a few seconds.
set -uo pipefail
cd "$(dirname "$0")/.." || exit
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'pkill -9 -f "$work"; rm -rf "$work"' EXIT
failed=0

expect() { # WHAT COMMAND...
  if "${@:2}"; then echo "PASS $1"; else echo "FAIL $1"; failed=1; fi
}

mkdir "$work/tools" "$work/lane"
cp tools/quiet-mac "$work/tools"
turn=$work/tools/test-turn
sed -e "s|^turn=.*|turn=$work/turn|" -e 's/NFS(11|13)/PRETEND(11|13)/' -e 's/sleep 5$/sleep 0.1/' tools/test-turn > "$turn"
chmod +x "$turn"
for changed in "turn=$work/turn" "PRETEND(11|13)" "sleep 0.1"; do
  grep -qF "$changed" "$turn" || { echo "FAIL the copy doesn't have \"$changed\": tools/test-turn has changed"; exit 1; }
done

status() { "$turn" --status; }
says() { [ "$(status)" = "$1" ] || { echo "     --status says: $(status)"; false; }; }
is_taken_by() { [[ $(status) == "taken by lane, since "*": $1"* ]] || { echo "     --status says: $(status)"; false; }; }
exits_with() { local wanted=$1 got=0; shift; "$@" || got=$?; [ "$got" -eq "$wanted" ]; }
soon() { for _ in {1..50}; do "$@" && return; sleep 0.1; done; false; }
# The number of the game, which looks like one that runs in Wine.
play() { bash -c "exec -a 'C:\\Games\\Pretend\\PRETEND13.exe' sleep 60" & game=$!; disown; sleep 0.2; }
in_lane() { (cd "$work/lane" && exec "$turn" "$@") 2>> "$work/said" & disown; sleep 0.3; }

expect "nobody has the turn" says free
expect "the command's exit code is passed on" exits_with 7 "$turn" bash -c 'exit 7'
expect "an unknown option is refused" exits_with 64 "$turn" --nothing 2> /dev/null

in_lane bash -c $'sleep 1\ntouch "$0"' "$work/first"
expect "a turn that somebody has" is_taken_by "bash -c sleep 1 touch"
in_lane bash -c '[ -e "$0" ] && touch "$1"' "$work/first" "$work/second"
expect "the next one waits" grep -q "waiting for lane, since" "$work/said"
expect "and comes after it" soon [ -e "$work/second" ]
expect "the turn is free again" soon says free

play
expect "the owner plays" says "the owner is playing"
in_lane touch "$work/third"
expect "a turn waits for that" [ ! -e "$work/third" ]
expect "and doesn't hide that the owner plays" says "the owner is playing"
kill "$game"
expect "it comes when the owner has finished" soon [ -e "$work/third" ]
expect "the turn is free again after that" soon says free

in_lane bash -c "exec -a 'C:\\Games\\Pretend\\PRETEND13.exe' sleep 1"
expect "a game that a test started isn't the owner's" is_taken_by "bash -c exec"
expect "nothing is left" soon [ ! -e "$work/turn.holder" ]
exit "$failed"
