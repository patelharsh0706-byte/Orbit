#!/bin/zsh
# Builds Orbit (Release) and packs it into build/Orbit-<version>.dmg.
# Opening the dmg shows Orbit.app, an arrow, and an Applications shortcut: drag one onto the other.
#
# Signing uses whatever the project is set to (today: Apple Development). Until the app is
# signed with a Developer ID and notarized, people who download it see a Gatekeeper warning.
set -euo pipefail

root=${0:A:h:h}
build="$root/build"
assets="$build/dmg-assets"
venv="$build/.venv"

cd "$root"
# "Any Mac" builds one app for both Apple silicon and Intel.
xcodebuild -project Orbit.xcodeproj -scheme Orbit -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath "$build/DerivedData" build -quiet

app="$build/DerivedData/Build/Products/Release/Orbit.app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
dmg="$build/Orbit-$version.dmg"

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

echo "$dmg"
