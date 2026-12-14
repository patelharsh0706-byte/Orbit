#!/bin/zsh
# Builds Orbit (Release) and packs it into build/Orbit-<version>.dmg, ready to hand out.
# Opening the dmg shows Orbit.app, an arrow, and an Applications shortcut: drag one onto the other.
#
# The app is signed with Developer ID and the hardened runtime, then the dmg is signed,
# notarized by Apple and stapled, so it opens without a Gatekeeper warning.
#
# Needs your team in Config/Signing.local.xcconfig (git ignores it; see Config/Signing.xcconfig)
# and a notarytool keychain profile, made once with
#   xcrun notarytool store-credentials orbit-notary
# NOTARY_PROFILE picks another profile; NOTARIZE=0 skips notarizing for a quick local dmg.
# BUILD_NUMBER, VERSION and FEED_URL override the project's build number, version and update
# feed for this build (scripts/release.sh sets them).
set -euo pipefail

root=${0:A:h:h}
build="$root/build"
assets="$build/dmg-assets"
venv="$build/.venv"
identity="Developer ID Application"
profile=${NOTARY_PROFILE:-orbit-notary}

cd "$root"
if [[ ! -f Config/Signing.local.xcconfig ]]; then
  echo "Missing Config/Signing.local.xcconfig: the Developer ID build needs your team ID." >&2
  echo "Copy Config/Signing.local.example.xcconfig to it and fill it in." >&2
  exit 1
fi
# "Any Mac" builds one app for both Apple silicon and Intel. The signing settings here override
# the project's (Apple Development, for running from Xcode) for this build only.
xcodebuild -project Orbit.xcodeproj -scheme Orbit -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath "$build/DerivedData" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGN_ENTITLEMENTS="$root/scripts/Orbit-DevID.entitlements" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp \
  ${BUILD_NUMBER:+CURRENT_PROJECT_VERSION=$BUILD_NUMBER} ${VERSION:+MARKETING_VERSION=$VERSION} \
  ${FEED_URL:+ORBIT_FEED_URL=$FEED_URL} \
  build -quiet

app="$build/DerivedData/Build/Products/Release/Orbit.app"

# Sparkle's helpers (installer, downloader, Autoupdate, Updater.app) arrive signed by Sparkle, and
# Xcode doesn't re-sign them. Notarization needs every binary signed with our Developer ID, the
# hardened runtime and a timestamp, so re-sign them inside-out, then the framework, then the app.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
if [[ -d $sparkle ]]; then
  sign() { codesign --force --sign "$identity" --options runtime --timestamp "$@"; }
  sign "$sparkle/Versions/B/XPCServices/Installer.xpc"
  sign --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
  sign "$sparkle/Versions/B/Autoupdate"
  sign "$sparkle/Versions/B/Updater.app"
  sign "$sparkle"
  sign --entitlements "$root/scripts/Orbit-DevID.entitlements" "$app"
fi
codesign --verify --strict --deep "$app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
build_number=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$app/Contents/Info.plist")
dmg="$build/Orbit-v$version-$build_number.dmg"

# Window background, sharp on Retina: 1x and 2x combined into one tiff.
mkdir -p "$assets"
swift scripts/dmg-background.swift "$assets/bg.png" 1
swift scripts/dmg-background.swift "$assets/bg@2x.png" 2
tiffutil -cathidpicheck "$assets/bg.png" "$assets/bg@2x.png" -out "$assets/bg.tiff" 2>/dev/null

# dmgbuild writes the Finder window layout without opening Finder.
if [[ ! -x "$venv/bin/dmgbuild" ]]; then
  python3 -m venv "$venv"
  "$venv/bin/pip" install --quiet dmgbuild
fi

rm -f "$dmg"
"$venv/bin/dmgbuild" -s scripts/dmg-settings.py -D app="$app" -D background="$assets/bg.tiff" "Orbit" "$dmg" >/dev/null
codesign --sign "$identity" --timestamp "$dmg"

if [[ ${NOTARIZE:-1} != 0 ]]; then
  # Notarizing the dmg covers the app inside it. --wait blocks until Apple answers (usually minutes).
  result=$(xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait --output-format json)
  submission=$(plutil -extract id raw - <<< "$result")
  notary_status=$(plutil -extract status raw - <<< "$result")
  if [[ $notary_status != Accepted ]]; then
    echo "Notarization $notary_status. Apple's log:" >&2
    xcrun notarytool log "$submission" --keychain-profile "$profile" >&2
    exit 1
  fi
  xcrun stapler staple -q "$dmg"
  spctl --assess --type open --context context:primary-signature "$dmg"
fi

echo "$dmg"
