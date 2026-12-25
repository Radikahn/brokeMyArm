#!/bin/bash
# Publishes the engine that engine/build.sh makes as a release on GitHub, so that people
# can install it from the app without building it. Test the engine first.
#
#   engine/publish.sh pack FOLDER    puts the files of the release in FOLDER
#   engine/publish.sh send FOLDER    publishes them, and prints the lines that
#                                    tools/fetch-prebuilt-engine.sh needs. Uses `gh`
#
# The files are the engine, with the licences of everything in it, and the source of its
# libraries that are under the LGPL. The source of Wine and DXMT is in the commit that the
# release belongs to.
#
# Building an engine doesn't use this file, so changing it doesn't make a new engine.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
die() { echo "$*" >&2; exit 1; }

# shellcheck source=pins.sh
. "$root/engine/pins.sh"
# For `fetch`, which names a file after the last part of its address.
# shellcheck source=deps.sh
. "$root/engine/deps.sh"

mono_license="https://raw.githubusercontent.com/wine-mono/wine-mono/wine-mono-$MONO_VERSION/COPYING#/wine-mono-$MONO_VERSION-COPYING
  0265443ffc97c9450dbcf402c2430bf9fe87d7a6c92d5d7684fcecfe749bf75d"
gecko_license='https://www.mozilla.org/media/MPL/2.0/index.txt#/MPL-2.0.txt
  3f3d9e0024b1921b067d6f7f88deb4a60cbe7a78e76c64e3f1d7fc3b779b9d04'

# The parts of GStreamer's official build that are in the engine.
gstreamer_parts='bzip2 ffmpeg flac glib gst-plugins-bad-1.0 gst-plugins-base-1.0 gstreamer-1.0 libffi
  libjpeg-turbo libogg libpng libtheora libvorbis libvpx mpg123 opus orc pcre2 proxy-libintl speex wavpack zlib'
# The source of those under the LGPL, and first the recipes and patches that they were built
# with. The versions and checksums are the ones in those recipes.
gstreamer_sources="
  https://gitlab.freedesktop.org/gstreamer/cerbero/-/archive/$GSTREAMER_VERSION/cerbero-$GSTREAMER_VERSION.tar.gz
    08a54b6c706df5c6f5fcae3f987b7f2d3a39f5ba4afb3bf6bcdf920db897021f
  https://gstreamer.freedesktop.org/src/gstreamer/gstreamer-$GSTREAMER_VERSION.tar.xz
    041320e1889a998af84084546dbc4028d977727c4b9e247e67b6716dc0e597f8
  https://gstreamer.freedesktop.org/src/gst-plugins-base/gst-plugins-base-$GSTREAMER_VERSION.tar.xz
    b8794b37bf24ab961444a32e4584d80718ef46f6172b5894a1cff472703520ab
  https://gstreamer.freedesktop.org/src/gst-plugins-good/gst-plugins-good-$GSTREAMER_VERSION.tar.xz
    1d5b4eadb355abebc73007431040802697331f50800b301369dcdbe1435ecd80
  https://gstreamer.freedesktop.org/src/gst-plugins-bad/gst-plugins-bad-$GSTREAMER_VERSION.tar.xz
    d1f977b31a955f2e4056bf76e4140aedb6514dd4ac6cf827677053b6778b37ae
  https://gstreamer.freedesktop.org/src/gst-libav/gst-libav-$GSTREAMER_VERSION.tar.xz
    0a1988dff6fee52a238544187c58a843091d054b2c93bcb559cb505153930153
  https://ffmpeg.org/releases/ffmpeg-7.1.tar.xz
    40973d44970dbc83ef302b0609f2e74982be2d85916dd2ee7472d30678a7abe6
  https://download.gnome.org/sources/glib/2.82/glib-2.82.4.tar.xz
    37dd0877fe964cd15e9a2710b044a1830fb1bd93652a6d0cb6b8b2dff187c709
  https://github.com/frida/proxy-libintl/archive/refs/tags/0.5/proxy-libintl-0.5.tar.gz
    f7a1cbd7579baaf575c66f9d99fb6295e9b0684a28b095967cfda17857595303
  https://downloads.sourceforge.net/project/mpg123/mpg123/1.32.7/mpg123-1.32.7.tar.bz2
    3c8919243707951cac0e3c39bbf28653bcaffc43c98ff16801a27350db8f0f21"

# Copies licences out of an archive.
from() { # archive, part, file in the archive...
  local archive=$1 part=$licenses/$2 file
  shift 2
  mkdir -p "$part"
  for file in "$@"; do tar xOf "$archive" "$file" > "$part/${file##*/}"; done
}

