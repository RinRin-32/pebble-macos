#!/bin/bash
# Builds dist/pebble.app. Does not install or start it.
#
#   scripts/bundle.sh                               ad hoc signature
#   PEBBLE_SIGN_IDENTITY="Apple Development: …" scripts/bundle.sh
#
# macOS ties Screen Recording and Accessibility to the signature. With an ad hoc
# one they have to be granted again after every build.
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${PEBBLE_CONFIGURATION:-release}"
identity="${PEBBLE_SIGN_IDENTITY:--}"
app="dist/pebble.app"

swift build -c "$configuration" --product PebbleApp -Xswiftc -warnings-as-errors
bin="$(swift build -c "$configuration" --product PebbleApp -Xswiftc -warnings-as-errors --show-bin-path)"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# `swift build` writes down the oldest macOS as the one the app was made with, and
# macOS then shows it in the look of that time.
xcrun vtool -set-build-version macos 14.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace \
    -output "$app/Contents/MacOS/pebble" "$bin/PebbleApp"
cp scripts/Info.plist "$app/Contents/Info.plist"
# The libraries inside want their licences to come along.
for file in swift-markdown/LICENSE.txt swift-markdown/NOTICE.txt swift-cmark/COPYING; do
    cp ".build/checkouts/$file" "$app/Contents/Resources/${file/\//-}"
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swift scripts/icon.swift "$work/AppIcon.iconset"
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$work/AppIcon.iconset"

# The accent colour, for what the system draws itself. actool may fail quietly.
xcrun actool scripts/Assets.xcassets --compile "$app/Contents/Resources" --platform macosx \
    --minimum-deployment-target 14.0 --accent-color AccentColor \
    --output-partial-info-plist "$work/accent.plist" >"$work/actool.log" || cat "$work/actool.log"
test -f "$app/Contents/Resources/Assets.car"

timestamp=--timestamp
[ "$identity" = "-" ] && timestamp=--timestamp=none
codesign --force --options runtime "$timestamp" --entitlements scripts/entitlements.plist --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "Built $app"
