#!/bin/zsh
# Renders the light and dark Liquid Glass icon (Resources/AppIcon.icon) to Docs/ for the README.
cd "${0:A:h}/.." && source Tools/env.sh >/dev/null
ICTOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
for rendition in Default Dark; do
  "$ICTOOL" Resources/AppIcon.icon --export-image --platform macOS --rendition $rendition \
    --width 512 --height 512 --scale 1 --output-file "Docs/icon-${rendition:l}.png" >/dev/null
done
echo "Docs/icon-default.png  Docs/icon-dark.png"
