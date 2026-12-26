#!/bin/bash
# Signs a BrokeMyArm.app with the certificate of this Mac: see signing-identity.sh.
#
#   sign.sh APP
#   sign.sh --for-any-mac APP     without a certificate, for a version that others download
#
# The app has both scripts inside. A downloaded version is signed again on the Mac where
# it's installed. So macOS takes it for the one that was there before, and keeps the
# permissions that the person gave that one. Nobody has to share a key for this.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [ "$1" = --for-any-mac ]; then
  shift
  with=(--sign -)
else
  identity=$("$(dirname "$0")/signing-identity.sh")
  with=(--keychain "${identity#*$'\t'}" --sign "${identity%%$'\t'*}")
  # Before macOS 27, codesign only finds a certificate whose keychain is in the person's list
  # of keychains. All programs use that list, so it stays as it is: codesign gets a home
  # folder of its own, with a list that has only this one.
  home=$(mktemp -d "${TMPDIR:-/tmp}/brokemyarm-signing.XXXXXX")
  trap 'rm -rf "$home"' EXIT
  mkdir -p "$home/Library/Preferences"
  export HOME=$home
  security list-keychains -d user -s "${identity#*$'\t'}"
fi
app=$1

sign() { codesign --force "${with[@]}" "$@" 2>&1 | { grep -v 'replacing existing signature' >&2 || true; }; }
sign --identifier org.brokemyarm.bma "$app/Contents/MacOS/bma"
sign --identifier org.brokemyarm.bma-log "$app/Contents/MacOS/bma-log"
sign "$app"
codesign --verify --strict "$app"
