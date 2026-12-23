#!/bin/bash
# Measures everything for docs/performance.md, one thing after the other, with nobody
# watching. Takes about two hours on a quiet Mac.
#
#   tests/speed/survey.sh ENGINE_DIR [OTHER_ENGINE_DIR...]
#
# Each step leaves a file in $BMA_CACHE/speed-results/survey-ENGINE. If the Mac doesn't
# get quiet, it exits with 75. Start it again then: steps that are done are skipped.
# At the end, summary.txt there has all tables. BMA_SURVEY_ARGS is added to each run of
# tools/speed-test, for example "--busy --runs 1" to try this out, in survey-ENGINE-try.
set -uo pipefail
[ $# -ge 1 ] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
cd "$(dirname "$0")/../.." || exit
engine=$(cd "$1" && pwd -P) || exit
shift
others=()
for other in "$@"; do others+=("$(cd "$other" && pwd -P)") || exit; done
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
out=$cache/speed-results/survey-$(basename "$engine")
read -r -a more <<< "${BMA_SURVEY_ARGS:-}"
[[ " ${more[*]-} " != *" --busy "* ]] || out+=-try  # so that the real one doesn't skip these steps
mkdir -p "$out"
failed=0

step() { # NAME COMMAND...
  local name=$1 status=0
  shift
  [ ! -s "$out/$name.txt" ] || return 0
  echo "$(date +%H:%M) $name" >&2
  "$@" > "$out/$name.part" 2>> "$out/log.txt" || status=$?
  if [ "$status" -eq 75 ]; then echo "The Mac isn't quiet. Start this again later." >&2; exit 75; fi
  # Such as a side whose runs all lost the keyboard: measure it again next time.
  if [ "$status" -eq 0 ] && grep -q '^No run worked' "$out/$name.part"; then
    cat "$out/$name.part" >> "$out/log.txt"
    status=1
  fi
  if [ "$status" -ne 0 ]; then echo "  failed with status $status, see $out/log.txt" >&2; failed=1; return 0; fi
  mv "$out/$name.part" "$out/$name.txt"
}
speed() { local scene=$1; shift; step "$name" tools/speed-test run "$scene" --engine "$engine" "$@" --label "survey-$name" ${more[@]+"${more[@]}"}; }

for scene in calls sync jobs x87 draw shaders burst start; do
  for bits in 32 64; do name=$scene-$bits; speed "$scene-$bits"; done
done
name=game-title;       speed mw-title
name=game-1080-or-720; speed mw-circles --set size=1280x720
name=game-drive;       speed mw-drive
name=game-first-time;  speed mw-drive --cold
for other in ${others[@]+"${others[@]}"}; do name=game-with-$(basename "$other"); speed mw-circles --engine "$other"; done
# What Metal's overlay costs, which counts the frames in the game. This program times itself.
name=overlay;          speed draw-64 --set MTL_HUD_ENABLED=1 --set MTL_HUD_LOG_ENABLED=1 --set MTL_HUD_OPACITY=0

# A new bottle, three times, in a library of its own. Opens no window.
new_bottle() {
  local library bma=core/.build/release/bma
  library=$(mktemp -d "$cache/survey.XXXXXX") || return
  for i in 1 2 3; do
    BMA_BOTTLES=$library perl -MTime::HiRes=time -e 'my $t = time; system(@ARGV) == 0 or exit 1; printf "%.1f s\n", time - $t' \
      "$bma" bottle create "Survey $i" --engine "$(basename "$engine")" 2>> "$out/log.txt" | tail -1 || { rm -rf "$library"; return 1; }
  done
  rm -rf "$library"
}
nice -n 10 swift build --package-path core -c release --product bma >> "$out/log.txt" 2>&1
export -f new_bottle
export cache engine out
quietly() { if [[ " ${more[*]-} " = *" --busy "* ]]; then tools/test-turn "$@"; else tools/test-turn --speed "$@"; fi; }
step new-bottle quietly bash -c new_bottle

for file in "$out"/*.txt; do
  case $(basename "$file") in summary.txt|log.txt) continue ;; esac
  printf '\n== %s\n' "$(basename "$file" .txt)"
  cat "$file"
done > "$out/summary.txt"
echo "$out/summary.txt"
exit "$failed"
