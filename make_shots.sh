#!/bin/bash
# 生成文档用的界面截图。
#
# 用 -D DEMO 编一个演示版，界面里全是 _DemoData.swift 里的虚构服务，
# 不读取本机任何真实数据。正式版和这个二进制分开编译，演示代码不进正式产物。
set -euo pipefail
cd "$(dirname "$0")"

PLUGIN=""
for p in \
  "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" \
  "$(xcode-select -p)/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"; do
  [ -f "$p" ] && { PLUGIN="-load-plugin-library $p"; break; }
done

# 锁屏时 screencapture 只会拿到一屏纯色（窗口截图直接报 could not create image
# from window），照出来的图是黑的。这种情况直接说清楚，别产出黑图覆盖 docs/。
# 注意：不能写成 `ioreg | tr | grep -q` —— grep -q 提前退出会让 ioreg 收到
# SIGPIPE，配合 set -o pipefail 整条管道判失败，守卫会静默失效。
IOREG_DUMP="$(ioreg -n Root -d1 | tr ',' '\n')"
if [[ "$IOREG_DUMP" == *'"CGSSessionScreenIsLocked"=Yes'* ]]; then
  echo "屏幕已锁定，screencapture 拿不到窗口内容。先解锁再跑这个脚本。" >&2
  exit 1
fi

echo "==> 编译演示版"
mkdir -p build
# shellcheck disable=SC2086
swiftc -O -swift-version 5 -parse-as-library -D DEMO $PLUGIN \
  Sources/*.swift -o build/ServiceDeckDemo \
  -framework SwiftUI -framework AppKit -framework Combine

echo "==> 组装临时 app"
rm -rf build/ServiceDeckDemo.app
cp -R build/ServiceDeck.app build/ServiceDeckDemo.app
cp build/ServiceDeckDemo build/ServiceDeckDemo.app/Contents/MacOS/ServiceDeck
codesign --force --deep --sign - build/ServiceDeckDemo.app >/dev/null 2>&1

shoot() {
  local mode="$1" out="$2"
  echo "==> 截图 $mode → $out"
  pkill -f "ServiceDeckDemo.app/Contents/MacOS/ServiceDeck" 2>/dev/null || true
  sleep 0.6
  # 演示版和正式版 bundle id 相同，先让正式版退场，避免抢到同一窗口
  pkill -f "ServiceDeck.app/Contents/MacOS/ServiceDeck" 2>/dev/null || true
  sleep 0.6
  if [ "$mode" = "light" ]; then
    SD_APPEARANCE=light ./build/ServiceDeckDemo.app/Contents/MacOS/ServiceDeck &
  else
    ./build/ServiceDeckDemo.app/Contents/MacOS/ServiceDeck &
  fi
  sleep 4
  # 窗口尺寸会被系统记住（上次手动拉过就会沿用），截图前强制回到默认大小
  osascript -e 'tell application "System Events" to tell process "ServiceDeck" to set size of window 1 to {1020, 680}' >/dev/null 2>&1 || true
  sleep 0.6
  # 鼠标停在行上会触发 hover 按钮，截图里就成了操作态；先挪到屏幕角落
  /tmp/movemouse >/dev/null 2>&1 || true
  osascript -e 'tell application "System Events" to tell process "ServiceDeck" to set frontmost to true' >/dev/null 2>&1 || true
  sleep 1.2
  local wid
  # 只认主窗口：演示版会同时注册 tooltip / 菜单栏面板这类小窗口
  wid=$(/tmp/wid 2>/dev/null | awk '$4 > 800 {print $1; exit}')
  if [ -z "$wid" ]; then echo "找不到窗口"; exit 1; fi
  screencapture -o -l "$wid" "$out"
  pkill -f "ServiceDeckDemo.app/Contents/MacOS/ServiceDeck" 2>/dev/null || true
  sleep 0.5
}

mkdir -p docs
shoot dark docs/main-window.png
SD_BATCH=1 shoot dark docs/batch-mode.png
SD_SECTION=events shoot dark docs/events.png
SD_SECTION=events SD_EVENT_FILTER=abnormal shoot dark docs/events-filtered.png
SD_TAG=后端 shoot dark docs/tags.png

echo "==> 恢复正式版"
open build/ServiceDeck.app
echo "完成"
