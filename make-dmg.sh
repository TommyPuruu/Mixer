#!/bin/zsh
# Release build + DMG with an "Applicazioni" shortcut, saved next to the project folder.
set -e
cd "${0:A:h}" && source Tools/env.sh
xcodebuild -project Mixer.xcodeproj -scheme Mixer -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath build.noindex/Release -allowProvisioningUpdates "${SIGNING[@]}" build | grep -E "error:|^\*\* BUILD" || true
APP=build.noindex/Release/Build/Products/Release/Mixer.app
codesign --verify --deep --strict "$APP"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applicazioni"
OUT="${0:A:h:h}/Mixer.dmg"
rm -f "$OUT"
hdiutil create -volname Mixer -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null 2>&1
rm -rf "$STAGE"
echo "DMG: $OUT"
