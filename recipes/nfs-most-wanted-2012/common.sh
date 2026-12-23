# Shared by install.sh, play.sh and keys.sh. Source it; don't run it.
#
# BMA_CACHE   where engines, prefixes and games live (default ~/Library/Caches/brokemyarm)
# BMA_ENGINE  engine directory to use. The default is the Wine 8.16 engine, the
#             only ready-made one in which DXMT can draw in a window.
#
# The game can change anything under $run, and could swap a folder there for a
# link to your own files. So these scripts keep what they write themselves (logs,
# tools, the engine note) outside $run, and check for links before the few times
# they must create something inside it.

recipe=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$recipe/../.." && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
home=$cache/games/nfs-most-wanted-2012
run=$home/run                     # the sandbox's run directory: all the game may write
game=$run/game                    # the game's files; C:\Games\NFSMW in the prefix links here
dxmt_logs=$run/logs               # DXMT writes its log from inside the sandbox
logs=$home/logs                   # logs these scripts write
tools=$home/tools                 # helper programs these scripts build
prefix_engine=$home/prefix-engine # which engine made the prefix
engine=${BMA_ENGINE:-$("$root/tools/fetch-prebuilt-engine.sh" wine-8.16-3shain)}
engine=$(cd "$engine" && pwd -P)
sandbox=$root/tools/sandbox/sandboxed-wine
cc=$cache/toolchains/llvm-mingw-20261215-ucrt-macos-universal/bin/i686-w64-mingw32-clang
game_dir_win='C:\Games\NFSMW'
# The desktop's name is the window's title. BMA_SECONDS is for tests, so make those
# windows say that they are one: what someone plays in a test copy can be lost.
desktop_name=NFSMW
[ -z "${BMA_SECONDS:-}" ] || desktop_name=TEST-do-not-play
saves="drive_c/users/$(id -un)/Documents/Criterion Games" # settings and saves, in the prefix

# Never load Mono or Gecko, never write menu entries, and don't start winedbg on
# a crash: it floods the log and can hang.
export WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe,winedbg.exe=d${BMA_DLLOVERRIDES:+;$BMA_DLLOVERRIDES}"

stop_wine() { WINEPREFIX=$run/prefix "$engine/bin/wineserver" -k 2>/dev/null || true; }

# Stops the script if any of these is a link, or is something other than a folder.
real_folders() {
  local path
  for path; do
    if [ -L "$path" ] || { [ -e "$path" ] && [ ! -d "$path" ]; }; then
      echo "$path should be a folder and isn't. Nothing was changed; look at it before you go on." >&2
      exit 1
    fi
  done
}

# A prefix made by one Wine version must not be opened by another.
check_prefix_engine() {
  [ -f "$run/prefix/system.reg" ] && [ -f "$prefix_engine" ] || return 0
  if [ "$(cat "$prefix_engine")" != "$(basename "$engine")" ]; then
    echo "The prefix in $run was made by $(cat "$prefix_engine"), not $(basename "$engine")." >&2
    # A new name each time. In a folder left from an earlier change, mv would put
    # the prefix inside it, and cp would then bring back the older save.
    local old
    old=$home/prefix-old-$(date +%Y%m%d-%H%M%S)
    echo "Your settings and saves are in it, so don't delete it. Move it aside:" >&2
    echo "  mv '$run/prefix' '$old'" >&2
    echo "Run this again to make a new one, and close the game. Then copy your settings and saves over:" >&2
    echo "  cp -Rp '$old/$saves' '$run/prefix/${saves%/*}/'" >&2
    exit 1
  fi
}

# Creates the prefix inside the sandbox if it isn't there, and links the game into it.
# The game is kept beside the prefix so the prefix can be thrown away and remade.
ensure_prefix() {
  local games=$run/prefix/drive_c/Games
  check_prefix_engine
  mkdir -p "$logs"
  if [ ! -f "$run/prefix/system.reg" ]; then
    echo "creating the Wine prefix with $(basename "$engine")" >&2
    "$sandbox" --engine "$engine" --run-dir "$run" -- wineboot -u >"$logs/prefix.log" 2>&1
    WINEPREFIX=$run/prefix "$engine/bin/wineserver" -w 2>/dev/null || true
    basename "$engine" > "$prefix_engine"
  fi
  real_folders "$run/prefix" "$run/prefix/drive_c" "$games" "$game" "$dxmt_logs"
  mkdir -p "$game" "$games" "$dxmt_logs"
  if [ "$(readlink "$games/NFSMW" 2>/dev/null)" != ../../../game ]; then
    # Removing a link never touches what it points at.
    [ ! -L "$games/NFSMW" ] || rm "$games/NFSMW"
    [ ! -e "$games/NFSMW" ] || { echo "$games/NFSMW should be a link to the game and isn't." >&2; exit 1; }
    ln -s ../../../game "$games/NFSMW"
  fi
  default_settings
}

# Starts a new prefix with the game's reverberation off, because with it on sounds
# repeat, and with work on several frames at once, because without it the game is
# slow (see README.md). Settings that are already there are never touched. The file
# is written from inside the sandbox, so a link there can't lead it elsewhere.
default_settings() {
  [ ! -e "$run/prefix/$saves/Need For Speed(TM) Most Wanted/config.NFS13Save" ] || return 0
  mkdir -p "$tools"
  cp "$recipe/default-settings.cmd" "$recipe/default-settings.ini" "$tools/"
  "$sandbox" --engine "$engine" --run-dir "$run" --read "$tools" -- \
    cmd /c "Z:$tools/default-settings.cmd" >"$logs/settings.log" 2>&1 ||
    echo "could not write the game's first settings file, see $logs/settings.log" >&2
  WINEPREFIX=$run/prefix "$engine/bin/wineserver" -w 2>/dev/null || true
}