add_licenses() {
  local part third=$root/third_party mingw=llvm-mingw-$MINGW_VERSION-ucrt-macos-universal
  mkdir -p "$licenses"/{wine,dxmt,wine-mono,wine-gecko}
  cp "$third"/wine/{LICENSE,COPYING.LIB,AUTHORS} "$licenses/wine/"
  cp "$third"/dxmt/{LICENSE,LICENSE.OLD,COPYING.LIB,src/util/dxvk.LICENSE,include/native/directx/COPYING.MinGW-w64.txt} "$licenses/dxmt/"
  cp "$third/dxmt/external/nvapi/License.txt" "$licenses/dxmt/nvapi.LICENSE"
  # shellcheck disable=SC2086 # an address and a checksum
  { cp "$(fetch $mono_license)" "$licenses/wine-mono/COPYING"; cp "$(fetch $gecko_license)" "$licenses/wine-gecko/MPL-2.0.txt"; }

  from "$(fetch "$LLVM_URL" "$LLVM_SHA")" llvm "llvm-$LLVM_VERSION.src/LICENSE.TXT"
  from "$(fetch "$MINGW_URL" "$MINGW_SHA")" llvm-mingw \
    "$mingw"/{LICENSE.TXT,x86_64-w64-mingw32/share/mingw32/COPYING{,.MinGW-w64.txt,.MinGW-w64-runtime.txt,.winpthreads.txt}}
  from "$(fetch "$GNUTLS_URL" "$GNUTLS_SHA")" gnutls "gnutls-$GNUTLS_VERSION"/{COPYING,COPYING.LESSERv2}
  from "$(fetch "$GMP_URL" "$GMP_SHA")" gmp "gmp-$GMP_VERSION"/COPYING{v2,v3,.LESSERv3}
  from "$(fetch "$NETTLE_URL" "$NETTLE_SHA")" nettle "nettle-$NETTLE_VERSION"/COPYING{v2,v3,.LESSERv3}
  from "$(fetch "$TASN1_URL" "$TASN1_SHA")" libtasn1 "libtasn1-$TASN1_VERSION"/{COPYING,COPYING.LESSERv2}
  from "$(fetch "$FREETYPE_URL" "$FREETYPE_SHA")" freetype "freetype-$FREETYPE_VERSION"/{LICENSE.TXT,docs/FTL.TXT}
  from "$(fetch "$SDL_URL" "$SDL_SHA")" sdl2 "SDL2-$SDL_VERSION"/{LICENSE.txt,src/hidapi/LICENSE-bsd.txt}
  from "$(fetch "$INOTIFY_URL" "$INOTIFY_SHA")" libinotify-kqueue "libinotify-$INOTIFY_VERSION/LICENSE"
  from "$(fetch "$MOLTENVK_URL" "$MOLTENVK_SHA")" moltenvk MoltenVK/LICENSE

  pkgutil --expand-full "$(fetch "$GSTREAMER_DEVEL_URL" "$GSTREAMER_DEVEL_SHA")" "$work/gstreamer"
  for part in $gstreamer_parts; do
    mkdir "$licenses/$part"
    # Not the folder `bins`, which is about programs that aren't in the engine.
    find "$work"/gstreamer/*.pkg/Payload/share/licenses/"$part" -maxdepth 1 -type f -exec cp {} "$licenses/$part/" \;
    [ -n "$(ls "$licenses/$part")" ] || die "GStreamer's package has no licence for $part."
  done
}

list_parts() {
  cat <<END
# What's in this engine

Wine and DXMT with BrokeMyArm's changes, and the libraries that they need. All of it is free
software. The licences are in the folders beside this file.

| Part | Version | Licence |
| --- | --- | --- |
| Wine | $WINE_VERSION, changed | LGPL 2.1 or later |
| DXMT | $DXMT_VERSION, changed | LGPL 2.1 or later |
| LLVM, in DXMT | $LLVM_VERSION | Apache 2.0 with LLVM exceptions |
| LLVM and MinGW-w64 runtime, in the Windows files | llvm-mingw $MINGW_VERSION | Apache 2.0 with LLVM exceptions, ZPL 2.1 and others |
| Wine Mono | $MONO_VERSION | MIT, LGPL and others |
| Wine Gecko | $GECKO_VERSION | MPL 2.0 |
| GnuTLS | $GNUTLS_VERSION | LGPL 2.1 or later |
| Nettle and GMP, in GnuTLS | $NETTLE_VERSION and $GMP_VERSION | LGPL 3 or later, or GPL 2 or later |
| libtasn1, in GnuTLS | $TASN1_VERSION | LGPL 2.1 or later |
| FreeType | $FREETYPE_VERSION | FreeType License |
| SDL | $SDL_VERSION | zlib |
| libinotify-kqueue, in wineserver | $INOTIFY_VERSION | MIT |
| MoltenVK | $MOLTENVK_VERSION | Apache 2.0 |
| GStreamer, with GLib and FFmpeg | $GSTREAMER_VERSION | LGPL 2.1 or later |
| The other libraries of GStreamer's official build | $GSTREAMER_VERSION | see their folders |

## Source

- Wine and DXMT: \`third_party\` in commit $commit of BrokeMyArm. \`engine/build.sh\` there makes this engine.
- The libraries under the LGPL: \`$name-sources.tar\`, beside the engine where it's published.
- Wine Mono: https://dl.winehq.org/wine/wine-mono/$MONO_VERSION/wine-mono-$MONO_VERSION-src.tar.xz
- Wine Gecko: https://dl.winehq.org/wine/wine-gecko/$GECKO_VERSION/wine-gecko-$GECKO_VERSION-src.tar.xz
- Everything else: the addresses are in \`engine/pins.sh\` in the same commit, and in GStreamer's recipes, which are with the libraries' source.
END
}

pack() {
  local folder=$1 engine url sha
  [ -z "$(git -C "$root" status --porcelain -- third_party engine/build.sh engine/deps.sh engine/pins.sh)" ] ||
    die "There are changes that aren't committed, and people have to be able to find the engine's source."
  commit=$(git -C "$root" rev-parse HEAD)
  engine=$("$root/engine/build.sh")
  name=${engine##*/}
  mkdir -p "$folder"
  folder=$(cd "$folder" && pwd -P)
  work=$(mktemp -d "$folder/.pack.XXXXXX")
  trap 'rm -rf "$work"' EXIT

  cp -Rc "$engine" "$work/$name"
  licenses=$work/$name/licenses
  add_licenses
  list_parts > "$licenses/README.md"
  "$root/engine/check-engine.sh" "$work/$name"

  mkdir "$work/sources"
  while read -r -d ' ' url && read -r -d ' ' sha; do
    cp "$(fetch "$url" "$sha")" "$work/sources/"
  done <<< "$(xargs <<< "$GNUTLS_URL $GNUTLS_SHA $NETTLE_URL $NETTLE_SHA $GMP_URL $GMP_SHA $TASN1_URL $TASN1_SHA $gstreamer_sources") "
  # tar would write down the name of whoever packs it.
  local nobody=(--uid 0 --gid 0 --uname root --gname wheel --no-xattrs --no-mac-metadata)
  tar -cf "$folder/$name-sources.tar" "${nobody[@]}" -C "$work" sources
  tar -cJf "$folder/$name.tar.xz" "${nobody[@]}" --options 'xz:compression-level=9,xz:threads=0' -C "$work" "$name"

  printf '%s\n' "$commit" > "$folder/commit"
  du -sk "$work/$name" | awk '{ print $1 * 1024 }' > "$folder/installed-bytes"
  cat > "$folder/notes.md" <<END
