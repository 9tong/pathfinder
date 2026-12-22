#!/bin/bash
# 构建 Release 版并打包为 dist/Pathfinder-<版本>.dmg（应用 + “应用程序”快捷方式，拖入即可安装）
#
# 默认为临时签名。有 Apple 开发者账号时，可以正式签名并公证，这样别人下载后能直接打开：
#   SIGN_IDENTITY="Developer ID Application: 名字 (TEAMID)" NOTARY_PROFILE=pathfinder ./scripts/make_dmg.sh
# 公证凭据要先存一次：xcrun notarytool store-credentials pathfinder
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build.sh Release
APP=build/Build/Products/Release/Pathfinder.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
OUT="dist/Pathfinder-$VERSION.dmg"
NAME="Pathfinder"

WORK=$(mktemp -d)
MOUNT="$WORK/mount"
cleanup() {
  [ -d "$MOUNT" ] && hdiutil detach "$MOUNT" -quiet 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

# 1. 暂存内容：不带扩展属性复制（项目若位于 iCloud 同步的“文稿”中，构建产物会被附加
#    FinderInfo 等属性，留在包里会让签名校验失败、在其他 Mac 上显示“已损坏”），然后重新做临时签名
mkdir -p "$WORK/stage"
ditto --norsrc --noextattr --noacl "$APP" "$WORK/stage/Pathfinder.app"
xattr -cr "$WORK/stage/Pathfinder.app"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  # 公证要求启用强化运行时与可信时间戳
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$WORK/stage/Pathfinder.app"
else
  codesign --force --deep --sign - "$WORK/stage/Pathfinder.app"
fi
codesign --verify --deep --strict "$WORK/stage/Pathfinder.app"
# 增量构建不会更新 .app 目录的修改时间，而系统的图标缓存认这个时间：不更新的话，覆盖安装后 Dock 仍显示旧图标
touch "$WORK/stage/Pathfinder.app"
ln -s /Applications "$WORK/stage/Applications"

# 2. 先建可写映像，设置宗卷图标
hdiutil create -quiet -volname "$NAME" -srcfolder "$WORK/stage" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg"
mkdir -p "$MOUNT"
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$MOUNT" "$WORK/rw.dmg"
cp "$APP/Contents/Resources/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
xcrun SetFile -a C "$MOUNT"
hdiutil detach -quiet "$MOUNT"

# 3. 压缩为只读映像
mkdir -p dist
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$OUT"

# 4. 正式签名时公证映像，并把公证结果附在映像上（离线也能验证）
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$OUT"
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$OUT" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$OUT"
  else
    echo "提示：没有设置 NOTARY_PROFILE，映像未公证" >&2
  fi
fi
echo "DMG: $(pwd)/$OUT"
