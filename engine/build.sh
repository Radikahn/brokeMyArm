#!/bin/bash
# Builds an engine (Wine plus DXMT) from the source in third_party/ and prints
# its directory. See README.md in this directory.
#
#   engine/build.sh
#
# BMA_CACHE        where everything goes (default: ~/Library/Caches/brokemyarm)
# BMA_JOBS         how many compilers to run at once (default: 6)
# BMA_WINE_CFLAGS  compiler flags for Wine (default: -O2). Use "-g -O2" for
#                  debug symbols. Changing this rebuilds Wine from scratch.
set -euo pipefail

if [ -z "${BMA_NICED:-}" ]; then
  BMA_NICED=1 exec nice -n 15 "$0" "$@"
fi

root=$(cd "$(dirname "$0")/.." && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
jobs=${BMA_JOBS:-6}
wine_cflags=${BMA_WINE_CFLAGS:--O2}
mkdir -p "$cache/build" "$cache/engines"
cache=$(cd "$cache" && pwd -P)
# Compilers write the paths of source files into binaries, in log messages and
# debug records. These keep the builder's folders, and so their name, out.
cache_map="-ffile-prefix-map=$cache/="
source_map="-ffile-prefix-map=$root/third_party/="
host_cc="/usr/bin/clang -arch x86_64 $cache_map"
host_cxx="/usr/bin/clang++ -arch x86_64 $cache_map"

# DXMT needs macOS 14.
export MACOSX_DEPLOYMENT_TARGET=14.0
export LC_ALL=C
unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS CC CXX PKG_CONFIG_PATH CPATH LIBRARY_PATH

# shellcheck source=pins.sh
. "$root/engine/pins.sh"
# shellcheck source=deps.sh
. "$root/engine/deps.sh"

# One build tree per checkout, because Wine's tree refers to its source by path.
build=$cache/build/engine-$(printf %s "$root" | shasum -a 256 | cut -c1-8)
tools=$build/tools
mkdir -p "$build"

# A PATH with the build tools we name and nothing else from Homebrew, so its
# ARM64 libraries can't slip into the x86_64 build.
setup_tools() {
  local tool path missing=()
  rm -rf "$tools"
  mkdir "$tools"
  for tool in bison:bison meson:meson ninja:ninja cmake:cmake pkgconf:pkgconf gettext:msgfmt; do
    # Homebrew keeps some of these out of its bin directory.
    path=$(PATH=/opt/homebrew/opt/${tool%%:*}/bin:/opt/homebrew/bin command -v "${tool##*:}") ||
      { missing+=("${tool%%:*}"); continue; }
    ln -s "$path" "$tools/${tool##*:}"
  done
  if [ ${#missing[@]} -gt 0 ]; then
    echo "missing build tools; run: brew install ${missing[*]}" >&2
    exit 1
  fi
  ln -s pkgconf "$tools/pkg-config"
  export PATH=$tools:/usr/bin:/bin:/usr/sbin:/sbin
}

# Names the engine after everything that affects it, including uncommitted edits.
source_hash() {
  local index
  index=$(mktemp "$build/index.XXXXXX")
  cp "$(git -C "$root" rev-parse --path-format=absolute --git-path index)" "$index"
  {
    GIT_INDEX_FILE=$index git -C "$root" add -A third_party engine 2> /dev/null
    GIT_INDEX_FILE=$index git -C "$root" ls-files -s third_party engine/build.sh engine/deps.sh engine/pins.sh 2> /dev/null
    echo "$wine_cflags"
  } | shasum -a 256 | cut -c1-8
  rm -f "$index"
}

engine_path() { echo "$cache/engines/local-wine-$WINE_VERSION-dxmt-$DXMT_VERSION-$(source_hash)"; }

build_wine() {
  local dir=$build/wine lib args
  # Wine looks for its libraries two levels above each .so file. That is lib/ in
  # a finished engine and the top directory here, so both work unchanged.
  args=(
    --build=x86_64-apple-darwin
    --prefix=/engine
    --enable-archs=i386,x86_64
    --disable-tests
    --without-x --without-wayland --without-dbus --without-krb5 --without-gssapi
    CC="$host_cc" CXX="$host_cxx"
    i386_CC=i686-w64-mingw32-clang x86_64_CC=x86_64-w64-mingw32-clang
    # The build stops if Wine calls a function that MACOSX_DEPLOYMENT_TARGET lacks.
    # configure can't tell, because it only looks in the SDK. pipe2 needs macOS 27.
    CFLAGS="$wine_cflags $source_map $cache_map -Werror=unguarded-availability-new"
    CROSSCFLAGS="$wine_cflags $source_map $cache_map"
    ac_cv_func_pipe2=no
    CPPFLAGS="-I$sdl_dir/include -I$moltenvk_dir/include"
    LDFLAGS="-L$moltenvk_dir/lib -Wl,-rpath,@loader_path/../../"
    PKG_CONFIG_LIBDIR="$freetype_dir/lib/pkgconfig:$gnutls_dir/lib/pkgconfig:$sdl_dir/lib/pkgconfig:$inotify_dir/lib/pkgconfig:$gstreamer_dir/dev/lib/pkgconfig"
  )
  if [ "$(cat "$dir/configure.args" 2> /dev/null)" != "$(printf '%s\n' "${args[@]}")" ]; then
    echo "==> configuring Wine" >&2
    rm -rf "$dir"
    mkdir "$dir"
    for lib in "${runtime_libs[@]}"; do ln -s "$lib" "$dir/"; done
    (cd "$dir" && "$root/third_party/wine/configure" "${args[@]}") > "$build/wine-configure.log" 2>&1 ||
      { tail -30 "$build/wine-configure.log" >&2; exit 1; }
    # configure only warns when it can't find a library.
    for lib in SONAME_LIBFREETYPE SONAME_LIBGNUTLS SONAME_LIBSDL2 SONAME_LIBVULKAN HAVE_FFMPEG HAVE_SYS_INOTIFY_H; do
      grep -q "^#define $lib " "$dir/include/config.h" ||
        { echo "Wine's configure did not enable $lib; see $dir/config.log" >&2; exit 1; }
    done
    grep -q '^dlls/winegstreamer/winegstreamer.so:' "$dir/Makefile" ||
      { echo "Wine's configure did not enable GStreamer; see $dir/config.log" >&2; exit 1; }
    printf '%s\n' "${args[@]}" > "$dir/configure.args"
  fi
  echo "==> building Wine" >&2
  make -C "$dir" -j "$jobs" > "$build/wine-make.log" 2>&1 ||
    { grep -E -B2 -A8 'error:|\*\*\*' "$build/wine-make.log" | head -60 >&2; echo "full log: $build/wine-make.log" >&2; exit 1; }
}

build_dxmt() {
  local bits dir
  # DXMT calls "xcrun metal" and "git describe". Answer both here: the Metal
  # compiler lives in the cache, and a commit of this repo isn't DXMT's version.
  mkdir "$tools/dxmt"
  # The Metal compiler records the path of the file it reads, whatever it is told
  # to map, so it gets the source on its standard input instead.
  cat > "$tools/dxmt/xcrun" <<END
#!/bin/bash
if [ "\$1 \$2 \$3" = "-sdk macosx metal" ] || [ "\$1 \$2 \$3" = "-sdk macosx metallib" ]; then
  tool=\$3
  shift 3
  export SDKROOT=\$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
  if [ \$tool = metal ] && [ "\$3" = -c ]; then
    out=\$2 source=\$4
    shift 4
    exec "$metal_dir/Metal.xctoolchain/usr/bin/metal" -o "\$out" -I "\$(dirname "\$source")" -x metal -c "\$@" - < "\$source"
  fi
  exec "$metal_dir/Metal.xctoolchain/usr/bin/\$tool" "\$@"
fi
exec /usr/bin/xcrun "\$@"
END
  printf '#!/bin/sh\necho v%s\n' "$DXMT_VERSION" > "$tools/dxmt/git"
  chmod +x "$tools/dxmt/xcrun" "$tools/dxmt/git"

  for bits in 64 32; do
    dir=$build/dxmt$bits
    echo "==> building DXMT, $bits-bit" >&2
    (
      export PATH=$tools/dxmt:$PATH CC_FOR_BUILD=/usr/bin/clang CXX_FOR_BUILD=/usr/bin/clang++
      if [ "$(cat "$dir/llvm" 2> /dev/null)" != "$llvm_dir $cache_map" ]; then
        rm -rf "$dir"
        meson setup --cross-file "$root/third_party/dxmt/build-win$bits.txt" --buildtype release --prefix /engine \
          -Dstrip=true -Dnative_llvm_path="$llvm_dir" -Dwine_build_path="$build/wine" \
          -Dc_args="$cache_map" -Dcpp_args="$cache_map" -Dbuild.c_args="$cache_map" -Dbuild.cpp_args="$cache_map" \
          "$dir" "$root/third_party/dxmt"
        echo "$llvm_dir $cache_map" > "$dir/llvm"
      fi
      meson compile -C "$dir" -j "$jobs"
    ) > "$build/dxmt$bits.log" 2>&1 ||
      { tail -40 "$build/dxmt$bits.log" >&2; echo "full log: $build/dxmt$bits.log" >&2; exit 1; }
  done
}

# Puts everything together in a fresh directory next to the finished engines.
assemble() { # target
  local stage=$1.part file
  echo "==> assembling" >&2
  rm -rf "$stage" "$build/install"
  make -C "$build/wine" install-lib DESTDIR="$build/install" > "$build/install.log" 2>&1 ||
    { tail -30 "$build/install.log" >&2; exit 1; }
  mv "$build/install/engine" "$stage"

  # DXMT's DirectX 10 and 11 DLLs replace Wine's.
  for file in d3d10core.dll d3d11.dll dxgi.dll winemetal.dll; do
    cp "$(find "$build/dxmt64/src" -name "$file")" "$stage/lib/wine/x86_64-windows/"
    cp "$(find "$build/dxmt32/src" -name "$file")" "$stage/lib/wine/i386-windows/"
  done
  cp "$build/dxmt64/src/winemetal/unix/winemetal.so" "$stage/lib/wine/x86_64-unix/"

  for file in "${runtime_libs[@]}"; do cp "$file" "$stage/lib/"; done
  # -c makes copies that share disk space with the originals.
  cp -Rc "$gstreamer_dir/lib/gstreamer-1.0" "$stage/lib/"
  mkdir -p "$stage/libexec"
  cp -Rc "$gstreamer_dir/libexec/gstreamer-1.0" "$stage/libexec/"
  cp -Rc "$mono_dir/mono" "$gecko_dir/gecko" "$stage/share/wine/"

  # Debug records from the linker name the object files. Only what we built has
  # any that name our folders.
  (grep -rlaF -e "$cache/" -e "$root/" "$stage/bin" "$stage/lib" || true) | while read -r file; do
    case $(file -b "$file") in
      Mach-O*)
        strip -S "$file" 2> /dev/null
        codesign --force --sign - "$file" 2> /dev/null ;;
    esac
  done

  cat > "$stage/engine.json" <<END
{
  "manifestVersion": 1,
  "built": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "components": {
    "wine": "$WINE_VERSION",
    "dxmt": "$DXMT_VERSION",
    "freetype": "$FREETYPE_VERSION",
    "gnutls": "$GNUTLS_VERSION",
    "gstreamer": "$GSTREAMER_VERSION",
    "moltenvk": "$MOLTENVK_VERSION",
    "sdl2": "$SDL_VERSION",
    "wine-gecko": "$GECKO_VERSION",
    "wine-mono": "$MONO_VERSION"
  },
  "hostArchitecture": "x86_64",
  "windowsArchitectures": ["i386", "x86_64"],
  "graphicsMethods": ["dxmt", "wine"],
  "fixes": ["wow64-mode-switch", "desktop-output", "late-local-port", "many-com-servers", "low-priority-threads", "default-frame-latency", "even-display-rates", "past-constants", "keeps-full-screen", "offline-answer", "whole-program-desktop", "test-window-title", "opengl-context-end", "suspended-registers", "two-signals-at-once"],
  "features": ["browser-arguments", "resizable-desktop", "cross-process-windows", "fast-sync", "launchers-step-back"]
}
END
  "$root/engine/check-engine.sh" "$stage" >&2
  if [ "$1" != "$(engine_path)" ]; then
    echo "the source changed during the build; run it again" >&2
    exit 1
  fi
  mv "$stage" "$1"
}

setup_tools
engine=$(engine_path)
if [ ! -d "$engine" ]; then
  # One build at a time, because all worktrees share these directories. The braces
  # keep the variables that prepare_deps sets.
  mkdir -p "$cache/deps"
  {
    if ! lockf -s -t 0 9; then
      echo "waiting for another build to finish its libraries" >&2
      # lockf keeps a processor core busy while it waits. This sleeps.
      perl -MFcntl=:flock -e 'open my $lock, ">>&=", 9 or die "$!\n"; flock $lock, LOCK_EX or die "$!\n"'
    fi
    prepare_deps
  } 9> "$cache/deps/.lock"
  # Last, so that "clang" and "strip" still mean Apple's.
  PATH=$PATH:$mingw_dir/bin
  runtime_libs=(
    "$freetype_dir/lib/libfreetype.6.dylib"
    "$gnutls_dir/lib/libgnutls.30.dylib"
    "$sdl_dir/lib/libSDL2-2.0.0.dylib"
    "$moltenvk_dir/lib/libMoltenVK.dylib"
    "$gstreamer_dir"/lib/*.dylib
  )
  build_wine
  build_dxmt
  assemble "$engine"
fi
echo "$engine"
