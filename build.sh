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

if ! xcrun --find actool >/dev/null 2>&1 || [[ ! -s "$SCRIPT_DIR/Icon/AppIcon.icon/icon.json" ]]; then
    echo "原生折射图标需要完整 Xcode 27 或更新版本及 AppIcon.icon，已停止构建，现有应用未改动。" >&2
    exit 1
fi
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
if (( ${SDK_VERSION%%.*} < 27 )); then
    echo "当前 macOS SDK 为 ${SDK_VERSION}，编译折射图标需要 macOS 27 或更新版本的 SDK。" >&2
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

echo "==> 编译原生 Liquid Glass 图标（macOS SDK ${SDK_VERSION}）"
xcrun --sdk macosx actool "$SCRIPT_DIR/Icon/AppIcon.icon" \
    --compile "$RESOURCES_DIR" --output-format human-readable-text \
    --notices --warnings --errors --output-partial-info-plist "$STAGE/icon.plist" \
    --app-icon AppIcon --enable-on-demand-resources NO \
    --development-region zh_CN --target-device mac \
    --minimum-deployment-target "$MIN_MACOS" --platform macosx

echo "==> 编译 $APP_NAME $VERSION ($BUILD_NUMBER)"
xcrun --sdk macosx swiftc -swift-version 6 -O -target "arm64-apple-macos${MIN_MACOS}" \
    -framework AppKit -framework Foundation -framework UserNotifications \
    "$SCRIPT_DIR"/Sources/*.swift -o "$MACOS_DIR/$EXECUTABLE"

cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>${EXECUTABLE}</string>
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

# 与 Xcode 一样使用 actool 生成的图标关联。使用相对路径让带空格的安装目录也能正确合并。
(cd "$STAGE" && /usr/libexec/PlistBuddy -c 'Merge icon.plist' "$PLIST_PATH")
plutil -lint "$PLIST_PATH"
codesign --force --sign - "$APP_BUNDLE"
verify_native_beta "$APP_BUNDLE"
swift "$SCRIPT_DIR/Scripts/InstallBeta.swift" "$APP_BUNDLE" "$BETA_APP"
verify_native_beta "$BETA_APP"
echo "==> 已安装 $BETA_APP"
if [[ "${1:-}" != "--no-launch" ]]; then
    open "$BETA_APP"
fi
