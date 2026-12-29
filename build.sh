#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/Scripts/release.sh"

if (( $# > 1 )) || [[ $# == 1 && "$1" != "--no-launch" ]]; then
    echo "用法：./build.sh [--no-launch]" >&2
    exit 2
fi
if [[ "${INSTALL_DIR:-$INSTALL_ROOT}" != "$INSTALL_ROOT" ]]; then
    echo "正式版固定安装到 ${INSTALLED_APP}，不接受自定义安装目录。" >&2
    exit 2
fi
if [[ -e "/Applications/$APP_NAME.app" && ! "/Applications/$APP_NAME.app" -ef "$INSTALLED_APP" ]]; then
    echo "系统应用程序目录已有 $APP_NAME.app，已停止安装以免生成第二份应用。" >&2
    exit 1
fi
if [[ -L "$INSTALLED_APP" ]] || { [[ -e "$INSTALLED_APP" ]] && ! verify_identity "$INSTALLED_APP"; }; then
    echo "目标并非可验证的 AirMenuBar，拒绝覆盖。" >&2
    exit 1
fi

mkdir -p "$INSTALL_ROOT"
STAGE="$(mktemp -d "${INSTALL_ROOT}/.airmenubar-build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
build_release "$STAGE"
swift "$SCRIPT_DIR/Scripts/Install.swift" "$STAGE/$APP_NAME.app" "$INSTALLED_APP"
verify_release "$INSTALLED_APP"
echo "==> 已安装 $INSTALLED_APP"
if [[ "${1:-}" != "--no-launch" ]]; then
    open "$INSTALLED_APP"
fi
