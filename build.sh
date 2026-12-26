#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/Scripts/beta.sh"

if (( $# > 1 )) || [[ $# == 1 && "$1" != "--no-launch" ]]; then
    echo "用法：./build.sh [--no-launch]" >&2
    exit 2
fi
if [[ "${INSTALL_DIR:-$INSTALL_ROOT}" != "$INSTALL_ROOT" ]]; then
    echo "测试版固定安装到 ${BETA_APP}，不接受自定义安装目录。" >&2
    exit 2
fi
if [[ -e "/Applications/$APP_NAME.app" && ! "/Applications/$APP_NAME.app" -ef "$BETA_APP" ]]; then
    echo "系统应用程序目录已有 $APP_NAME.app，已停止安装以免生成第二份测试版。" >&2
    exit 1
fi
if [[ -L "$BETA_APP" ]] || { [[ -e "$BETA_APP" ]] && ! verify_beta "$BETA_APP"; }; then
    echo "目标并非可验证的 AirMenuBar Beta，拒绝覆盖。" >&2
    exit 1
fi

mkdir -p "$INSTALL_ROOT"
STAGE="$(mktemp -d "${INSTALL_ROOT}/.airmenubar-build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP_BUNDLE="$STAGE/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
PLIST_PATH="$CONTENTS_DIR/Info.plist"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "==> 编译 $APP_NAME $VERSION ($BUILD_NUMBER)"
swiftc -swift-version 6 -O -target "arm64-apple-macos${MIN_MACOS}" \
    -framework AppKit -framework Foundation -framework UserNotifications \
    "$SCRIPT_DIR"/Sources/*.swift -o "$MACOS_DIR/$EXECUTABLE"

if [[ -d "$SCRIPT_DIR/Icon/AppIcon.icon" ]] && xcrun --find actool >/dev/null 2>&1; then
    if ! xcrun actool "$SCRIPT_DIR/Icon/AppIcon.icon" \
        --compile "$RESOURCES_DIR" --output-format human-readable-text \
        --notices --warnings --errors --output-partial-info-plist "$STAGE/icon.plist" \
        --app-icon AppIcon --include-all-app-icons --enable-on-demand-resources NO \
        --development-region zh_CN --target-device mac \
        --minimum-deployment-target "$MIN_MACOS" --platform macosx; then
        echo "图标编译失败，将使用项目自带的 icns。" >&2
        rm -f "$RESOURCES_DIR/AppIcon.icns" "$RESOURCES_DIR/Assets.car"
    fi
fi
if [[ ! -f "$RESOURCES_DIR/AppIcon.icns" ]]; then
    cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>${EXECUTABLE}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>读取已配置的空气检测仪数据，或在你点击扫描时发现局域网内的检测仪。</string>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

plutil -lint "$PLIST_PATH"
codesign --force --sign - "$APP_BUNDLE"
verify_beta "$APP_BUNDLE"
swift "$SCRIPT_DIR/Scripts/InstallBeta.swift" "$APP_BUNDLE" "$BETA_APP"
echo "==> 已安装 $BETA_APP"
if [[ "${1:-}" != "--no-launch" ]]; then
    open "$BETA_APP"
fi
