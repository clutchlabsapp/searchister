#!/usr/bin/env bash
# Puts the Developer ID certificate in a keychain of its own on GitHub's Mac,
# and prints the fingerprint that mac-release.sh signs with:
#
#   MAC_CERT_P12=… MAC_CERT_PASSWORD=… .github/scripts/mac-certificate.sh
#
# MAC_CERT_P12 is the .p12 file as text, from `base64 -i cert.p12`. The Mac is
# thrown away after the build, and the keychain with it.
set -euo pipefail
stop() { echo "::error::$1" >&2; exit 1; }
[ -n "${MAC_CERT_P12:-}" ] || stop "The secret MAC_CERT_P12 isn't set, so the Mac app can't be signed"
[ -n "${MAC_CERT_PASSWORD:-}" ] || stop "The secret MAC_CERT_PASSWORD isn't set, so the Mac app can't be signed"

folder="$(mktemp -d)"
trap 'rm -rf "$folder"' EXIT
keychain="$RUNNER_TEMP/signing.keychain-db"
password="$(openssl rand -hex 24)"
base64 --decode <<< "$MAC_CERT_P12" > "$folder/cert.p12" || stop "MAC_CERT_P12 isn't base64 text. Make it with: base64 -i cert.p12"

security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$folder/cert.p12" -k "$keychain" -f pkcs12 -P "$MAC_CERT_PASSWORD" -T /usr/bin/codesign >&2 ||
  stop "The certificate didn't open. Check that MAC_CERT_PASSWORD is the password the .p12 was exported with"
# Lets codesign use the key without a window asking first.
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain" login.keychain-db

found="$(security find-identity -v -p codesigning "$keychain")"
identity="$(awk '/"Developer ID Application: / { print $2; exit }' <<< "$found")"
[ -n "$identity" ] || stop "The .p12 holds no usable “Developer ID Application” certificate with its key"
echo "$identity"
