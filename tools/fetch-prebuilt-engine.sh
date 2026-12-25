#!/bin/bash
# Installs a ready-made engine (Wine plus DXMT), so games can be played without
# building one: ours, or one that is put together from pinned upstream builds. Also
# unpacks the compiler used for the Windows test programs. Prints the engine directory.
#
#   tools/fetch-prebuilt-engine.sh [--engine-only] [--progress] [ENGINE]
#   tools/fetch-prebuilt-engine.sh --list
#
# wine-12.0-rc3     Our own, which can do the most. engine/publish.sh published it.
#                   The app recommends it.
# wine-11.23        The default. Gcenx's build of upstream Wine. DXMT can only
#                   render off screen with it: creating a window's swap chain
#                   fails, because winemac.so doesn't export what DXMT needs.
# wine-8.16-3shain  The Wine that DXMT's own CI uses, by DXMT's author. DXMT
#                   can draw in windows. It is much older, and `wine --version`
#                   calls it wine-8.17. Give it its own prefixes. 32-bit
#                   Direct3D 9 and older crash at startup, so only use it for
#                   DirectX 10 and 11.
#
# --engine-only     Without the compiler, and without keeping what was downloaded.
# --progress        For programs: prints lines of fields with tabs between them
#                   instead of the directory. Stops when nobody reads them any more.
#                     waiting                    another copy of this script is busy
#                     downloading BYTES TOTAL
#                     unpacking
#                     done DIRECTORY
#                     failed REASON DETAILS      offline, download, checksum, space or other
# --list            Prints a line for each engine, the best first: its name, its
#                   folder's name, the bytes still to download, the free bytes that
#                   installing it needs and the bytes it takes afterwards. The app
#                   reads this.
#
# Everything goes in $BMA_CACHE (default: ~/Library/Caches/brokemyarm). An engine
# appears there in one step, when it's complete. Only one copy of this script works
# at a time, and it removes what a killed one left behind.
set -euo pipefail

choice=wine-11.23
engine_only='' progress='' list=''
for argument in "$@"; do
  case $argument in
    --engine-only) engine_only=1 ;;
    --progress) progress=1 ;;
    --list) list=1 ;;
    wine-12.0-rc3 | wine-11.23 | wine-8.16-3shain) choice=$argument ;;
    *) sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 64 ;;
  esac
done
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}

# What to download: address, SHA-256, size, and the name to keep it under.
mingw='https://github.com/mstorsjo/llvm-mingw/releases/download/20261215/llvm-mingw-20261215-ucrt-macos-universal.tar.xz
  b4351e7d29b9b0a706802a29e9006b0c617e06608d8d781d521d463c783bf46c 125039136 llvm-mingw-20261215-ucrt-macos-universal.tar.xz'
choose() {
  engine=$cache/engines/prebuilt-$1-dxmt-0.81
  dxmt='https://github.com/3Shain/dxmt/releases/download/v0.81/dxmt-v0.81.tar.gz
    476e59eccd974c3dc74510ea8a9d8d923684414ff1a67c3c76d919cc05eccbe3 35092578 dxmt-v0.81.tar.gz'
  unpacking_bytes=110000000 # DXMT, before its files are copied into the engine
  mono=''
  case $1 in
    wine-12.0-rc3)
      # Everything is in it. Our builds have the same name on every Mac.
      wine_root=local-wine-12.0-rc3-dxmt-0.81-d68da9d7
      engine=$cache/engines/$wine_root
      wine='https://github.com/Radikahn/brokeMyArm/releases/download/engine-wine-12.0-rc3-dxmt-0.81-d68da9d7/local-wine-12.0-rc3-dxmt-0.81-d68da9d7.tar.xz
        78bb577b3dc373779bf31b0b80c0456315e09bd083a537c73797746b64e7613b 212012832 local-wine-12.0-rc3-dxmt-0.81-d68da9d7.tar.xz'
      dxmt='' unpacking_bytes=0
      installed_bytes=1030365184 ;;
    wine-11.23)
      wine='https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.23/wine-devel-11.23-macos-x64.tar.xz
        65b8b5c9a3efce2c9048e3f1210d2e16800266fd641b4ed608a74332fad23a40 225802776 wine-devel-11.23-macos-x64.tar.xz'
      wine_root='Wine Devel.app/Contents/Resources/wine'
      installed_bytes=950000000 ;;
    wine-8.16-3shain)
      # The release file is only called wine.tar.gz, so cache it under a clearer name.
      wine='https://github.com/3Shain/wine/releases/download/v8.16-3shain/wine.tar.gz
        289c7f19e270a3d3d0a6fdb07691b176c70a0795f6811e5255cba82425de4f10 230434672 wine-8.16-3shain.tar.gz'
      wine_root=.
      installed_bytes=1160000000
      # This Wine ships an older Mono than the one it looks for. Without the right one, it
      # opens a window for every new prefix, and setup waits until someone clicks.
      mono='https://dl.winehq.org/wine/wine-mono/8.0.0/wine-mono-8.0.0-x86.tar.xz
        14c7d76780b79dc62d8ed9d1759e7adcfa332bb2406e2e694dee7b2128cc7a77 42360588 wine-mono-8.0.0-x86.tar.xz' ;;
  esac
}

