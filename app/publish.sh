#!/bin/bash
# Makes a version of BrokeMyArm that other Macs can install, and publishes it as a release
# on GitHub. GitHub does both by itself after every change of the app on `main`: see
# .github/workflows/app.yml.
#
#   app/publish.sh pack FOLDER [APP]    builds the app and packs it, or packs APP
#   app/publish.sh send FOLDER          publishes what was packed. Needs `gh`, signed in
#   app/publish.sh waiting              prints "yes" if the app has changed since the newest
#                                       release, and otherwise "no". Needs `gh` too
#
# FOLDER has the same layout as the releases on GitHub: the files of each version are in
# download/TAG, and latest/download leads to the newest. So app/install.sh and the app can
# get new versions from it too, with file:///FOLDER as BMA_SOURCE.
#
# The files are the app, install.sh, and update.json, which describes the version for
# both: see core/Sources/BrokeMyArmCore/UpdateSource.swift.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
die() { echo "$*" >&2; exit 1; }

pack() {
  local folder=$1 app=${2:-} version build commit tag files
  mkdir -p "$folder"
  folder=$(cd "$folder" && pwd)
  work=$(mktemp -d "$folder/.pack.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  [ -n "$app" ] || app=$("$root/app/build.sh" --for-any-mac "$work")
  info() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }
  version=$(info CFBundleShortVersionString) build=$(info CFBundleVersion) commit=$(info BMACommit)
  # Whoever gets the app has to be able to find its source.
  [[ $commit =~ ^[0-9a-f]{40}$ ]] || die "There are changes that aren't committed."
  [[ $build =~ ^[0-9]{8}\.[0-9]{6}$ ]] || die "The app doesn't say when it was made."
  tag=v$version-$build
  files=$work/$tag
  mkdir "$files"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$files/BrokeMyArm.zip"
  sed "s|^releases=.*|releases=\${BMA_SOURCE:-$(info BMASource)}|" "$root/app/install.sh" > "$files/install.sh"

  local plist=$work/update.plist
  plutil -create xml1 "$plist"
  add() { plutil -insert "$1" "$2" "$3" "$plist"; }
  add format -integer 1
  add version -string "$version"
  add build -string "$build"
  add commit -string "$commit"
  add tag -string "$tag"
  add macos -string "$(info LSMinimumSystemVersion)"
  add size -integer "$(stat -f %z "$files/BrokeMyArm.zip")"
  add sha256 -string "$(shasum -a 256 "$files/BrokeMyArm.zip" | cut -d ' ' -f 1)"
  add whatsNew -string "$(cat "$app/Contents/Resources/WhatsNew.md")"
  plutil -convert json -r -o "$files/update.json" "$plist"

  mkdir -p "$folder/download" "$folder/latest"
  rm -rf "$folder/download/${tag:?}"
  mv "$files" "$folder/download/"
  ln -sfn "../download/$tag" "$folder/latest/download"
  echo "$folder/download/$tag"
}

# The number of the newest version that is published, which is the time of its commit.
newest() {
  gh release list --exclude-drafts --limit 100 --json tagName --jq '.[].tagName | select(test("^v[0-9.]+-[0-9]{8}\\.[0-9]{6}$")) | split("-")[1]' | sort | tail -1
}

# The files are those under `paths` in app.yml.
waiting() {
  local changed newest
  changed=$(TZ=UTC0 git -C "$root" log -1 --date=format-local:%Y%m%d.%H%M%S --format=%cd -- .github/workflows/app.yml LICENSE \
    app core recipes tools/fetch-prebuilt-engine.sh tools/sandbox ':!*.md' ':!app/Tests' ':!core/Tests')
  newest=$(newest)
  if [[ $changed > $newest ]]; then echo yes; else echo no; fi
}

# This one and `waiting` work on Linux too, so they can run apart from what builds the app.
send() {
  local files=$1/latest/download tag commit version newest
  field() { jq -er ".$1" "$files/update.json"; }
  tag=$(field tag) commit=$(field commit) version=$(field version)
  # Never back to an older version, such as when an old run on GitHub is started again.
  newest=$(newest)
  if [[ -n $newest && ! ${tag#*-} > $newest ]]; then
    echo "Nothing to do: a version from $newest is published already, and this one is from ${tag#*-}."
    return
  fi
  {
    field whatsNew | awk -v version="$version" '/^## / { shown = ($2 == version) } shown && /^- /'
    echo
    echo "BrokeMyArm offers this version by itself. To install it on another Mac, see [First steps]($(gh repo view --json url --jq .url)#first-steps)."
    echo
    echo "Its source is commit $commit."
  } | gh release create "$tag" "$files"/{BrokeMyArm.zip,update.json,install.sh} --target "$commit" --title "BrokeMyArm $version (${tag#*-})" --notes-file - --latest
}

case "${1:-} $#" in
  "pack 2" | "pack 3") pack "${@:2}" ;;
  "send 2") send "$2" ;;
  "waiting 1") waiting ;;
  *) die "Usage: app/publish.sh pack FOLDER [APP], app/publish.sh send FOLDER, or app/publish.sh waiting" ;;
esac
