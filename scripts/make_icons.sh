#!/bin/bash
# 修改 AppIcon.icon（用 Icon Composer，或直接改 Assets 里的 SVG）后，重新生成运行时的 Dock 图标：
# 应用外观设为“浅色”或“深色”时使用，与系统外观无关
set -euo pipefail
cd "$(dirname "$0")/.."

ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
ICON=Pathfinder/Resources/AppIcon.icon
ASSETS=Pathfinder/Resources/Assets.xcassets
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

for rendition in Default Dark; do
  "$ICTOOL" "$ICON" --export-image --output-file "$TMP/$rendition.png" \
    --platform macOS --rendition "$rendition" --width 824 --height 824 --scale 1 > /dev/null
done
swift scripts/pad_icon.swift "$TMP/Default.png" "$ASSETS/AppIconLight.imageset/icon.png"
swift scripts/pad_icon.swift "$TMP/Dark.png" "$ASSETS/AppIconDark.imageset/icon.png"
