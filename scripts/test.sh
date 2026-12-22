#!/bin/bash
# 运行单元测试。用临时的个人文件夹，不读写真实的个人文件夹里的内容。
set -euo pipefail
cd "$(dirname "$0")/.."
FAKE_HOME=$(mktemp -d)
LOG="$FAKE_HOME/test.log"
trap 'rm -rf "$FAKE_HOME"' EXIT
mkdir -p "$FAKE_HOME/home"
xcodegen generate --quiet
status=0
TEST_RUNNER_CFFIXED_USER_HOME="$FAKE_HOME/home" xcodebuild test -project Pathfinder.xcodeproj -scheme Pathfinder \
  -derivedDataPath build -destination 'platform=macOS' >"$LOG" 2>&1 || status=$?
grep -E "^/.*error:|recorded an issue|Test run with|TEST (SUCCEEDED|FAILED)" "$LOG" | sort -u || true
exit $status
