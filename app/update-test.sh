#!/bin/bash
# Installs a real BrokeMyArm.app with app/install.sh and updates it a few times, in scratch
# folders: with its own releases, library, cache and signing key. The app's window opens,
# so take a turn:
#
#   tools/test-turn app/update-test.sh [RELEASES]
#
# It tries the app that `app/publish.sh pack RELEASES` made, in about two minutes, and
# needs no developer tools for that. Without RELEASES it builds what's committed here first,
# which takes minutes. Never touches the installed app or its library.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
mkdir -p "$cache/app"
work=$(cd "$(mktemp -d "$cache/app/update-test.XXXXXX")" && pwd -P)
app=$work/Applications/BrokeMyArm.app
releases=$work/releases
game=''
app_pids() { pgrep -f "^$work/.*/Contents/MacOS/BrokeMyArm" || true; }
cleanup() {
  [ -z "$game" ] || kill "$game" 2>/dev/null || true
  for pid in $(app_pids); do kill "$pid" 2>/dev/null || true; done
  if [ -n "${KEEP:-}" ]; then echo "Kept $work"; else rm -rf "${work:?}"; fi
}
trap cleanup EXIT

if [ -z "${1:-}" ]; then "$root/app/publish.sh" pack "$work/packed" > "$work/log" 2>&1 || { tail -20 "$work/log"; exit 1; }; fi
packed=${1:-$work/packed}/latest/download
export BMA_CACHE="$work/cache" BMA_BOTTLES="$work/bottles" BMA_SIGNING="$work/signing" BMA_APP="$app"
unset BMA_SOURCE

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
quoted() { # Shows what a command says, and keeps it for `says`.
  local status=0
  "$@" > "$work/said" 2>&1 < /dev/null || status=$?
  tr '\r' '\n' < "$work/said" | sed 's/^/  | /'
  return "$status"
}
update() { quoted "$app/Contents/MacOS/bma" update "${@:---yes}"; } # As an assistant or a terminal does.
fails() { if "$@"; then return 1; fi; }
# As in the instructions, where the script comes through a pipe.
run_installer() { bash < <(cat "$releases/latest/download/install.sh"); }
install() { quoted run_installer; }

# Publishes the app that this tries, as another version.
count=0
release() { # version, what's new, then a command that changes the app
  local number=$1 news=$2 new=$work/new/BrokeMyArm.app
  shift 2
  count=$((count + 1))
  rm -rf "$work/new"
  ditto -x -k "$packed/BrokeMyArm.zip" "$work/new"
  plutil -replace CFBundleShortVersionString -string "$number" "$new/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "20990101.$((100000 + count))" "$new/Contents/Info.plist"
  plutil -replace BMACommit -string "$(printf %040x "$count")" "$new/Contents/Info.plist"
  plutil -replace BMASource -string "file://$releases" "$new/Contents/Info.plist"
  perl -0pi -e 's/\n## /\n## '"$number"'\n\n- '"$news"'\n\n## /' "$new/Contents/Resources/WhatsNew.md"
  "$@"
  "$new/Contents/Resources/sign.sh" --for-any-mac "$new"
  "$root/app/publish.sh" pack "$releases" "$new" > /dev/null
}

# A bottle, and a pretend game in it: a process that holds the lock of its Wine server.
bottle=$BMA_BOTTLES/6F0E6E0C-6C55-4C0B-9E44-0B1D3C1B7A01
mkdir -p "$bottle/data/prefix"
chmod 700 "$BMA_BOTTLES" "$bottle"
echo '{"version": 1, "name": "Pretend Game"}' > "$bottle/bottle.json"
library=$(find "$BMA_BOTTLES" -type f -name bottle.json -exec shasum {} +)
start_game() {
  # shellcheck disable=SC2016
  perl -MFcntl=:DEFAULT,:flock,:seek -e '
    my ($device, $file) = stat $ARGV[0];
    my $folder = sprintf "/tmp/.wine-%d", $<;
    mkdir $folder, 0700;
    $folder .= sprintf "/server-%x-%x", $device, $file;
    mkdir $folder, 0700;
    open my $lock, ">", "$folder/lock" or die $!;
    my $range = pack "q q i s s", 0, 1, 0, F_WRLCK, SEEK_SET;
    fcntl $lock, F_SETLK, $range or die $!;
    $| = 1; print "locked\n"; sleep 600' "$bottle/data/prefix" > "$work/game" &
  game=$!
  for _ in $(seq 50); do [ -s "$work/game" ] && break; sleep 0.1; done
}

