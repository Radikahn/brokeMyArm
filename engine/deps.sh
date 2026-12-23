# Fetches or builds everything the engine needs besides Wine and DXMT.
# Sourced by build.sh; not meant to be run by itself.
#
# Each component gets its own directory in $BMA_CACHE, named after its version
# and a hash of its recipe below. A finished directory never changes, so all
# worktrees can share it. Changing a recipe or a pin builds a new one.

fetch() { # url sha256 -> prints the path of the verified file
  local file=$cache/downloads/${1##*/}
  if [ ! -f "$file" ]; then
    echo "downloading ${1##*/}" >&2
    curl -fsSL -o "$file.part.$$" "$1"
    mv "$file.part.$$" "$file"
  fi
  if [ "$(shasum -a 256 "$file" | cut -d' ' -f1)" != "$2" ]; then
    echo "checksum mismatch: $file" >&2
    exit 1
  fi
  echo "$file"
}

unpack() { # url sha256 -> unpacks into ./src, without the top-level directory
  local file
  file=$(fetch "$1" "$2")
  mkdir -p src
  tar xf "$file" -C src --strip-components 1
}

# component NAME VERSION PIN_PREFIX...
# Runs build_NAME in an empty work directory with $out set to the directory to
# fill, unless that already happened. Sets NAME_dir to the result.
component() {
  local name=$1 version=$2 hash out work pins prefix status
  shift 2
  pins=$(for prefix; do compgen -v "${prefix}_" | while read -r v; do echo "$v=${!v}"; done; done)
  # host_cc has compiler flags; the cache's own path in them mustn't count.
  hash=$(printf '%s\n' "$(declare -f "build_$name")" "$pins" "$MACOSX_DEPLOYMENT_TARGET" "${host_cc//"$cache"/CACHE}" |
    shasum -a 256 | cut -c1-8)
  out=$cache/deps/$name-$version-$hash
  if [ ! -f "$out/.done" ]; then
    echo "==> $name $version" >&2
    rm -rf "$out"
    mkdir -p "$out"
    work=$(mktemp -d "$cache/build/$name.XXXXXX")
    # Not "(...) || fail", because bash ignores set -e on the left of ||.
    set +e
    (set -e; cd "$work"; "build_$name") > "$out.log" 2>&1
    status=$?
    set -e
    if [ $status -ne 0 ]; then
      tail -40 "$out.log" >&2
      echo "$name failed; full log: $out.log, work directory: $work" >&2
      exit 1
    fi
    rm -rf "$work"
    touch "$out/.done"
  fi
  printf -v "${name}_dir" %s "$out"
}

# Common arguments for autoconf packages. The compilers run natively and produce
# x86_64 code. Test programs run under Rosetta, so nothing counts as a cross build.
host_configure() {
  ./configure --build=x86_64-apple-darwin --prefix="$out" \
    CC="$host_cc" CXX="$host_cxx" "$@"
}

# Shared with tools/fetch-prebuilt-engine.sh and tests/run-probes.sh, which
# expect it at this path.
prepare_mingw() {
  local work
  mingw_dir=$cache/toolchains/llvm-mingw-$MINGW_VERSION-ucrt-macos-universal
  if [ ! -d "$mingw_dir" ]; then
    mkdir -p "$cache/toolchains"
    work=$(mktemp -d "$cache/build/mingw.XXXXXX")
    tar xf "$(fetch "$MINGW_URL" "$MINGW_SHA")" -C "$work"
    mv "$work"/* "$mingw_dir"
    rmdir "$work"
  fi
}

build_metal() {
  local bundle=$cache/downloads/MetalToolchain-$METAL_BUILD.exportedBundle image mount
  if [ ! -d "$bundle" ]; then
    mkdir export
    xcodebuild -downloadComponent metalToolchain -buildVersion "$METAL_BUILD" -exportPath "$PWD/export"
    mv export/*.exportedBundle "$bundle"
  fi
  image=$(echo "$bundle"/Restore/*.dmg)
  [ "$(shasum -a 256 "$image" | cut -d' ' -f1)" = "$METAL_SHA" ] || { echo "checksum mismatch: $image"; return 1; }
  mount=$PWD/mount
  mkdir "$mount"
  hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$image"
  cp -R "$mount/Metal.xctoolchain" "$out/" || { hdiutil detach -quiet "$mount"; return 1; }
  hdiutil detach -quiet "$mount"
}

build_llvm() {
  mkdir cmake
  tar xf "$(fetch "$LLVM_CMAKE_URL" "$LLVM_CMAKE_SHA")" -C cmake --strip-components 1
  unpack "$LLVM_URL" "$LLVM_SHA"
  # Same options as DXMT's own CI. LLVM looks for ../cmake/Modules.
  cmake -G Ninja -S src -B build \
    -DCMAKE_INSTALL_PREFIX="$out" \
    -DCMAKE_C_COMPILER=/usr/bin/clang -DCMAKE_CXX_COMPILER=/usr/bin/clang++ \
    -DCMAKE_OSX_ARCHITECTURES=x86_64 \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS="$cache_map" \
    -DCMAKE_CXX_FLAGS="-D_LIBCPP_KEEP_TRANSITIVE_INCLUDES_LLVM23 $cache_map" \
    -DLLVM_HOST_TRIPLE=x86_64-apple-darwin \
    -DLLVM_ENABLE_ASSERTIONS=Off \
    -DLLVM_ENABLE_ZSTD=Off \
    -DLLVM_TARGETS_TO_BUILD= \
    -DLLVM_BUILD_TOOLS=Off \
    -DLLVM_INCLUDE_TESTS=Off \
    -DLLVM_INCLUDE_BENCHMARKS=Off \
    -DLLVM_INCLUDE_EXAMPLES=Off
  ninja -C build -j "$jobs"
  ninja -C build install
}

build_freetype() {
  unpack "$FREETYPE_URL" "$FREETYPE_SHA"
  cd src
  host_configure --disable-static --with-zlib=yes \
    --with-png=no --with-bzip2=no --with-brotli=no --with-harfbuzz=no
  make -j "$jobs"
  make install
  install_name_tool -id @rpath/libfreetype.6.dylib "$out/lib/libfreetype.6.dylib"
}

# GnuTLS with its own dependencies linked in, so the engine gets one library.
build_gnutls() {
  local static=$PWD/static
  mkdir gmp nettle tasn1 gnutls
  (cd gmp && unpack "$GMP_URL" "$GMP_SHA" && cd src &&
    out=$static host_configure --enable-static --disable-shared --with-pic CFLAGS="-O2 -std=gnu17" &&
    make -j "$jobs" && make install)
  (cd nettle && unpack "$NETTLE_URL" "$NETTLE_SHA" && cd src &&
    out=$static host_configure --enable-static --disable-shared --enable-pic --disable-documentation \
      --disable-openssl --libdir="$static/lib" \
      CPPFLAGS="-I$static/include" LDFLAGS="-L$static/lib" &&
    make -j "$jobs" && make install)
  (cd tasn1 && unpack "$TASN1_URL" "$TASN1_SHA" && cd src &&
    out=$static host_configure --enable-static --disable-shared --with-pic --disable-doc &&
    make -j "$jobs" && make install)
  cd gnutls
  unpack "$GNUTLS_URL" "$GNUTLS_SHA"
  cd src
  PKG_CONFIG_LIBDIR=$static/lib/pkgconfig host_configure --disable-static --enable-shared \
    --with-included-unistring \
    --without-p11-kit --without-idn --without-brotli --without-zstd --without-zlib \
    --without-tpm --without-tpm2 --disable-libdane --disable-cxx --disable-tools \
    --disable-tests --disable-doc --disable-nls \
    --with-system-priority-file=/etc/gnutls/config \
    CPPFLAGS="-I$static/include" LDFLAGS="-L$static/lib"
  make -j "$jobs"
  make install
  install_name_tool -id @rpath/libgnutls.30.dylib "$out/lib/libgnutls.30.dylib"
  # Its own dependencies are inside it, so nobody else has to look for them.
  sed -i '' '/^Requires.private:/d; /^Libs.private:/d' "$out/lib/pkgconfig/gnutls.pc"
}

build_sdl() {
  unpack "$SDL_URL" "$SDL_SHA"
  cd src
  host_configure --disable-static --without-x
  make -j "$jobs"
  make install
  install_name_tool -id @rpath/libSDL2-2.0.0.dylib "$out/lib/libSDL2-2.0.0.dylib"
}

# Gives wineserver file change notifications, which it only knows from Linux.
build_inotify() {
  unpack "$INOTIFY_URL" "$INOTIFY_SHA"
  cd src
  # configure finds fdclosedir in the SDK, but it needs macOS 26.4.
  host_configure --enable-static --disable-shared ac_cv_func_fdclosedir=no
  make -j "$jobs"
  make install
}

build_moltenvk() {
  unpack "$MOLTENVK_URL" "$MOLTENVK_SHA"
  mkdir "$out/lib"
  lipo -thin x86_64 -output "$out/lib/libMoltenVK.dylib" \
    src/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib
  install_name_tool -id @rpath/libMoltenVK.dylib "$out/lib/libMoltenVK.dylib"
}

# Only the plugins for containers and codecs games use. Left out: network
# streaming, encoders, effects, capture, and every GPL plugin.
build_gstreamer() {
  local plugins=(
    coreelements typefindfunctions playback app
    audioconvert audioresample audiorate volume videoconvertscale videorate videofilter deinterlace
    asf avi flv isomp4 matroska mpegpsdemux mpegtsdemux ogg realmedia
    aiff wavparse rawparse id3demux apetag icydemux multifile
    audioparsers videoparsersbad opusparse
    libav vpx theora vorbis opus flac mpg123 speex wavpack
    adpcmdec alaw mulaw dvdlpcmdec jpeg png
  )
  local all=$PWD/all pkg plugin file dep queue=() i=0
  pkgutil --expand-full "$(fetch "$GSTREAMER_URL" "$GSTREAMER_SHA")" runtime
  pkgutil --expand-full "$(fetch "$GSTREAMER_DEVEL_URL" "$GSTREAMER_DEVEL_SHA")" devel
  mkdir "$all" "$out/lib" "$out/lib/gstreamer-1.0" "$out/libexec" "$out/libexec/gstreamer-1.0"
  for pkg in runtime/*.pkg devel/*.pkg; do
    [ -d "$pkg/Payload/lib" ] || [ -d "$pkg/Payload/include" ] || [ -d "$pkg/Payload/libexec" ] || continue
    case $pkg in *-gpl-*) continue ;; esac
    ditto "$pkg/Payload" "$all"
  done

  # Copy the plugins, then every library they need.
  for plugin in "${plugins[@]}"; do queue+=("lib/gstreamer-1.0/libgst$plugin.dylib"); done
  queue+=(libexec/gstreamer-1.0/gst-plugin-scanner)
  while [ $i -lt ${#queue[@]} ]; do
    file=${queue[$i]}
    i=$((i + 1))
    [ ! -e "$out/$file" ] || continue
    lipo -thin x86_64 -output "$out/$file" "$all/$file"
    while read -r dep; do queue+=("lib/${dep#@rpath/}"); done \
      < <(otool -L "$out/$file" | awk 'NR > 1 && $1 ~ /^@rpath\// && $1 !~ /\/libgst[a-z0-9]*\.dylib$/ { print $1 }')
  done

  # What compiling Wine needs. These stay behind when the engine is assembled.
  mkdir "$out/dev" "$out/dev/lib"
  cp -R "$all/include" "$out/dev/"
  cp -R "$all/lib/glib-2.0" "$out/dev/lib/"
  cp -RL "$all/lib/pkgconfig" "$out/dev/lib/"
  # Upstream's flags would write this directory's path into our binaries.
  sed -i '' 's/-Wl,-rpath,[^ ]*//g' "$out"/dev/lib/pkgconfig/*.pc
  for file in "$out"/lib/*.dylib; do
    dep=${file##*/}
    # libglib-2.0.0.dylib links as glib-2.0, but libavcodec.61.dylib as avcodec.
    case $dep in
      *-[12].0.0.dylib) ln -s "../../lib/$dep" "$out/dev/lib/${dep%.0.dylib}.dylib" ;;
      *) ln -s "../../lib/$dep" "$out/dev/lib/$(sed -E 's/(\.[0-9]+)+\.dylib$/.dylib/' <<< "$dep")" ;;
    esac
  done
}

