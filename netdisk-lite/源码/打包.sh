#!/bin/bash
# 重新编译并打包「网盘轻应用」
# 用法：把本脚本和 BaiduPanLite.swift、网盘轻应用.app 放在同一层，然后 ./打包.sh
set -e

cd "$(dirname "$0")"
APP="网盘轻应用.app"

echo "==> 编译"
swiftc -parse-as-library -swift-version 5 BaiduPanLite.swift -o BaiduPanLite

echo "==> 替换二进制"
pkill -x BaiduPanLite 2>/dev/null || true
sleep 1
cp BaiduPanLite "$APP/Contents/MacOS/BaiduPanLite"

echo "==> 清理扩展属性并重签名（不重签名会被系统直接杀掉）"
xattr -cr "$APP"
codesign --force --sign - "$APP"

echo "==> 校验"
codesign --verify --verbose "$APP"

echo "完成：$APP 已可启动"
