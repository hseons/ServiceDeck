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

if [ "${1:-}" = "--login-item" ]; then
  echo "==> 开启开机自启"
  SERVICEDECK_APP_PATH="$TARGET" "$(dirname "$0")/build/loginitem" enable
fi

echo "==> 完成"
echo "    打开: open \"$TARGET\""
echo "    开机自启也可以在应用里直接开关：菜单栏面板底部 / 主窗口工具栏的 ⋯ 菜单"
