#!/bin/bash
# Makes BrokeMyArm.app. It has no engine inside: the app uses the ones in
# $BMA_CACHE/engines, and installs them with tools/fetch-prebuilt-engine.sh, which
# is in the app.
#
#   app/build.sh [FOLDER]     default: app/build
#
# It's signed with a certificate made on this Mac: see app/signing-identity.sh. The app
# also notes which commit it is and where the repo is, so that it can update itself.
# BMA_SOURCE says where to look for updates instead.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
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
remote=$(git -C "$root" config branch.main.remote || git -C "$root" remote | head -1 || true)
source=${BMA_SOURCE:-$(git -C "$root" remote get-url "${remote:-origin}" 2>/dev/null || true)}
plutil -insert BMACommit -string "$commit" "$new/Contents/Info.plist"
plutil -insert BMASource -string "$source" "$new/Contents/Info.plist"
cp "$root"/tools/sandbox/sandboxed-{wine,helper} "$root/tools/fetch-prebuilt-engine.sh" "$new/Contents/Resources/"
chmod 755 "$new/Contents/Resources"/{sandboxed-wine,sandboxed-helper,fetch-prebuilt-engine.sh}
for recipe in "$root"/recipes/*/{game,launcher}.json; do
  name=$(basename "$(dirname "$recipe")")
  mkdir -p "$new/Contents/Resources/recipes/$name"
  cp "$recipe" "$new/Contents/Resources/recipes/$name/"
done
swift "$root/app/bundle/draw-icon.swift" "$work/AppIcon.iconset"
iconutil -c icns -o "$new/Contents/Resources/AppIcon.icns" "$work/AppIcon.iconset"
plutil -lint -s "$new/Contents/Info.plist"
# Signed for this Mac only, without a developer account.
identity=$("$root/app/signing-identity.sh")
sign() { codesign --force --keychain "${identity#*$'\t'}" --sign "${identity%%$'\t'*}" "$@" 2>&1 | { grep -v 'replacing existing signature' >&2 || true; }; }
sign --identifier org.brokemyarm.bma "$new/Contents/MacOS/bma"
sign --identifier org.brokemyarm.bma-log "$new/Contents/MacOS/bma-log"
sign "$new"
codesign --verify --strict "$new"

rm -rf "$app"
mv "$new" "$app"
echo "$app"
