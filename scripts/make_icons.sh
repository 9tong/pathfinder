#!/bin/bash
# 重新生成全部图标：
# 1. AppIcon.icon 的图层由 draw_icon.swift 矢量绘制。icon.json 按外观显示不同图层：
#    浅色外观是白天（阳光、蓝天），深色外观是夜晚（星空），透明与着色样式用夜晚版（图形更清晰）
# 2. 运行时 Dock 图标（应用外观设为“浅色”或“深色”时使用）
set -euo pipefail
cd "$(dirname "$0")/.."

ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
ICON=Pathfinder/Resources/AppIcon.icon
ASSETS=Pathfinder/Resources/Assets.xcassets
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

swift scripts/draw_icon.swift "$ICON/Assets"

for rendition in Default Dark; do
  "$ICTOOL" "$ICON" --export-image --output-file "$TMP/$rendition.png" \
    --platform macOS --rendition "$rendition" --width 824 --height 824 --scale 1 > /dev/null
done
swift scripts/pad_icon.swift "$TMP/Default.png" "$ASSETS/AppIconLight.imageset/icon.png"
swift scripts/pad_icon.swift "$TMP/Dark.png" "$ASSETS/AppIconDark.imageset/icon.png"
