#!/bin/bash
# Makes BrokeMyArm.app. It has no engine inside: the app uses the ones in
# $BMA_CACHE/engines, and installs them with tools/fetch-prebuilt-engine.sh, which
# is in the app.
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
cp "$root/tools/sandbox/sandboxed-wine" "$root/tools/fetch-prebuilt-engine.sh" "$new/Contents/Resources/"
chmod 755 "$new/Contents/Resources"/{sandboxed-wine,fetch-prebuilt-engine.sh}
for recipe in "$root"/recipes/*/{game,launcher}.json; do
  name=$(basename "$(dirname "$recipe")")
  mkdir -p "$new/Contents/Resources/recipes/$name"
  cp "$recipe" "$new/Contents/Resources/recipes/$name/"
done
swift "$root/app/bundle/draw-icon.swift" "$work/AppIcon.iconset"
iconutil -c icns -o "$new/Contents/Resources/AppIcon.icns" "$work/AppIcon.iconset"
plutil -lint -s "$new/Contents/Info.plist"
# Signed for this Mac only, without a developer account.
codesign --force --sign - --identifier org.brokemyarm.bma "$new/Contents/MacOS/bma"
codesign --force --sign - "$new/Contents/MacOS/bma-log"
codesign --force --sign - "$new"
codesign --verify --strict "$new"

rm -rf "$app"
mv "$new" "$app"
echo "$app"