echo "== A Mac without BrokeMyArm"
release 8.0 "Games can walk."
mv "$releases/latest/download/BrokeMyArm.zip" "$work/whole.zip"
head -c 1000000 "$work/whole.zip" > "$releases/latest/download/BrokeMyArm.zip"
check "half a download is refused" fails install
check "it says why" says "isn't what it should be"
check "nothing was installed" test ! -e "$app"
mv "$work/whole.zip" "$releases/latest/download/BrokeMyArm.zip"
check "installs" install
check "is there" is_version 8.0
check "nothing is beside it" is_alone
check "a second time it changes nothing" fails install
check "it says what to do" says "choose Check for Updates"
requirement=$(codesign -d -r- "$app" 2>/dev/null | sed -n 's/^designated => //p')
check "it's signed with this Mac's certificate" test "${requirement/certificate/}" != "$requirement"
check "nothing is new" update --check
check "it says so" says "BrokeMyArm 8.0 is up to date."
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
check "the one before is kept" test -d "$BMA_CACHE/update/previous/BrokeMyArm 8.0"
check "macOS takes it for the same app" codesign --verify -R="$requirement" "$app"
check "the library is as before" unchanged

echo "== And on to a third, while a game runs"
release 8.2 "Games can swim."
start_game
before=$(app_pids)
check "waits" fails update --yes
check "says why" says "Pretend Game"
check "nothing changed" is_version 8.1
check "the app stayed open" test "$(app_pids)" = "$before"
kill "$game"; wait "$game" 2>/dev/null || true; game=''
check "installs afterwards" update --yes
check "is there" is_version 8.2
check "it runs once" runs_once

echo "== Half a download"
before=$(app_pids)
release 8.3 "Games can sing."
head -c 1000000 "$packed/BrokeMyArm.zip" > "$releases/latest/download/BrokeMyArm.zip"
check "fails" fails update --yes
check "says why" says "isn't what it should be"
check "the old one stays" is_version 8.2
check "and stays open" test "$(app_pids)" = "$before"

echo "== A version that doesn't start"
breaks() { printf '#!/bin/sh\nexit 1\n' > "$work/new/BrokeMyArm.app/Contents/MacOS/BrokeMyArm"; }
release 8.4 "Games can dance." breaks
check "fails" fails update --yes
check "says so" says "BrokeMyArm 8.4 didn't start"
check "the old one is back" is_version 8.2
sleep 5
check "it runs once" runs_once
check "nothing is left beside it" is_alone
check "its signature is fine" codesign --verify --strict "$app"
check "the library is as before" unchanged

echo "== With the signing key lost"
release 8.5 "Games can read."
rm -rf "${BMA_SIGNING:?}"
check "installs" update --yes
check "says that macOS asks once more" says "asks for permissions once more"
check "is there" is_version 8.5

echo "== Without internet"
cp -R "$app" "$work/Offline.app"
plutil -replace BMASource -string https://github.com/example/example/releases "$work/Offline.app/Contents/Info.plist"
offline() { BMA_APP=$work/Offline.app BMA_CACHE=$work/other sandbox-exec -p '(version 1) (allow default) (deny network*)' "$app/Contents/MacOS/bma" update --yes; }
check "fails" fails quoted offline
check "says why" says "Check the internet connection"
exit "$fail"
