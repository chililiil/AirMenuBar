# Both build and packaging use this single identity. Never derive it from an installed app.
APP_NAME="AirMenuBar Beta"
EXECUTABLE="AirMenuBarBeta"
BUNDLE_ID="local.airmenubar.app.beta"
VERSION="1.3.0"
BUILD_NUMBER="10"
MIN_MACOS="26.0"
INSTALL_ROOT="${HOME}/Applications"
BETA_APP="${INSTALL_ROOT}/${APP_NAME}.app"
BETA_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

verify_beta() {
    local app="$1" plist="$1/Contents/Info.plist"
    [[ -d "$app" && ! -L "$app" && -f "$plist" ]] &&
        [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "$BUNDLE_ID" ]] &&
        [[ "$(plutil -extract CFBundleExecutable raw -o - "$plist")" == "$EXECUTABLE" ]] &&
        [[ "$(plutil -extract CFBundleDisplayName raw -o - "$plist")" == "$APP_NAME" ]] &&
        codesign --verify --deep --strict "$app"
}

# 旧版 Beta 可作为升级目标，但所有新构建及打包副本必须包含原生图标栈。
verify_native_beta() {
    local app="$1" plist="$1/Contents/Info.plist" resources="$1/Contents/Resources"
    verify_beta "$app" &&
        [[ "$(plutil -extract CFBundleIconName raw -o - "$plist")" == "AppIcon" ]] &&
        [[ "$(plutil -extract CFBundleIconFile raw -o - "$plist")" == "AppIcon" ]] &&
        [[ -s "$resources/AppIcon.icns" ]] &&
        "$BETA_SCRIPTS/verify_icon.sh" "$resources/Assets.car" AppIcon
}
