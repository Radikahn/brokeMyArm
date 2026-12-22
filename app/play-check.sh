#!/bin/bash
# Adds a game to a scratch library and plays it through the app's own code, then
# checks that it survives the end of the app and can be stopped by the next one.
# The game's window opens, without sound, so take a turn:
#
#   tools/test-turn app/play-check.sh GAME_FOLDER [SECONDS [ENGINE [NEW_ENGINE]]]
#
# With a new engine, it also changes to that one and plays again.
set -euo pipefail
[ $# -ge 1 ] || { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
root=$(cd "$(dirname "$0")/.." && pwd)
game=$(cd "$1" && pwd)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}

app=$("$root/app/build.sh" 2>/dev/null)
swift build --package-path "$root/app" -c release --product play-check >&2
mkdir -p "$cache/app"
work=$(mktemp -d "$cache/app/play-check.XXXXXX")
export BMA_BOTTLES=$work/bottles
cleanup() {
  # Nothing is left after a pass. After a failure the game may still run.
  for bottle in "$work"/bottles/*/ "$work"/bottles/.[!.]*/; do
    prefix=${bottle}data/prefix
    [ -d "$prefix" ] || continue
    for server in "$cache"/engines/*/bin/wineserver; do WINEPREFIX=$prefix perl -e 'alarm shift; exec @ARGV' 10 "$server" -k 2>/dev/null || true; done
    WINEPREFIX=$prefix perl -e 'alarm shift; exec @ARGV' 10 "$server" -w 2>/dev/null || true
  done
  rm -rf "$work"
}
trap cleanup EXIT

# The app itself, with other hands on it.
cp -R "$app" "$work/Check.app"
cp "$(swift build --package-path "$root/app" -c release --show-bin-path)/play-check" "$work/Check.app/Contents/MacOS/BrokeMyArm"
codesign --force --sign - "$work/Check.app" 2>/dev/null
"$work/Check.app/Contents/MacOS/BrokeMyArm" start "$game" "${2:-20}" ${3:+"$3"}
"$work/Check.app/Contents/MacOS/BrokeMyArm" finish ${4:+"$4"}
