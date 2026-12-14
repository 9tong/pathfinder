#!/bin/bash
# 生成 Xcode 工程并构建 Pathfinder.app（输出到 build/Build/Products/<Config>/）
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-Debug}"
xcodegen generate --quiet
xcodebuild -project Pathfinder.xcodeproj -scheme Pathfinder -configuration "$CONFIG" \
  -derivedDataPath build -destination 'platform=macOS' build 2>&1 \
  | grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)" | grep -v "iOSSimulator\|CoreDevice" | sort -u
echo "App: $(pwd)/build/Build/Products/$CONFIG/Pathfinder.app"
