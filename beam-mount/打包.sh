#!/bin/bash
# BeamMount dmg 打包脚本 —— 生成可拖拽安装的 dmg
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/构建/BeamMount.app"
STAGE="$HERE/构建/dmg-staging"
DMG="$HERE/发布/BeamMount-1.3.0-arm64.dmg"

[ -d "$APP" ] || { echo "找不到 $APP"; exit 1; }
PKG_SRC="$HERE/依赖/fuse-t-macos-installer-1.2.9.pkg"
LIC_SRC="$HERE/依赖/FUSE-T-License.txt"
[ -f "$PKG_SRC" ] || { echo "找不到 FUSE-T 安装包：$PKG_SRC"; exit 1; }
[ -f "$LIC_SRC" ] || { echo "找不到 FUSE-T 许可证：$LIC_SRC"; exit 1; }

# 把依赖嵌进 app（用户拖进 Applications 后仍能找到）；幂等：内容一致则跳过
mkdir -p "$APP/Contents/Resources"
for pair in "$PKG_SRC|FUSE-T-Installer.pkg" "$LIC_SRC|FUSE-T-License.txt"; do
  src="${pair%%|*}"; dst="$APP/Contents/Resources/${pair##*|}"
  if [ ! -f "$dst" ] || ! cmp -s "$src" "$dst"; then cp "$src" "$dst"; echo "已嵌入 $(basename "$dst")"; else echo "$(basename "$dst") 已是最新，跳过"; fi
done
chmod +x "$APP/Contents/MacOS/BeamMount"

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
