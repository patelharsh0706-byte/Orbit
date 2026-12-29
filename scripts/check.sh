#!/bin/zsh
# Builds Orbit and runs its tests: the same check GitHub runs on every pull request.
#   scripts/check.sh
# Needs no signing certificate. The tests never launch Orbit or move your windows.
set -uo pipefail
root=${0:A:h:h}
out="$root/build/check"
mkdir -p "$out"

xcodebuild test -project "$root/Orbit.xcodeproj" -scheme Orbit -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$out/DerivedData" \
  CODE_SIGNING_ALLOWED=NO > "$out/check.log" 2>&1
result=$?

grep -E "error:|Executed [0-9]+ test" "$out/check.log" | sort -u
if [[ $result -eq 0 ]]; then echo "PASSED"; else
  echo "FAILED. Full log: $out/check.log"
  tail -15 "$out/check.log"
fi
exit $result
