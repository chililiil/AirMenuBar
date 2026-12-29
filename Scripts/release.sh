# Both build and packaging use this single identity. Never derive it from an installed app.
APP_NAME="AirMenuBar"
EXECUTABLE="AirMenuBar"
BUNDLE_ID="local.airmenubar.app"
VERSION="1.3.0"
BUILD_NUMBER="11"
MIN_MACOS="26.0"
INSTALL_ROOT="${HOME}/Applications"
INSTALLED_APP="${INSTALL_ROOT}/${APP_NAME}.app"
RELEASE_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$RELEASE_SCRIPTS/.." && pwd)"

verify_identity() {
    local app="$1" plist="$1/Contents/Info.plist"
    [[ -d "$app" && ! -L "$app" && -f "$plist" ]] &&
        [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "$BUNDLE_ID" ]] &&
        [[ "$(plutil -extract CFBundleExecutable raw -o - "$plist")" == "$EXECUTABLE" ]] &&
        [[ "$(plutil -extract CFBundleDisplayName raw -o - "$plist")" == "$APP_NAME" ]] &&
        codesign --verify --deep --strict "$app"
}

# 允许从旧版升级，但新构建必须匹配版本并包含原生图标栈。
verify_release() {
    local app="$1" plist="$1/Contents/Info.plist" resources="$1/Contents/Resources"
    verify_identity "$app" &&
        [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$plist")" == "$VERSION" ]] &&
        [[ "$(plutil -extract CFBundleVersion raw -o - "$plist")" == "$BUILD_NUMBER" ]] &&
        [[ "$(plutil -extract CFBundleIconName raw -o - "$plist")" == "AppIcon" ]] &&
        [[ "$(plutil -extract CFBundleIconFile raw -o - "$plist")" == "AppIcon" ]] &&
        [[ -s "$resources/AppIcon.icns" ]] &&
        "$RELEASE_SCRIPTS/verify_icon.sh" "$resources/Assets.car" AppIcon
}

# 构建与安装分离。打包只使用临时目录内的新产物，不读写用户的已安装副本。
build_release() (
    local STAGE="$1"
    if ! xcrun --find actool >/dev/null 2>&1 || [[ ! -s "$PROJECT_ROOT/Icon/AppIcon.icon/icon.json" ]]; then
        echo "原生折射图标需要完整 Xcode 27 或更新版本及 AppIcon.icon，已停止构建，现有应用未改动。" >&2
        exit 1
    fi
    SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
    if (( ${SDK_VERSION%%.*} < 27 )); then
        echo "当前 macOS SDK 为 ${SDK_VERSION}，编译折射图标需要 macOS 27 或更新版本的 SDK。" >&2
        exit 1
    fi

    APP_BUNDLE="$STAGE/$APP_NAME.app"
    if [[ -e "$APP_BUNDLE" || -L "$APP_BUNDLE" ]]; then
        echo "构建目录已有同名应用，拒绝覆盖。" >&2
        exit 1
    fi
    CONTENTS_DIR="$APP_BUNDLE/Contents"
    MACOS_DIR="$CONTENTS_DIR/MacOS"
    RESOURCES_DIR="$CONTENTS_DIR/Resources"
    PLIST_PATH="$CONTENTS_DIR/Info.plist"
    mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

    echo "==> 编译原生 Liquid Glass 图标（macOS SDK ${SDK_VERSION}）"
    xcrun --sdk macosx actool "$PROJECT_ROOT/Icon/AppIcon.icon" \
        --compile "$RESOURCES_DIR" --output-format human-readable-text \
        --notices --warnings --errors --output-partial-info-plist "$STAGE/icon.plist" \
        --app-icon AppIcon --enable-on-demand-resources NO \
        --development-region zh_CN --target-device mac \
        --minimum-deployment-target "$MIN_MACOS" --platform macosx

    echo "==> 编译 $APP_NAME $VERSION ($BUILD_NUMBER)"
    xcrun --sdk macosx swiftc -swift-version 6 -O -target "arm64-apple-macos${MIN_MACOS}" \
        -framework AppKit -framework Foundation -framework UserNotifications \
        "$PROJECT_ROOT"/Sources/*.swift -o "$MACOS_DIR/$EXECUTABLE"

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
    verify_release "$APP_BUNDLE"
)
