#!/bin/bash
# Assembles a ready-made engine (Wine plus DXMT) from pinned upstream builds, so
# games can be tested before our own source build exists. Also unpacks the
# compiler used for the Windows test programs. Prints the engine directory.
#
#   tools/fetch-prebuilt-engine.sh [wine-11.23|wine-8.16-3shain]
#
# wine-11.23        The default. Gcenx's build of upstream Wine. DXMT can only
#                   render off screen with it: creating a window's swap chain
#                   fails, because winemac.so doesn't export what DXMT needs.
# wine-8.16-3shain  The Wine that DXMT's own CI uses, by DXMT's author. DXMT
#                   can draw in windows. It is much older, and `wine --version`
#                   calls it wine-8.17. Give it its own prefixes. 32-bit
#                   Direct3D 9 and older crash at startup, so only use it for
#                   DirectX 10 and 11.
#
# Everything goes in $BMA_CACHE (default: ~/Library/Caches/brokemyarm).
set -euo pipefail

choice=${1:-wine-11.23}
case $choice in
  wine-11.23 | wine-8.16-3shain) ;;
  *) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64 ;;
esac
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
engine=$cache/engines/prebuilt-$choice-dxmt-0.81
mkdir -p "$cache/downloads" "$cache/engines" "$cache/toolchains"
work=$(mktemp -d "$cache/unpack.XXXXXX")
trap 'rm -rf "$work"' EXIT

fetch() { # url sha256 [file name]
  local file=$cache/downloads/${3:-${1##*/}}
  if [ ! -f "$file" ]; then
    echo "downloading ${file##*/}" >&2
    curl -fsSL -o "$file.part" "$1"
    mv "$file.part" "$file"
  fi
  if [ "$(shasum -a 256 "$file" | cut -d' ' -f1)" != "$2" ]; then
    echo "checksum mismatch: $file" >&2
    exit 1
  fi
  echo "$file"
}

case $choice in
  wine-11.23)
    wine=$(fetch https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.23/wine-devel-11.23-macos-x64.tar.xz \
      65b8b5c9a3efce2c9048e3f1210d2e16800266fd641b4ed608a74332fad23a40)
    wine_root='Wine Devel.app/Contents/Resources/wine' ;;
  wine-8.16-3shain)
    # The release file is only called wine.tar.gz, so cache it under a clearer name.
    wine=$(fetch https://github.com/3Shain/wine/releases/download/v8.16-3shain/wine.tar.gz \
      289c7f19e270a3d3d0a6fdb07691b176c70a0795f6811e5255cba82425de4f10 wine-8.16-3shain.tar.gz)
    wine_root=. ;;
esac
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
  built=$(cd "$work/wine/$wine_root" && pwd -P)
  for arch in i386-windows x86_64-windows x86_64-unix; do
    cp "$work"/dxmt/v0.81/$arch/* "$built/lib/wine/$arch/"
  done
  mv "$built" "$engine"
fi

# This Wine ships an older Mono than the one it looks for. Without the right one, it
# opens a window for every new prefix, and setup waits until someone clicks.
if [ "$choice" = wine-8.16-3shain ] && [ ! -d "$engine/share/wine/mono/wine-mono-8.0.0" ]; then
  mono=$(fetch https://dl.winehq.org/wine/wine-mono/8.0.0/wine-mono-8.0.0-x86.tar.xz \
    14c7d76780b79dc62d8ed9d1759e7adcfa332bb2406e2e694dee7b2128cc7a77)
  tar xf "$mono" -C "$work"
  mv "$work/wine-mono-8.0.0" "$engine/share/wine/mono/"
fi
echo "$engine"
