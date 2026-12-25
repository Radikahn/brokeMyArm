#!/bin/bash
# Updates a real BrokeMyArm.app a few times, in scratch folders: with its own repo,
# library, cache and signing key. The app's window opens, so take a turn:
#
#   tools/test-turn app/update-test.sh
#
# Takes about five minutes, most of it for building. Compiles what's committed here. Never
# touches the installed app, its library or another checkout.
set -euo pipefail
# So that a mistake in here can't use up all the processes that this Mac allows.
ulimit -u $(($(ps -ax | wc -l) + 700))
root=$(cd "$(dirname "$0")/.." && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
mkdir -p "$cache/app"
work=$(cd "$(mktemp -d "$cache/app/update-test.XXXXXX")" && pwd -P)
app=$work/Applications/BrokeMyArm.app
export BMA_CACHE="$work/cache" BMA_BOTTLES="$work/bottles" BMA_SIGNING="$work/signing" BMA_APP="$app"
game=''
app_pids() { pgrep -f "^$work/.*/Contents/MacOS/BrokeMyArm" || true; }
cleanup() {
  [ -z "$game" ] || kill "$game" 2>/dev/null || true
  for pid in $(app_pids); do kill "$pid" 2>/dev/null || true; done
  if [ -n "${KEEP:-}" ]; then echo "Kept $work"; else rm -rf "${work:?}"; fi
}
trap cleanup EXIT

fail=0
check() { # name, then a command
  local name=$1; shift
  if "$@"; then echo "PASS: $name"; else echo "FAIL: $name"; fail=1; fi
}
version() { plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"; }
is_version() { [ "$(version)" = "$1" ]; }
says() { grep -qF -- "$1" "$work/said"; }
runs_once() { [ "$(app_pids | wc -l | tr -d ' ')" = 1 ]; }
is_alone() { [ "$(ls -A "$work/Applications")" = BrokeMyArm.app ]; }
unchanged() { [ "$(find "$BMA_BOTTLES" -type f -name bottle.json -exec shasum {} +)" = "$library" ]; }
update() { # Runs the installed bma, as an assistant or a terminal does.
  local status=0
  "$app/Contents/MacOS/bma" update "${@:---yes}" > "$work/said" 2>&1 || status=$?
  sed 's/^/  | /' "$work/said"
  return "$status"
}
fails() { if update "$@"; then return 1; fi; }

# A repo with one commit, which is what's committed here.
repo=$work/repo
git init -q -b main "$repo"
git -C "$root" archive HEAD app core recipes tools .gitignore LICENSE | tar -x -C "$repo"
commit() { git -C "$repo" add -A; git -C "$repo" -c core.hooksPath=/dev/null -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false commit -qm "$1"; }
commit First
release() { # version, what's new
  plutil -replace CFBundleShortVersionString -string "$1" "$repo/app/bundle/Info.plist"
  perl -0pi -e 's/\n## /\n## '"$1"'\n\n- '"$2"'\n\n## /' "$repo/app/bundle/WhatsNew.md"
  commit "$1"
}

# A bottle, and a pretend game in it: a process that holds the lock of its Wine server.
bottle=$BMA_BOTTLES/6F0E6E0C-6C55-4C0B-9E44-0B1D3C1B7A01
mkdir -p "$bottle/data/prefix"
chmod 700 "$BMA_BOTTLES" "$bottle"
echo '{"version": 1, "name": "Pretend Game"}' > "$bottle/bottle.json"
library=$(find "$BMA_BOTTLES" -type f -name bottle.json -exec shasum {} +)
start_game() {
  python3 -I -c '
import fcntl, os, sys, time
info = os.stat(sys.argv[1])
folder = "/tmp/.wine-%d/server-%x-%x" % (os.getuid(), info.st_dev, info.st_ino)
os.makedirs(folder, 0o700, exist_ok=True)
file = open(folder + "/lock", "w")
fcntl.lockf(file, fcntl.LOCK_EX, 1)
print("locked", flush=True)
time.sleep(600)' "$bottle/data/prefix" > "$work/game" &
  game=$!
  for _ in $(seq 50); do [ -s "$work/game" ] && break; sleep 0.1; done
}

echo "== The first version, installed by hand"
first=$(plutil -extract CFBundleShortVersionString raw "$repo/app/bundle/Info.plist")
BMA_SOURCE="file://$repo" "$repo/app/build.sh" "$work/Applications" > "$work/build.log" 2>&1 || { tail -20 "$work/build.log"; exit 1; }
requirement=$(codesign -d -r- "$app" 2>/dev/null | sed -n 's/^designated => //p')
check "nothing is new" update --check
check "it says so" says "BrokeMyArm $first is up to date."
env_arguments=()
for name in BMA_CACHE BMA_BOTTLES BMA_SIGNING BMA_APP; do env_arguments+=(--env "$name=${!name}"); done
# With a game that is about to be added, so that a sheet is open. A sheet keeps an app
# from quitting, and the update has to get past that.
mkdir -p "$work/Some Game"
printf 'MZ' > "$work/Some Game/Game.exe"
open -n -g "${env_arguments[@]}" -a "$app" "$work/Some Game"
sleep 3
check "it runs" runs_once
before=$(app_pids)

echo "== To the next version"
release 8.1 "Games can fly."
check "installs" update --yes
check "says what it brings" says "  - Games can fly."
check "is there" is_version 8.1
check "the app quit and opened again" test "$(app_pids)" != "$before"
check "it runs once" runs_once
check "nothing is left beside it" is_alone
check "the one before is kept" test -d "$BMA_CACHE/update/previous/BrokeMyArm $first"
check "macOS takes it for the same app" codesign --verify -R="$requirement" "$app"
check "the library is as before" unchanged

echo "== And on to a third, while a game runs"
release 8.2 "Games can swim."
start_game
before=$(app_pids)
check "waits" fails --yes
check "says why" says "Pretend Game"
check "nothing changed" is_version 8.1
check "the app stayed open" test "$(app_pids)" = "$before"
kill "$game"; wait "$game" 2>/dev/null || true; game=''
check "installs afterwards" update --yes
check "is there" is_version 8.2
check "it runs once" runs_once

echo "== Source that doesn't build"
before=$(app_pids)
echo 'let broken: Int = "text"' >> "$repo/core/Sources/BrokeMyArmCore/Help.swift"
release 8.3 "Games can sing."
check "fails" fails --yes
check "says why" says "mistake in it"
check "the old one stays" is_version 8.2
check "and stays open" test "$(app_pids)" = "$before"

echo "== A version that doesn't start"
git -C "$repo" show HEAD~1:core/Sources/BrokeMyArmCore/Help.swift > "$repo/core/Sources/BrokeMyArmCore/Help.swift"
perl -pi -e 's/^        AppVersion.note\(\)$/        exit(1)/' "$repo/app/Sources/BrokeMyArm/App.swift"
release 8.4 "Games can dance."
check "fails" fails --yes
check "says so" says "BrokeMyArm 8.4 didn't start"
check "the old one is back" is_version 8.2
sleep 5
check "it runs once" runs_once
check "nothing is left beside it" is_alone
check "its signature is fine" codesign --verify --strict "$app"
check "the library is as before" unchanged

echo "== With the signing key lost"
git -C "$repo" show HEAD~1:app/Sources/BrokeMyArm/App.swift > "$repo/app/Sources/BrokeMyArm/App.swift"
release 8.5 "Games can read."
rm -rf "${BMA_SIGNING:?}"
check "installs" update --yes
check "says that macOS asks once more" says "asks for permissions once more"
check "is there" is_version 8.5

echo "== Without internet"
cp -R "$app" "$work/Offline.app"
plutil -replace BMASource -string https://github.com/example/example.git "$work/Offline.app/Contents/Info.plist"
BMA_APP=$work/Offline.app BMA_CACHE=$work/other sandbox-exec -p '(version 1) (allow default) (deny network*)' "$app/Contents/MacOS/bma" update --yes > "$work/said" 2>&1 && status=0 || status=$?
sed 's/^/  | /' "$work/said"
check "fails" test "$status" != 0
check "says why" says "Check the internet connection"
exit "$fail"
