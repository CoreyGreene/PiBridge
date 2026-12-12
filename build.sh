#!/bin/bash
# Builds PiBridge.app into build/. With "install", also copies it to /Applications.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
# The icon is an Icon Composer file with the same colors in Light and Dark icon styles.
[[ -f Resources/AppIcon.icon/Assets/arrows.png ]] || swift tools/make-glyph.swift
mkdir -p build/icon
xcrun actool Resources/AppIcon.icon --compile build/icon --app-icon AppIcon --platform macosx \
  --target-device mac --minimum-deployment-target 14.0 \
  --output-partial-info-plist build/icon/partial.plist >/dev/null

rm -rf build/PiBridge.app
mkdir -p build/PiBridge.app/Contents/MacOS build/PiBridge.app/Contents/Resources
cp .build/release/PiBridge build/PiBridge.app/Contents/MacOS/
cp Resources/Info.plist build/PiBridge.app/Contents/
cp build/icon/AppIcon.icns build/icon/Assets.car build/PiBridge.app/Contents/Resources/
codesign --force --sign - build/PiBridge.app
echo "Built build/PiBridge.app"

if [[ ${1:-} == install ]]; then
  osascript -e 'quit app "PiBridge"' 2>/dev/null || true
  rm -rf /Applications/PiBridge.app
  cp -R build/PiBridge.app /Applications/
  echo "Installed /Applications/PiBridge.app"
fi
