#!/bin/bash
# ServiceDeck 构建脚本：swiftc 编译 → .app bundle → ad-hoc 签名
# 不依赖完整 Xcode，只需 Command Line Tools。
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="ServiceDeck"
BUNDLE_ID="io.github.hseons.servicedeck"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"

command -v swiftc >/dev/null 2>&1 || { echo "缺少 swiftc，请先安装 Command Line Tools: xcode-select --install"; exit 1; }

echo "==> 编译 Swift"
mkdir -p "$BUILD_DIR"

# SwiftUI 的 @State 等是宏，需要 SwiftUIMacros 插件。
# Command Line Tools 不带该插件，但装了 Xcode 时可以从 Xcode 平台目录加载。
PLUGIN_ARGS=()
for p in \
  "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" \
  "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" \
  "$HOME/Library/Developer/Toolchains"/*/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib ; do
  if [ -f "$p" ]; then
    PLUGIN_ARGS=(-load-plugin-library "$p")
    echo "    宏插件: $p"
    break
  fi
done
if [ ${#PLUGIN_ARGS[@]} -eq 0 ]; then
  echo "    警告: 未找到 libSwiftUIMacros.dylib，@State/@Observable 宏将编译失败"
fi

swiftc -O -swift-version 5 -parse-as-library \
  "${PLUGIN_ARGS[@]}" \
  Sources/*.swift \
  -o "$BUILD_DIR/$APP_NAME" \
  -framework SwiftUI -framework AppKit -framework Combine

echo "==> 编译命令行工具"
CORE="Sources/Models.swift Sources/System.swift Sources/Discovery.swift"
swiftc -O -swift-version 5 -parse-as-library $CORE Tools/Dump.swift -o "$BUILD_DIR/dump"
swiftc -O -swift-version 5 -parse-as-library $CORE Sources/Controller.swift Tools/Control.swift -o "$BUILD_DIR/control"
swiftc -O -swift-version 5 -parse-as-library $CORE Sources/Annotations.swift Sources/LoginItem.swift Sources/Events.swift Tools/SelfCheck.swift -o "$BUILD_DIR/selfcheck" -framework Combine
swiftc -O -swift-version 5 -parse-as-library $CORE Sources/LoginItem.swift Tools/LoginItemCLI.swift -o "$BUILD_DIR/loginitem"

# storecheck 走 ServiceStore 的完整链路（标签联动、视图切换、落盘），
# 需要 -D DEMO 吃演示数据，所以除了 main.swift 之外的源文件都要带上。
swiftc -O -swift-version 5 -parse-as-library -D DEMO \
  "${PLUGIN_ARGS[@]}" \
  $(ls Sources/*.swift | grep -v 'Sources/main.swift') \
  Tools/StoreCheck.swift -o "$BUILD_DIR/storecheck" \
  -framework SwiftUI -framework AppKit -framework Combine
echo "    build/dump build/control build/selfcheck build/loginitem build/storecheck"

echo "==> 生成图标"
if [ ! -f "Resources/AppIcon.icns" ] || [ "${FORCE_ICON:-0}" = "1" ]; then
  ICONSET="$BUILD_DIR/AppIcon.iconset"
  rm -rf "$ICONSET"
  swift gen_icon.swift "$ICONSET" >/dev/null
  iconutil -c icns "$ICONSET" -o "Resources/AppIcon.icns"
  echo "    Resources/AppIcon.icns"
else
  echo "    复用 Resources/AppIcon.icns"
fi

echo "==> 组装 .app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> 签名（ad-hoc）"
codesign --force --deep --sign - "$APP" 2>/dev/null || echo "    codesign 跳过（不影响本地运行）"

echo "==> 校验"
codesign -dv "$APP" 2>&1 | head -3 || true
echo "构建完成: $(pwd)/$APP"
