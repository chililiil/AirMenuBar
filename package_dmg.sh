#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/Scripts/beta.sh"
if [[ $# != 0 || "${APP_SOURCE:-$BETA_APP}" != "$BETA_APP" ]]; then
    echo "只允许打包固定的 AirMenuBar Beta。" >&2
    exit 2
fi

"$SCRIPT_DIR/build.sh" --no-launch
verify_native_beta "$BETA_APP"
STAGE="$(mktemp -d "${SCRIPT_DIR}/.airmenubar-package.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/volume"
ditto "$BETA_APP" "$STAGE/volume/$APP_NAME.app"
verify_native_beta "$STAGE/volume/$APP_NAME.app"
ln -s /Applications "$STAGE/volume/Applications"
cat > "$STAGE/volume/安装说明.txt" <<'HELP'
AirMenuBar Beta 测试版（Apple Silicon，macOS 26 及以上）

将 AirMenuBar Beta.app 拖入应用程序文件夹。若已有测试版，请退出并原位替换。
如果已通过源码构建安装到个人应用程序文件夹，无需再安装此包。
菜单栏 β 表示测试版。它独立保存设置，首次使用请点击“β 设置…”填写检测仪地址。
本地 ad-hoc 签名未经公证，请仅安装来源可信的构建。
HELP

OUTPUT="$SCRIPT_DIR/AirMenuBar-Beta-arm64.dmg"
[[ ! -L "$OUTPUT" && ! -d "$OUTPUT" ]] || exit 1
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE/volume" -format UDZO "$STAGE/beta.dmg"
hdiutil verify "$STAGE/beta.dmg"
mv -f "$STAGE/beta.dmg" "$OUTPUT"
echo "==> 已打包 $OUTPUT"
