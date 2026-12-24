#!/bin/bash
# Prints what to sign BrokeMyArm with: the certificate's SHA-1, a tab, and its keychain
# file. Makes both the first time.
#
# macOS remembers permissions, such as for an external disk, for whoever signed the app.
# Without a certificate that's this one build, so it would ask again after each update.
# This certificate is only for that. It's made on this Mac and nobody else trusts it.
#
# Whoever can read the keychain file can sign a program that macOS takes for BrokeMyArm.
# So it's in a folder that only the user can open, and that no sandboxed program can read
# (tools/sandbox/test-signing-key.sh checks that). Its password protects nothing: it only
# has to be there, so that macOS never asks for one. The login keychain and the list of
# keychains that programs search stay as they are.
#
# BMA_SIGNING is the folder. If it's lost, the next build makes a new certificate, and
# macOS asks for the permissions once more.
set -euo pipefail
folder=${BMA_SIGNING:-$HOME/Library/Application Support/BrokeMyArm Signing}
keychain=$folder/signing.keychain-db
password=brokemyarm
name="BrokeMyArm on this Mac"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

identity() { security find-identity -p codesigning "$keychain" 2>/dev/null | awk '$2 ~ /^[0-9A-F]{40}$/ { print $2; exit }'; }

if [ ! -f "$keychain" ]; then
  mkdir -p "$(dirname "$folder")"
  # Made elsewhere and then moved, so that two builds at once don't get half of one.
  work=$(mktemp -d "$(dirname "$folder")/.brokemyarm-signing.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  cat > "$work/request" <<REQUEST
[req]
distinguished_name = name
prompt = no
x509_extensions = extensions
[name]
CN = $name
[extensions]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
REQUEST
  made="$work/new/signing.keychain-db"
  # The last command keeps macOS from asking a person whether codesign may use the key.
  # And "&&", because "set -e" doesn't count in here.
  {
    openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$work/request" -keyout "$work/key" -out "$work/certificate" &&
      openssl pkcs12 -export -inkey "$work/key" -in "$work/certificate" -out "$work/both" -passout "pass:$password" &&
      mkdir "$work/new" &&
      security create-keychain -p "$password" "$made" &&
      security set-keychain-settings "$made" &&
      security import "$work/both" -k "$made" -f pkcs12 -P "$password" -T /usr/bin/codesign &&
      security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$made"
  } > "$work/log" 2>&1 || { echo "The certificate to sign with couldn't be made: $(tail -1 "$work/log")" >&2; exit 1; }
  # If another build was faster, that one counts.
  mkdir -p "$folder"
  ln "$made" "$keychain" 2>/dev/null || [ -f "$keychain" ]
fi
chmod 700 "$folder"
chmod 600 "$keychain"
# It's locked after the Mac was restarted.
security unlock-keychain -p "$password" "$keychain" || { echo "The keychain $keychain can't be opened. Delete it to get a new one." >&2; exit 1; }
hash=$(identity)
[ -n "$hash" ] || { echo "There is no certificate in $keychain. Delete it to get a new one." >&2; exit 1; }
printf '%s\t%s\n' "$hash" "$keychain"