# Sets total_bytes to the size of the downloads that aren't in the cache.
add_up() { # download...
  local download url sha size name
  total_bytes=0
  for download in "$@"; do
    read -r -d '' url sha size name <<< "$download" || true
    [ -f "$cache/downloads/$name" ] || total_bytes=$((total_bytes + size))
  done
}

if [ -n "$list" ]; then
  for name in wine-12.0-rc3 wine-8.16-3shain wine-11.23; do
    choose "$name"
    add_up "$wine" ${dxmt:+"$dxmt"} ${mono:+"$mono"}
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "${engine##*/}" "$total_bytes" \
      $((total_bytes + unpacking_bytes + installed_bytes)) "$installed_bytes"
  done
  exit
fi

choose "$choice"
child='' work='' finished=''
finish() {
  local status=$?
  trap '' HUP INT TERM PIPE
  if [ -n "$child" ]; then
    kill "$child" 2>/dev/null || true
    wait "$child" 2>/dev/null || true
  fi
  [ -z "$work" ] || rm -rf "$work" 2>/dev/null || true
  # Whatever wasn't expected still has to reach the program that's reading.
  if [ "$status" != 0 ] && [ -z "$finished" ] && [ -n "$progress" ]; then
    printf 'failed\tother\tit stopped with status %s\n' "$status" 2>/dev/null || true
  fi
  exit "$status"
}
trap finish EXIT
trap 'finished=1; exit 129' HUP
trap 'finished=1; exit 130' INT
trap 'finished=1; exit 143' TERM
trap 'finished=1; exit 141' PIPE

tell() { # field...
  local IFS=$'\t'
  [ -z "$progress" ] || printf '%s\n' "$*" 2>/dev/null || { finished=1; exit 141; }
}

fail() { # reason, details
  if [ -n "$progress" ]; then tell failed "$1" "$(printf %s "$2" | tr '\t\n' '  ')"; else echo "$2" >&2; fi
  finished=1
  exit 1
}

# Runs a command so that a signal can end it, and tells how far it is. The exit
# status is in `status`, and what it said in $work/errors.
run() { # function that tells, command...
  local teller=$1
  shift
  "$@" > /dev/null 2> "$work/errors" 9>&- &
  child=$!
  while kill -0 "$child" 2>/dev/null; do
    "$teller"
    sleep 0.2
  done
  status=0
  wait "$child" || status=$?
  child=''
}

must_run() { # what it does, command...
  local action=$1 errors
  shift
  run tell_unpacking "$@"
  [ "$status" != 0 ] || return 0
  errors=$(tail -n 3 "$work/errors")
  # On a full disk, there may have been no room for the message either.
  if [ "$(df -k "$work" | awk 'END { print $4 }')" -lt 1024 ]; then errors='No space left'; fi
  case $errors in
    *'No space left'*) fail space "no space left on the disk, so it couldn't $action" ;;
    *) fail other "couldn't $action: $errors" ;;
  esac
}

tell_unpacking() { tell unpacking; }
tell_download() { tell downloading $((done_bytes + $(stat -f %z "$part" 2>/dev/null || echo 0))) "$total_bytes"; }

sum() { shasum -a 256 "$1" | cut -d' ' -f1; }

