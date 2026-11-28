#!/bin/bash
# BeamMount dmg 打包脚本 —— 生成可拖拽安装的 dmg
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/构建/BeamMount.app"
STAGE="$HERE/构建/dmg-staging"
DMG="$HERE/发布/BeamMount-1.0.0-arm64.dmg"

[ -d "$APP" ] || { echo "找不到 $APP"; exit 1; }
mkdir -p "$HERE/发布"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

hdiutil create -volname "BeamMount" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "打包完成：$DMG"
ls -lh "$DMG"
shasum -a 256 "$DMG"
