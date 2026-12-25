#!/bin/bash
# Proves that a sandboxed program can't read the key that app/build.sh signs BrokeMyArm
# with, and can't sign with it either. Whoever has it can make a program that macOS
# takes for BrokeMyArm, with all its permissions.
#
#   tests/signing-key-test.sh
#
# Makes a key of its own in a scratch folder. A small Mac program stands in for Wine, so
# this needs no engine and opens no window. Outside the sandbox it has to succeed, which
# shows that it really tries.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
cache=${BMA_CACHE:-$HOME/Library/Caches/brokemyarm}
mkdir -p "$cache"
work=$(cd "$(mktemp -d "$cache/signing-key-test.XXXXXX")" && pwd -P)
trap 'rm -rf "${work:?}"' EXIT

export BMA_SIGNING="$work/files/signing"
mkdir -p "$work/files" "$work/engine/bin"
IFS=$'\t' read -r _ keychain < <("$root/app/signing-identity.sh")

cat > "$work/try.c" <<'C'
#include <Security/Security.h>
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
// Arguments: the folder, and the keychain file in it.
int main(int count, char **arguments) {
    if (count < 3) return 64;
    char byte;
    int file = open(arguments[2], O_RDONLY);
    int can_read = file >= 0 && read(file, &byte, 1) == 1;
    int can_change = open(arguments[2], O_WRONLY) >= 0;
    int can_list = opendir(arguments[1]) != NULL;
    int can_sign = 0;
    SecKeychainRef keychain = NULL;
    SecKeychainSetUserInteractionAllowed(false);
    if (SecKeychainOpen(arguments[2], &keychain) == 0) {
        SecKeychainUnlock(keychain, 10, "brokemyarm", true);
        const void *list[] = {keychain};
        CFArrayRef keychains = CFArrayCreate(NULL, list, 1, &kCFTypeArrayCallBacks);
        const void *keys[] = {kSecClass, kSecMatchSearchList, kSecReturnRef};
        const void *values[] = {kSecClassIdentity, keychains, kCFBooleanTrue};
        CFDictionaryRef query = CFDictionaryCreate(NULL, keys, values, 3, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFTypeRef identity = NULL;
        can_sign = SecItemCopyMatching(query, &identity) == 0 && identity != NULL;
    }
    printf("read=%d change=%d list=%d identity=%d\n", can_read, can_change, can_list, can_sign);
}
C
clang -o "$work/engine/bin/wine" "$work/try.c" -framework Security -framework CoreFoundation

fail=0
expect() { # name, expected, actual
  if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: $3"; fail=1; fi
}
sandboxed() { "$root/tools/sandbox/sandboxed-wine" --engine "$work/engine" --run-dir "$work/run" "$@" -- "$BMA_SIGNING" "$keychain" 2>"$work/errors"; }
closed='read=0 change=0 list=0 identity=0'

expect "outside the sandbox it's open" 'read=1 change=1 list=1 identity=1' "$("$work/engine/bin/wine" "$BMA_SIGNING" "$keychain")"
expect "closed in the sandbox" "$closed" "$(sandboxed)"
expect "closed with the internet" "$closed" "$(sandboxed --internet)"
expect "closed when a folder around it is opened" "$closed" "$(sandboxed --read "$work/files")"
cp "$work/engine/bin/wine" "$work/files/helper"
expect "closed for a helper in a folder around it" "$closed" "$("$root/tools/sandbox/sandboxed-helper" --udp-port 1 -- "$work/files/helper" "$BMA_SIGNING" "$keychain")"
if sandboxed --write "$work/files" > /dev/null; then echo "FAIL: a folder around it can be opened for writing"; fail=1; else echo "PASS: a folder around it can't be opened for writing"; fi
expect "only the user can open it" 'drwx------ -rw-------' "$(stat -f %Sp "$BMA_SIGNING" "$keychain" | xargs)"
exit "$fail"
