#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="AirMenuBar"
BUNDLE_ID="local.airmenubar.app"
MIN_MACOS="26.0"
TARGET_TRIPLE="arm64-apple-macos${MIN_MACOS}"

INSTALL_DIR="${INSTALL_DIR:-${HOME}/Applications}"
APP_BUNDLE="${INSTALL_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
BINARY_PATH="${MACOS_DIR}/${APP_NAME}"
PLIST_PATH="${CONTENTS_DIR}/Info.plist"

NO_LAUNCH=0
if [[ "${1:-}" == "--no-launch" ]]; then
    NO_LAUNCH=1
fi

echo "==> 1. 停止旧进程（如有）..."
pkill -x "${APP_NAME}" 2>/dev/null || true

echo "==> 2. 准备应用包目录：${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

echo "==> 3. 编译 arm64 Release 二进制（目标 ${TARGET_TRIPLE}）..."
swiftc \
    -O \
    -target "${TARGET_TRIPLE}" \
    -framework AppKit \
    -framework Foundation \
    -framework UserNotifications \
    "${SCRIPT_DIR}/Sources/Models.swift" \
    "${SCRIPT_DIR}/Sources/NetworkParser.swift" \
    "${SCRIPT_DIR}/Sources/DeviceScanner.swift" \
    "${SCRIPT_DIR}/Sources/MonitorController.swift" \
    "${SCRIPT_DIR}/Sources/TrendChartView.swift" \
    "${SCRIPT_DIR}/Sources/PopoverViewController.swift" \
    "${SCRIPT_DIR}/Sources/SettingsWindowController.swift" \
    "${SCRIPT_DIR}/Sources/AppDelegate.swift" \
    "${SCRIPT_DIR}/Sources/main.swift" \
    -o "${BINARY_PATH}"

echo "==> 3.5. 集成 Liquid Glass 应用图标..."
rm -f "${RESOURCES_DIR}/AppIcon.icns" "${RESOURCES_DIR}/Assets.car"
if [[ -d "${SCRIPT_DIR}/Icon/AppIcon.icon" ]] && xcrun --find actool >/dev/null 2>&1; then
    xcrun actool "${SCRIPT_DIR}/Icon/AppIcon.icon" \
        --compile "${RESOURCES_DIR}" \
        --output-format human-readable-text \
        --notices --warnings --errors \
        --output-partial-info-plist /tmp/airmenubar_icon_info.plist \
        --app-icon AppIcon \
        --include-all-app-icons \
        --enable-on-demand-resources NO \
        --development-region zh_CN \
        --target-device mac \
        --minimum-deployment-target "${MIN_MACOS}" \
        --platform macosx >/dev/null 2>&1 || true
fi
if [[ ! -f "${RESOURCES_DIR}/AppIcon.icns" ]] && [[ -f "${SCRIPT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${SCRIPT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

echo "==> 4. 生成 Info.plist..."
cat > "${PLIST_PATH}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.3</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

echo "==> 5. 校验 Info.plist..."
plutil -lint "${PLIST_PATH}"

echo "==> 6. 执行 ad-hoc 签名并校验..."
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "==> 构建完成：${APP_BUNDLE}"

if [[ "${NO_LAUNCH}" -eq 0 ]]; then
    echo "==> 7. 启动 ${APP_NAME}.app..."
    open "${APP_BUNDLE}"
fi
