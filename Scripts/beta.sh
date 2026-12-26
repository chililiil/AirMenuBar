# Both build and packaging use this single identity. Never derive it from an installed app.
APP_NAME="AirMenuBar Beta"
EXECUTABLE="AirMenuBarBeta"
BUNDLE_ID="local.airmenubar.app.beta"
VERSION="1.1.0"
BUILD_NUMBER="6"
MIN_MACOS="26.0"
INSTALL_ROOT="${HOME}/Applications"
BETA_APP="${INSTALL_ROOT}/${APP_NAME}.app"

verify_beta() {
    local app="$1" plist="$1/Contents/Info.plist"
    [[ -d "$app" && ! -L "$app" && -f "$plist" ]] &&
        [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "$BUNDLE_ID" ]] &&
        [[ "$(plutil -extract CFBundleExecutable raw -o - "$plist")" == "$EXECUTABLE" ]] &&
        [[ "$(plutil -extract CFBundleDisplayName raw -o - "$plist")" == "$APP_NAME" ]] &&
        codesign --verify --deep --strict "$app"
}
