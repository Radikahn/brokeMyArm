#!/bin/bash
# Makes BrokeMyArm.app. It has no engine inside: the app uses the ones in
# $BMA_CACHE/engines, and installs them with tools/fetch-prebuilt-engine.sh, which
# is in the app.
#
#   app/build.sh [--for-any-mac] [FOLDER]     default: app/build
#
# It's signed with a certificate made on this Mac: see app/sign.sh. With --for-any-mac
# it isn't, for app/publish.sh.
#
# The app also notes which commit it is, when that was made, and where new versions are:
# in the releases on GitHub of the repo that this is a clone of. BMA_SOURCE names another
# repo on GitHub, or a folder made by app/publish.sh, as file:///FOLDER.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
signing=()
if [ "${1:-}" = --for-any-mac ]; then signing=("$1"); shift; fi
out=${1:-$root/app/build}
mkdir -p "$out"
out=$(cd "$out" && pwd)
app="$out/BrokeMyArm.app"

swift build --package-path "$root/app" -c release --product BrokeMyArm >&2
binaries=$(swift build --package-path "$root/app" -c release --show-bin-path)
swift build --package-path "$root/core" -c release --product bma >&2
bma=$(swift build --package-path "$root/core" -c release --show-bin-path)/bma

# Build next to the old app, so that a failure leaves that one alone.
work=$(mktemp -d "$out/.build.XXXXXX")
trap 'rm -rf "$work"' EXIT
new="$work/BrokeMyArm.app"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"
cp "$binaries/BrokeMyArm" "$binaries/bma-log" "$new/Contents/MacOS/"
# The command-line tool, for `bma mcp`. Beside the app's program, so that it finds the
# app's resources as its own.
cp "$bma" "$new/Contents/MacOS/"
cp "$root/app/bundle/Info.plist" "$new/Contents/"
cp "$root/app/bundle/WhatsNew.md" "$root/LICENSE" "$new/Contents/Resources/"
# With changes that aren't committed, it's no commit that an update could compare with.
commit=$(git -C "$root" rev-parse HEAD 2>/dev/null || true)
[ -z "$(git -C "$root" status --porcelain --untracked-files=no 2>/dev/null)" ] || commit="$commit with changes"
plutil -insert BMACommit -string "$commit" "$new/Contents/Info.plist"
# The time of the commit tells which of two versions is newer. It also does for a branch,
# and for a clone without the history, where commits can't be counted.
built=$(TZ=UTC0 git -C "$root" log -1 --date=format-local:%Y%m%d.%H%M%S --format=%cd 2>/dev/null || true)
[ -z "$built" ] || plutil -replace CFBundleVersion -string "$built" "$new/Contents/Info.plist"
remote=$(git -C "$root" config branch.main.remote || git -C "$root" remote | head -1 || true)
source=${BMA_SOURCE:-$(git -C "$root" remote get-url "${remote:-origin}" 2>/dev/null || true)}
case $source in
  file://*) ;;
  *github.com[:/]*/*)
    source=${source#*github.com[:/]} source=${source%/} source=${source%.git}
    source=https://github.com/$source/releases ;;
  *) source='' ;;
esac
plutil -insert BMASource -string "$source" "$new/Contents/Info.plist"
cp "$root"/tools/sandbox/sandboxed-{wine,helper} "$root/tools/fetch-prebuilt-engine.sh" "$root"/app/{sign,signing-identity}.sh "$new/Contents/Resources/"
chmod 755 "$new/Contents/Resources"/{sandboxed-wine,sandboxed-helper,fetch-prebuilt-engine.sh,sign.sh,signing-identity.sh}
for recipe in "$root"/recipes/*/{game,launcher}.json; do
  name=$(basename "$(dirname "$recipe")")
  mkdir -p "$new/Contents/Resources/recipes/$name"
  cp "$recipe" "$new/Contents/Resources/recipes/$name/"
done
swift "$root/app/bundle/draw-icon.swift" "$work/AppIcon.iconset"
iconutil -c icns -o "$new/Contents/Resources/AppIcon.icns" "$work/AppIcon.iconset"
plutil -lint -s "$new/Contents/Info.plist"
"$root/app/sign.sh" ${signing[@]+"${signing[@]}"} "$new"

rm -rf "$app"
mv "$new" "$app"
echo "$app"
