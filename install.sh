#!/bin/bash
# 安装到 /Applications
set -euo pipefail
cd "$(dirname "$0")"

./build.sh

TARGET="/Applications/ServiceDeck.app"
echo "==> 安装到 $TARGET"
rm -rf "$TARGET"
cp -R "build/ServiceDeck.app" "$TARGET"

# 清掉旧的隔离属性，否则首次打开可能被拦
xattr -cr "$TARGET" 2>/dev/null || true

echo "==> 完成"
echo "    打开: open \"$TARGET\""
echo "    建议把它拖到 Dock，或加为登录项："
echo "    系统设置 → 通用 → 登录项与扩展 → 加号 → 选择 ServiceDeck.app"
