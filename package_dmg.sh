#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/Scripts/release.sh"

if (( $# != 0 )) || [[ -n "${APP_SOURCE:-}" ]]; then
    echo "用法：./package_dmg.sh（从当前源码打包，不接受外部应用副本）" >&2
    exit 2
fi
NAME="$APP_NAME-$VERSION-arm64.dmg"
OUTPUT="$SCRIPT_DIR/$NAME"
if [[ -L "$OUTPUT" || -d "$OUTPUT" ]]; then
    echo "安装包目标路径异常，已停止。" >&2
    exit 1
fi

STAGE="$(mktemp -d "$SCRIPT_DIR/.airmenubar-package.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
build_release "$STAGE"
mkdir "$STAGE/volume"
mv "$STAGE/$APP_NAME.app" "$STAGE/volume/"
verify_release "$STAGE/volume/$APP_NAME.app"
ln -s /Applications "$STAGE/volume/Applications"
cat > "$STAGE/volume/安装说明.txt" <<'HELP'
AirMenuBar（Apple Silicon，macOS 26 或更高版本）

1. 首次安装请将 AirMenuBar.app 拖入右侧的 Applications 文件夹。升级时先退出应用，在原位置替换即可。
2. 如果你之前通过源码安装在 ~/Applications/，请继续使用原位置，避免安装两份。
3. 在菜单栏中点击“设置…”填写设备地址。请在可信的局域网中使用，按需允许本地网络访问。
4. 本版本使用本地 ad-hoc 签名，未经 Apple 公证。请从官方项目的 GitHub Releases 获取安装包并核对校验值。
HELP
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE/volume" -format UDZO "$STAGE/$NAME"
hdiutil verify "$STAGE/$NAME"
mv -f "$STAGE/$NAME" "$OUTPUT"
echo "==> 已生成 $OUTPUT"
shasum -a 256 "$OUTPUT"
