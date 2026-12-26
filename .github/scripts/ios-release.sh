#!/usr/bin/env bash
# Builds, signs and uploads the iPhone and iPad app to App Store Connect, where it appears in
# TestFlight. Runs on a Mac, from the repository root:
#
#   .github/scripts/ios-release.sh 0.1.0 42
#
# The first number is the version people see, the second the build number, which Apple needs to
# be higher on every upload. Needs in the environment: IOS_CERT_P12, IOS_CERT_PASSWORD,
# IOS_APP_PROFILE, IOS_SHARE_PROFILE, IOS_SPOTLIGHT_PROFILE, ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8
# and APPLE_TEAM_ID. See release.yml.
#
# Signing uses a certificate and profiles kept in secrets rather than letting Xcode make its own:
# on a fresh Mac each run, Xcode makes a new certificate every time, and the builds after the
# first then fail for want of its private key.
set -euo pipefail
stop() { echo "::error::$1" >&2; exit 1; }
for name in IOS_CERT_P12 IOS_CERT_PASSWORD IOS_APP_PROFILE IOS_SHARE_PROFILE IOS_SPOTLIGHT_PROFILE \
  ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_P8 APPLE_TEAM_ID; do
  [ -n "${!name:-}" ] || stop "The secret $name isn't set, so the iPhone app can't be uploaded"
done

version="$1"
build_number="$2"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
read_plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1"; }

# The certificate, in a keychain of its own. The Mac is thrown away after the build.
keychain="$RUNNER_TEMP/ios-signing.keychain-db"
password="$(openssl rand -hex 24)"
base64 --decode <<< "$IOS_CERT_P12" > "$work/cert.p12" || stop "IOS_CERT_P12 isn't base64 text. Make it with: base64 -i cert.p12"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/cert.p12" -k "$keychain" -f pkcs12 -P "$IOS_CERT_PASSWORD" -T /usr/bin/codesign >&2 ||
  stop "The certificate didn't open. Check that IOS_CERT_PASSWORD is the password the .p12 was exported with"
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain" login.keychain-db
security find-identity -v -p codesigning "$keychain" | grep -q '"Apple Distribution: ' ||
  stop "IOS_CERT_P12 holds no usable “Apple Distribution” certificate with its key"

# The profiles, where Xcode looks for them. Each target is told its profile by ID below.
settings=()
profiles=""
add_profile() {
  local secret="$1" bundle_id="$2" file uuid allowed
  file="$work/$secret.mobileprovision"
  base64 --decode <<< "${!secret}" > "$file" || stop "$secret isn't base64 text. Make it with: base64 -i file.mobileprovision"
  security cms -D -i "$file" > "$work/profile.plist" || stop "$secret isn't a provisioning profile"
  allowed="$(read_plist "$work/profile.plist" Entitlements:application-identifier)" ||
    stop "$secret isn't an iOS provisioning profile"
  [ "$allowed" = "$APPLE_TEAM_ID.$bundle_id" ] || stop "$secret is for $allowed, but it has to be for $APPLE_TEAM_ID.$bundle_id"
  ! read_plist "$work/profile.plist" ProvisionedDevices > /dev/null 2>&1 ||
    stop "$secret is a development or ad hoc profile. It has to be an App Store one"
  uuid="$(read_plist "$work/profile.plist" UUID)"
  for folder in "$HOME/Library/MobileDevice/Provisioning Profiles" \
    "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
    mkdir -p "$folder"
    cp "$file" "$folder/$uuid.mobileprovision"
  done
  # PROFILE_app_clutchlabs_nogkeep and so on, picked per target from its bundle ID below.
  settings+=("PROFILE_${bundle_id//./_}=$uuid")
  profiles+="<key>$bundle_id</key><string>$uuid</string>"
}
add_profile IOS_APP_PROFILE app.clutchlabs.nogkeep
add_profile IOS_SHARE_PROFILE app.clutchlabs.nogkeep.share
add_profile IOS_SPOTLIGHT_PROFILE app.clutchlabs.nogkeep.spotlight

key="$work/AuthKey_$ASC_KEY_ID.p8"
printf '%s\n' "$ASC_KEY_P8" > "$key"
grep -q 'BEGIN PRIVATE KEY' "$key" || stop "ASC_KEY_P8 isn't the text of the .p8 file"
auth=(-authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

xcodebuild archive -project NogKeep.xcodeproj -scheme NogKeep -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$work/NogKeep.xcarchive" \
  MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build_number" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" DEVELOPMENT_TEAM="$APPLE_TEAM_ID" \
  OTHER_CODE_SIGN_FLAGS="--keychain $keychain" \
  'PROVISIONING_PROFILE_SPECIFIER=$(PROFILE_$(PRODUCT_BUNDLE_IDENTIFIER:identifier))' \
  "${settings[@]}"

cat > "$work/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$APPLE_TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>provisioningProfiles</key><dict>$profiles</dict>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST

xcodebuild -exportArchive -archivePath "$work/NogKeep.xcarchive" \
  -exportOptionsPlist "$work/export.plist" -exportPath "$work/export" "${auth[@]}"
echo "Uploaded $version ($build_number). It appears in TestFlight once Apple has processed it."
