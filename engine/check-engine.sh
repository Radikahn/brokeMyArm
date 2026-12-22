#!/bin/bash
# Checks that an engine can be moved and given away: every macOS binary in it is
# x86_64 and links only to macOS itself or to files inside the engine, and no file
# names a folder in the home of whoever runs this.
#
#   engine/check-engine.sh ENGINE_DIR
set -euo pipefail

[ $# -eq 1 ] || { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
engine=$(cd "$1" && pwd -P)
count=0 failed=0
problem() { echo "FAIL  ${file#"$engine"/}: $1"; failed=1; }

# The search path dyld uses for @rpath, with @loader_path filled in.
rpaths() {
  otool -l "$file" | awk '$1 == "cmd" { rpath = $2 == "LC_RPATH" } rpath && $1 == "path" { print $2 }' |
    while read -r path; do echo "${path/@loader_path/$(dirname "$file")}"; done
}

while read -r file; do
  count=$((count + 1))
  [ "$(lipo -archs "$file")" = x86_64 ] || problem "is for $(lipo -archs "$file")"
  search=$(rpaths)
  while read -r path; do
    case $path in
      '' | "$engine"/* | @executable_path/*) ;;
      *) problem "searches $path" ;;
    esac
  done <<< "$search"
  own_name=$(otool -D "$file" | sed 1d)
  while read -r lib; do
    [ "$lib" != "$own_name" ] || continue
    case $lib in
      '' | /usr/lib/* | /System/Library/*) ;;
      @loader_path/*)
        [ -e "$(dirname "$file")/${lib#@loader_path/}" ] || problem "can't find $lib" ;;
      @rpath/*)
        found=''
        while read -r path; do
          [ -z "$path" ] || [ ! -e "$path/${lib#@rpath/}" ] || found=1
        done <<< "$search"
        [ -n "$found" ] || problem "can't find $lib" ;;
      *) problem "links to $lib" ;;
    esac
  done < <(otool -L "$file" | awk 'NR > 1 { print $1 }')
done < <(find "$engine" -type f \
  \( -name '*.so' -o -name '*.dylib' -o -perm +111 ! -name '*.*' \) -exec sh -c 'file -b "$1" | grep -q ^Mach-O' _ {} \; -print)

[ $count -gt 0 ] || { echo "FAIL  no macOS binaries in $engine"; exit 1; }
while read -r file; do
  problem "has a path in $HOME, which names whoever built it"
done < <(LC_ALL=C grep -rlaF -e "$HOME/" "$engine" || true)
[ $failed -eq 0 ] && echo "PASS  $count macOS binaries link only inside the engine or to macOS"
exit $failed
