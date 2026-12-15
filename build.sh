#!/bin/zsh
# Debug build.
cd "${0:A:h}" && source Tools/env.sh
xcodebuild -project Mixer.xcodeproj -scheme Mixer -configuration ${CONFIG:-Debug} \
  -derivedDataPath "${DERIVED:-build.noindex/DerivedData}" -allowProvisioningUpdates "${SIGNING[@]}" build 2>&1