# Sets `fetched` to a file with the right checksum.
fetch() { # download
  local url sha size name file
  read -r -d '' url sha size name <<< "$1" || true
  file=$cache/downloads/$name
  if [ -f "$file" ]; then
    fetched=$file
    [ "$(sum "$file")" != "$sha" ] || return 0
    [ -n "$engine_only" ] || fail checksum "checksum mismatch: $file"
    # Not ours to delete, so download another one.
    total_bytes=$((total_bytes + size))
  fi
  [ -n "$progress" ] || echo "downloading $name" >&2
  part=$work/$name
  run tell_download curl -fsSL --connect-timeout 30 --speed-limit 1000 --speed-time 60 -o "$part" "$url"
  case $status in
    0) ;;
    5 | 6 | 7 | 28 | 35 | 52 | 55 | 56) fail offline "couldn't download $name: $(tail -n 1 "$work/errors")" ;;
    23) fail space "no space left on the disk for $name: $(tail -n 1 "$work/errors")" ;;
    *) fail download "couldn't download $name: $(tail -n 1 "$work/errors")" ;;
  esac
  [ "$(sum "$part")" = "$sha" ] || fail checksum "checksum mismatch: $name from $url"
  done_bytes=$((done_bytes + size))
  if [ -n "$engine_only" ]; then
    fetched=$part
  else
    mv "$part" "$file"
    fetched=$file
  fi
}

mkdir -p "$cache/engines"
[ -n "$engine_only" ] || mkdir -p "$cache/downloads" "$cache/toolchains"

# The lock belongs to this process, so it goes away however the process ends.
exec 9> "$cache/engines/.prebuilt.lock"
until perl -e 'use Fcntl ":flock"; open(my $lock, ">&=", 9) or die; exit !flock($lock, LOCK_EX | LOCK_NB)'; do
  tell waiting
  sleep 0.5
done
rm -rf "$cache"/engines/.prebuilt-work.* 2>/dev/null || true
# Beside the engines, so that moving one into place is a single step.
work=$(mktemp -d "$cache/engines/.prebuilt-work.XXXXXX")

is_new='' needs_mono=''
[ -d "$engine" ] || is_new=1
[ -z "$mono" ] || [ -d "$engine/share/wine/mono/wine-mono-8.0.0" ] || needs_mono=$mono
done_bytes=0
if [ -z "$engine_only" ]; then
  add_up "$wine" ${dxmt:+"$dxmt"} "$mingw" ${needs_mono:+"$needs_mono"}
elif [ -n "$is_new" ]; then
  add_up "$wine" ${dxmt:+"$dxmt"} ${needs_mono:+"$needs_mono"}
else
  add_up ${needs_mono:+"$needs_mono"}
fi

# Everything is here before anything is unpacked.
if [ -n "$is_new" ] || [ -z "$engine_only" ]; then
  fetch "$wine"; wine_file=$fetched
  if [ -n "$dxmt" ]; then fetch "$dxmt"; dxmt_file=$fetched; fi
fi
if [ -z "$engine_only" ]; then fetch "$mingw"; mingw_file=$fetched; fi
if [ -n "$needs_mono" ]; then fetch "$needs_mono"; mono_file=$fetched; fi

if [ -z "$engine_only" ] && [ ! -d "$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal" ]; then
  mkdir "$work/mingw"
  must_run "unpack the compiler" tar xf "$mingw_file" -C "$work/mingw"
  mv "$work"/mingw/* "$cache/toolchains/"
fi

built=$engine
if [ -n "$is_new" ]; then
  mkdir "$work/wine" "$work/dxmt"
  must_run "unpack Wine" tar xf "$wine_file" -C "$work/wine"
  built=$(cd "$work/wine/$wine_root" && pwd -P)
  if [ -n "$dxmt" ]; then
    must_run "unpack DXMT" tar xf "$dxmt_file" -C "$work/dxmt"
    for arch in i386-windows x86_64-windows x86_64-unix; do
      must_run "add DXMT to Wine" cp "$work"/dxmt/v0.81/$arch/* "$built/lib/wine/$arch/"
    done
  fi
fi
if [ -n "$needs_mono" ]; then
  must_run "unpack Mono" tar xf "$mono_file" -C "$work"
  mkdir -p "$built/share/wine/mono"
  mv "$work/wine-mono-8.0.0" "$built/share/wine/mono/"
fi
if [ -n "$is_new" ]; then mv "$built" "$engine"; fi
finished=1
if [ -n "$progress" ]; then tell "done" "$engine"; else echo "$engine"; fi
