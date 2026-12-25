#!/bin/bash
# Installs BrokeMyArm on this Mac, without a password or developer tools:
#
#   curl -fsSL https://github.com/Radikahn/brokeMyArm/releases/latest/download/install.sh | bash
#
# It downloads the newest version, checks it, puts it into Applications and opens it. From
# then on, the app offers new versions by itself.
#
# BMA_SOURCE gets it from elsewhere, such as file:///FOLDER from app/publish.sh. BMA_APP is
# where to put the app instead; it isn't opened then.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
# app/publish.sh writes the address of its own repo here.
releases=${BMA_SOURCE:-https://github.com/Radikahn/brokeMyArm/releases}

die() { echo "$*" >&2; exit 1; }

main() {
  local app version macos zip new
  [ "$(uname -s)" = Darwin ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] || die "BrokeMyArm needs a Mac with Apple silicon."
  [ "$(id -u)" != 0 ] || die "Run this without sudo. BrokeMyArm belongs to your own account."
  # Only an administrator can change /Applications. The app has to be able to replace itself.
  app=/Applications/BrokeMyArm.app
  [ -w /Applications ] || app=$HOME/Applications/BrokeMyArm.app
  app=${BMA_APP:-$app}
  if [ -e "$app" ]; then
    echo "BrokeMyArm is installed already, in $(dirname "$app")."
    echo "To get a new version, open it and choose Check for Updates… in the BrokeMyArm menu."
    echo "If it doesn't open, move it to the Trash and run this again. Your games are kept elsewhere."
    exit 1
  fi

  work=$(mktemp -d "${TMPDIR:-/tmp}/brokemyarm.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  get() { curl -fL --proto '=https,file' --proto-redir '=https' --retry 3 --connect-timeout 20 -o "$2" "$releases/$1" "${@:3}"; }
  field() { plutil -extract "$1" raw "$work/update.json"; }
  get latest/download/update.json "$work/update.json" -sS || die "The newest version can't be found. Check the internet connection and try again."
  version=$(field version) macos=$(field macos) zip=$work/BrokeMyArm.zip
  [ "$(printf '%s\n' "$macos" "$(sw_vers -productVersion)" | sort -V | head -1)" = "$macos" ] || die "BrokeMyArm $version needs macOS $macos or later."

  echo "Downloading BrokeMyArm $version"
  get "download/$(field tag)/BrokeMyArm.zip" "$zip" -# || die "The download stopped. Try again."
  [ "$(shasum -a 256 "$zip" | cut -d ' ' -f 1)" = "$(field sha256)" ] || die "What was downloaded isn't what it should be, so nothing was installed. Try again, or try another network."
  ditto -x -k "$zip" "$work"
  new=$work/BrokeMyArm.app
  # With this Mac's own certificate, macOS remembers what the person allows BrokeMyArm to
  # do, also after an update. Without one it works too.
  if ! "$new/Contents/Resources/sign.sh" "$new" > "$work/log" 2>&1; then
    echo "macOS will ask for permissions again after each update, because BrokeMyArm couldn't be signed for this Mac: $(tail -1 "$work/log")"
    rm -rf "$new"
    ditto -x -k "$zip" "$work"
  fi
  codesign --verify --strict "$new" || die "Something is wrong with this version, so nothing was installed."
  mkdir -p "$(dirname "$app")"
  mv "$new" "$app"
  echo "BrokeMyArm $version is in $(dirname "$app")."

  if ! arch -x86_64 /usr/bin/true 2>/dev/null; then
    echo
    echo "Windows programs also need Rosetta, a part of macOS that this Mac doesn't have yet."
    # This script comes from standard input, so the person's answer has to come from the terminal.
    { [ -z "${BMA_APP:-}" ] && { : < /dev/tty; } 2>/dev/null && softwareupdate --install-rosetta < /dev/tty; } \
      || echo "To install it, run: softwareupdate --install-rosetta"
  fi
  [ -n "${BMA_APP:-}" ] || open "$app"
}

# The last line, so that nothing happens if only a part of this arrives.
main
