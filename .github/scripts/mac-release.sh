#!/usr/bin/env bash
# Signs a built NogKeep.app, has Apple check ("notarize") it, and packs the .dmg people install
# from. Runs on a Mac, from the repository root:
#
#   .github/scripts/mac-release.sh path/to/NogKeep.app 0.1.0 dist
#
# Needs in the environment: MAC_SIGN_AS (from mac-certificate.sh), MAC_APP_PROFILE,
# MAC_SHARE_PROFILE, APPLE_ID, APPLE_APP_PASSWORD and APPLE_TEAM_ID. See release.yml.
set -euo pipefail
stop() { echo "::error::$1" >&2; exit 1; }
for name in MAC_SIGN_AS MAC_APP_PROFILE MAC_SHARE_PROFILE APPLE_ID APPLE_APP_PASSWORD APPLE_TEAM_ID; do
  [ -n "${!name:-}" ] || stop "$name isn't set, so the Mac app can't be released"
done

app="$1"
version="$2"
out="$(mkdir -p "$3" && cd "$3" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
read_plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1"; }

sign() { codesign --force --sign "$MAC_SIGN_AS" --options runtime --timestamp "$@"; }

# Puts a provisioning profile inside a bundle: add_profile BUNDLE SECRET_NAME
#
# The app and the share extension share a keychain group. macOS refuses to launch a program that
# claims one unless a profile from Apple inside the bundle allows it.
add_profile() {
  local bundle="$1" secret="$2" id allowed
  local file="$bundle/Contents/embedded.provisionprofile"
  id="$APPLE_TEAM_ID.$(read_plist "$bundle/Contents/Info.plist" CFBundleIdentifier)"
  base64 --decode <<< "${!secret}" > "$file" || stop "$secret isn't base64 text. Make it with: base64 -i file.provisionprofile"
  security cms -D -i "$file" > "$work/profile.plist" || stop "$secret isn't a provisioning profile"
  allowed="$(read_plist "$work/profile.plist" Entitlements:com.apple.application-identifier)" ||
    stop "$secret isn't a Mac provisioning profile"
  [ "$allowed" = "$id" ] || stop "$secret is for $allowed, but it has to be for $id"
  [ "$(read_plist "$work/profile.plist" ProvisionsAllDevices 2>/dev/null)" = true ] ||
    stop "$secret isn't a Developer ID profile, so the app would open only on registered Macs"
}

# Signs a bundle with its own entitlements: sign_bundle BUNDLE ENTITLEMENTS
#
# Xcode normally fills in the $(…) names in those files. This build was unsigned, so it's done
# here, from the values Xcode already wrote into the bundle's Info.plist.
sign_bundle() {
  local bundle="$1" info="$1/Contents/Info.plist" filled="$work/entitlements.plist" group keychain
  group="$(read_plist "$info" NogonAppGroupIdentifier)"
  keychain="$(read_plist "$info" NogonKeychainAccessGroup 2>/dev/null || true)"
  case "$group" in
    "$APPLE_TEAM_ID".*) ;;
    *) stop "The App Group $group doesn't start with APPLE_TEAM_ID" ;;
  esac
  sed -e "s/\$(NOGON_APP_GROUP)/$group/" -e "s/\$(NOGON_KEYCHAIN_GROUP)/$keychain/" "$2" > "$filled"
  # Rewritten without its comments, which macOS can refuse.
  plutil -convert xml1 "$filled"
  ! grep -qF '$(' "$filled" || stop "$2 has a name this script doesn't fill in"
  if [ -f "$bundle/Contents/embedded.provisionprofile" ]; then
    /usr/libexec/PlistBuddy \
      -c "Add :com.apple.application-identifier string $APPLE_TEAM_ID.$(read_plist "$info" CFBundleIdentifier)" \
      -c "Add :com.apple.developer.team-identifier string $APPLE_TEAM_ID" "$filled"
  fi
  sign --entitlements "$filled" "$bundle"
}

# Sends a file to Apple, waits for the answer, and attaches Apple's ticket to $2, so a Mac can
# check it with no internet.
notarize() {
  local answer id
  local account=(--apple-id "$APPLE_ID" --password "$APPLE_APP_PASSWORD" --team-id "$APPLE_TEAM_ID")
  answer="$(xcrun notarytool submit "$1" --wait --timeout 45m --output-format json "${account[@]}")" || true
  if ! grep -q '"status" *: *"Accepted"' <<< "$answer"; then
    echo "::error::Apple didn't accept $(basename "$1"): $answer" >&2
    id="$(sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' <<< "$answer" | head -1)"
    [ -z "$id" ] || xcrun notarytool log "$id" "${account[@]}" >&2 || true
    exit 1
  fi
  xcrun stapler staple "$2"
}

# What's inside first: signing the app seals its contents.
share="$app/Contents/PlugIns/ShareExtension.appex"
spotlight="$app/Contents/PlugIns/SpotlightIndexExtension.appex"
[ -d "$share" ] && [ -d "$spotlight" ] || stop "The app is missing one of its extensions"
[ ! -d "$app/Contents/Frameworks" ] || stop "The app now contains frameworks, which this script doesn't sign yet"
add_profile "$share" MAC_SHARE_PROFILE
add_profile "$app" MAC_APP_PROFILE
sign_bundle "$share" Config/ShareExtension-macOS.entitlements
sign_bundle "$spotlight" Config/SpotlightIndexExtension-macOS.entitlements
sign_bundle "$app" Config/NogKeep-macOS.entitlements
codesign --verify --deep --strict --verbose=2 "$app"

ditto -c -k --keepParent "$app" "$work/to-check.zip"
notarize "$work/to-check.zip" "$app"

# The disk image: the app next to a shortcut to Applications to drag it onto.
dmg="$out/NogKeep-$version-mac.dmg"
mkdir "$work/dmg"
ditto "$app" "$work/dmg/NogKeep.app"
ln -s /Applications "$work/dmg/Applications"
hdiutil create -volname NogKeep -srcfolder "$work/dmg" -ov -format UDZO "$dmg"
codesign --force --sign "$MAC_SIGN_AS" --timestamp "$dmg"
notarize "$dmg" "$dmg"

# The same question a Mac asks when someone opens the download.
spctl --assess --type execute --verbose=2 "$app"
