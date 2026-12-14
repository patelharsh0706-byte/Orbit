#!/bin/zsh
# Makes a release of Orbit that existing copies can update to through Sparkle:
#   1. scripts/make-dmg.sh builds it with Developer ID, packs the dmg, notarizes and staples it.
#   2. The dmg is copied into the website's public/orbit/updates/.
#   3. Sparkle's generate_appcast signs it with the update key from your login Keychain and
#      writes public/orbit/appcast.xml, the feed every copy of Orbit reads.
# Then commit and deploy the website; copies of Orbit find the new build on their next check.
#
#   scripts/release.sh <build number> [version]
#   scripts/release.sh 2            # build 2, version from the project (0.1)
#   scripts/release.sh 3 0.2        # build 3, version 0.2
#
# The build number must go up every release: Sparkle compares build numbers, not versions.
# SITE points at the website's public folder (default: ../easycontrol_site/public).
# FEED_URL and DOWNLOAD_PREFIX point a test build at a local copy of the site, e.g.
#   NOTARIZE=0 FEED_URL=http://localhost:3210/orbit/appcast.xml \
#   DOWNLOAD_PREFIX=http://localhost:3210/orbit/updates/ scripts/release.sh 2
#
# The update key was made once with Sparkle's generate_keys --account orbit. Back it up:
# without it, copies of Orbit already out there can never update again.
set -euo pipefail

if [[ $# -lt 1 || ! $1 =~ ^[0-9]+$ ]]; then
  echo "Usage: scripts/release.sh <build number> [version]" >&2
  exit 1
fi
root=${0:A:h:h}
site=${SITE:-$root/../easycontrol_site/public}
updates="$site/orbit/updates"
prefix=${DOWNLOAD_PREFIX:-https://buildmacapps.com/orbit/updates/}
sparkle_bin="$root/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin"

[[ -d $site ]] || { echo "Website folder not found: $site (set SITE)" >&2; exit 1; }

dmg=$(BUILD_NUMBER=$1 VERSION=${2:-} "$root/scripts/make-dmg.sh" | tail -1)
mkdir -p "$updates"
cp "$dmg" "$updates/"

# --account orbit: the key generate_keys stored under that name. No delta updates: each
# release is one full dmg, which keeps the folder simple.
"$sparkle_bin/generate_appcast" --account orbit --maximum-deltas 0 \
  --download-url-prefix "$prefix" -o "$site/orbit/appcast.xml" "$updates"

echo "Released ${dmg:t}"
echo "Feed: $site/orbit/appcast.xml"
