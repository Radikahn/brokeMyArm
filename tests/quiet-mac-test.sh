#!/bin/bash
# Tests how tools/quiet-mac pauses our builds during a speed test, with builds that
# only count. Also pauses the real ones on this Mac, for about 20 seconds. Needs no
# engine, opens no window.
set -uo pipefail
cd "$(dirname "$0")/.." || exit
work=$(cd "$(mktemp -d)" && pwd -P)
mkdir "$work/cache" "$work/elsewhere"
export BMA_CACHE=$work/cache  # so that builds in there are ours
failed=0
builds=()
trap 'kill -CONT "${builds[@]}"; kill -9 "${builds[@]}"; pkill -9 -f "$work"; rm -rf "$work"' EXIT 2>/dev/null

expect() { # WHAT COMMAND...
  if "${@:2}"; then echo "PASS $1"; else echo "FAIL $1"; failed=1; fi
}

# Starts a build that has two jobs, each of which counts in a file.
start() { # FOLDER NAME
  mkdir -p "$1/$2"
  printf 'all: one two\none two:\n\t@while :; do echo $@ >> %s/$@; sleep 0.05; done\n' "$1/$2" > "$1/$2/Makefile"
  (cd "$1/$2" && exec make -j2) > /dev/null 2>&1 &
  builds+=($!)
  disown
  sleep 0.5
}
count() { cat "$1/one" "$1/two" | wc -l; }
runs() { local before; before=$(count "$1"); sleep 0.6; [ "$(count "$1")" -gt $((before + 4)) ]; }
paused() { local before; before=$(count "$1"); sleep 0.6; [ "$(count "$1")" -eq "$before" ]; }

ours=$work/cache/ours
other=$work/elsewhere/other
start "$work/cache" ours
start "$work/elsewhere" other
expect "a build counts" runs "$ours"

start "$work/cache" stopped
kill -STOP "${builds[2]}"
sleep 100 & test=$!
disown
guard=$(tools/quiet-mac pause $test)
expect "our build pauses" paused "$ours"
expect "somebody else's build goes on" runs "$other"
start "$work/cache" late
sleep 1.5
expect "a build that starts during the test pauses" paused "$work/cache/late"
kill $test; sleep 0.5
expect "our build goes on after the test" runs "$ours"
expect "so does the late one" runs "$work/cache/late"
expect "a build that somebody had stopped stays that way" \
  [ "$(ps -o stat= -p "${builds[2]}" | cut -c1)" = T ]
expect "the guard is gone" [ -z "$(ps -o pid= -p "$guard")" ]

sleep 100 & test=$!
disown
tools/quiet-mac pause $test > /dev/null
expect "our build pauses again" paused "$ours"
kill -9 $test; sleep 0.5
expect "our build goes on after the test was killed" runs "$ours"

sleep 100 & test=$!
disown
guard=$(tools/quiet-mac pause $test)
kill "$guard"; sleep 0.5
expect "our build goes on when the turn is given back" runs "$ours"

guard=$(tools/quiet-mac pause $test)
kill -9 "$guard" $test; sleep 0.5
expect "with the guard killed too, our build is still paused" paused "$ours"
tools/test-turn --status > /dev/null
expect "the next use of test-turn makes it go on" runs "$ours"

tools/quiet-mac pause 99999999 > /dev/null 2>&1
expect "a test that's already gone pauses nothing" runs "$ours"
exit "$failed"
