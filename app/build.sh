#!/bin/bash
# Makes BrokeMyArm.app. It has no engine inside: the app uses the ones in
# $BMA_CACHE/engines (see tools/fetch-prebuilt-engine.sh).
#
#   app/build.sh [FOLDER]     default: app/build
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-$root/app/build}
mkdir -p "$out"
out=$(cd "$out" && pwd)
app="$out/BrokeMyArm.app"

swift build --package-path "$root/app" -c release --product BrokeMyArm >&2
binaries=$(swift build --package-path "$root/app" -c release --show-bin-path)

# Build next to the old app, so that a failure leaves that one alone.
work=$(mktemp -d "$out/.build.XXXXXX")
trap 'rm -rf "$work"' EXIT
new="$work/BrokeMyArm.app"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"
cp "$binaries/BrokeMyArm" "$new/Contents/MacOS/"
cp "$root/app/bundle/Info.plist" "$new/Contents/"
cp "$root/tools/sandbox/sandboxed-wine" "$new/Contents/Resources/"
chmod 755 "$new/Contents/Resources/sandboxed-wine"
for recipe in "$root"/recipes/*/game.json; do
  name=$(basename "$(dirname "$recipe")")
  mkdir -p "$new/Contents/Resources/recipes/$name"
  cp "$recipe" "$new/Contents/Resources/recipes/$name/"
done
swift "$root/app/bundle/draw-icon.swift" "$work/AppIcon.iconset"
iconutil -c icns -o "$new/Contents/Resources/AppIcon.icns" "$work/AppIcon.iconset"
plutil -lint -s "$new/Contents/Info.plist"
# Signed for this Mac only, without a developer account.
codesign --force --sign - "$new"
codesign --verify --strict "$new"

rm -rf "$app"
mv "$new" "$app"
echo "$app"
