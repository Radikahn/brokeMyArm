#!/bin/bash
# Assembles a ready-made engine (Wine plus DXMT) from pinned upstream builds, so
# games can be tested before our own source build exists. Also unpacks the
# compiler used for the Windows test programs. Prints the engine directory.
#
#   tools/fetch-prebuilt-engine.sh
#
# Everything goes in $BMA_CACHE (default: ~/Library/Caches/brokemyarm).
set -euo pipefail

cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
engine=$cache/engines/prebuilt-wine-11.23-dxmt-0.81
mkdir -p "$cache/downloads" "$cache/engines" "$cache/toolchains"
work=$(mktemp -d "$cache/unpack.XXXXXX")
trap 'rm -rf "$work"' EXIT

fetch() { # url sha256
  local file=$cache/downloads/${1##*/}
  if [ ! -f "$file" ]; then
    echo "downloading ${1##*/}" >&2
    curl -fsSL -o "$file.part" "$1"
    mv "$file.part" "$file"
  fi
  if [ "$(shasum -a 256 "$file" | cut -d' ' -f1)" != "$2" ]; then
    echo "checksum mismatch: $file" >&2
    exit 1
  fi
  echo "$file"
}

wine=$(fetch https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.23/wine-devel-11.23-macos-x64.tar.xz \
  65b8b5c9a3efce2c9048e3f1210d2e16800266fd641b4ed608a74332fad23a40)
dxmt=$(fetch https://github.com/3Shain/dxmt/releases/download/v0.81/dxmt-v0.81.tar.gz \
  476e59eccd974c3dc74510ea8a9d8d923684414ff1a67c3c76d919cc05eccbe3)
mingw=$(fetch https://github.com/mstorsjo/llvm-mingw/releases/download/20261215/llvm-mingw-20261215-ucrt-macos-universal.tar.xz \
  b4351e7d29b9b0a706802a29e9006b0c617e06608d8d781d521d463c783bf46c)

if [ ! -d "$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal" ]; then
  mkdir "$work/mingw"
  tar xf "$mingw" -C "$work/mingw"
  mv "$work"/mingw/* "$cache/toolchains/"
fi

if [ ! -d "$engine" ]; then
  mkdir "$work/wine" "$work/dxmt"
  tar xf "$wine" -C "$work/wine"
  tar xf "$dxmt" -C "$work/dxmt"
  built="$work/wine/Wine Devel.app/Contents/Resources/wine"
  for arch in i386-windows x86_64-windows x86_64-unix; do
    cp "$work"/dxmt/v0.81/$arch/* "$built/lib/wine/$arch/"
  done
  mv "$built" "$engine"
fi
echo "$engine"