An engine is what runs Windows programs: Wine $WINE_VERSION and DXMT $DXMT_VERSION with BrokeMyArm's changes. BrokeMyArm installs it for you, so there is nothing to download here.

- \`$name.tar.xz\` is the engine. \`licenses/README.md\` in it lists its parts, their licences and where their source is.
- \`$name-sources.tar\` has the source of its libraries that are under the LGPL.
- The source of Wine and DXMT is commit $commit, in \`third_party\`.
END
  ls -l "$folder"
}

send() {
  local folder=$1 archive name tag
  archive=$(ls "$folder"/local-wine-*.tar.xz)
  name=$(basename "$archive" .tar.xz)
  tag=engine-${name#local-}
  # The app gets its own new versions from the latest release, so this one mustn't be that.
  gh release create "$tag" "$archive" "$folder/$name-sources.tar" --target "$(cat "$folder/commit")" \
    --title "Engine: Wine $WINE_VERSION with DXMT $DXMT_VERSION (${name##*-})" --notes-file "$folder/notes.md" --latest=false
  cat <<END

For tools/fetch-prebuilt-engine.sh:
  $(gh repo view --json url --jq .url)/releases/download/$tag/$name.tar.xz
  $(shasum -a 256 "$archive" | cut -d' ' -f1) $(stat -f %z "$archive") $name.tar.xz
  installed_bytes=$(cat "$folder/installed-bytes")
END
}

case "${1:-} $#" in
  "pack 2") pack "$2" ;;
  "send 2") send "$2" ;;
  *) die "Usage: engine/publish.sh pack FOLDER, or engine/publish.sh send FOLDER" ;;
esac