build_mono() {
  unpack "$MONO_URL" "$MONO_SHA"
  mkdir "$out/mono"
  mv src "$out/mono/wine-mono-$MONO_VERSION"
}

build_gecko() {
  mkdir "$out/gecko"
  unpack "$GECKO_X86_URL" "$GECKO_X86_SHA"
  mv src "$out/gecko/wine-gecko-$GECKO_VERSION-x86"
  unpack "$GECKO_X64_URL" "$GECKO_X64_SHA"
  mv src "$out/gecko/wine-gecko-$GECKO_VERSION-x86_64"
}

prepare_deps() {
  mkdir -p "$cache/downloads" "$cache/deps" "$cache/build"
  prepare_mingw
  component metal "$METAL_BUILD" METAL
  component freetype "$FREETYPE_VERSION" FREETYPE
  component gnutls "$GNUTLS_VERSION" GNUTLS NETTLE GMP TASN1
  component sdl "$SDL_VERSION" SDL
  component inotify "$INOTIFY_VERSION" INOTIFY
  component moltenvk "$MOLTENVK_VERSION" MOLTENVK
  component gstreamer "$GSTREAMER_VERSION" GSTREAMER
  component mono "$MONO_VERSION" MONO
  component gecko "$GECKO_VERSION" GECKO
  component llvm "$LLVM_VERSION" LLVM
}
