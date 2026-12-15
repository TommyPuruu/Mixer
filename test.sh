#!/bin/zsh
# Unit tests (DSP, presets, volume rules, persistence).
cd "${0:A:h}" && source Tools/env.sh
xcodebuild -project Mixer.xcodeproj -scheme Mixer -derivedDataPath build.noindex/DerivedData \
  -allowProvisioningUpdates "${SIGNING[@]}" test 2>&1
