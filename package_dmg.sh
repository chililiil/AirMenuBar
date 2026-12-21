#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="AirMenuBar"
VERSION="1.0.2"
APP_SOURCE="${APP_SOURCE:-${HOME}/Applications/${APP_NAME}.app}"
DMG_NAME="${APP_NAME}-${VERSION}-arm64.dmg"
DMG_OUTPUT="${SCRIPT_DIR}/${DMG_NAME}"

if [[ ! -d "${APP_SOURCE}" ]]; then
    echo "未找到 ${APP_SOURCE}，先执行构建..."
    INSTALL_DIR="$(dirname "${APP_SOURCE}")" "${SCRIPT_DIR}/build.sh" --no-launch
fi

echo "==> 1. 校验源应用签名..."
codesign --verify --deep --strict "${APP_SOURCE}"

STAGE_DIR="$(mktemp -d /tmp/airmenubar_dmg_stage.XXXXXX)"
cleanup() {
    rm -rf "${STAGE_DIR}"
}
trap cleanup EXIT

echo "==> 2. 准备 DMG 目录内容..."
cp -R "${APP_SOURCE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"
if [[ -f "${SCRIPT_DIR}/find_sensor.sh" ]]; then
    cp "${SCRIPT_DIR}/find_sensor.sh" "${STAGE_DIR}/find_sensor.sh"
    chmod +x "${STAGE_DIR}/find_sensor.sh"
fi

cat > "${STAGE_DIR}/安装说明.txt" <<'EOF'
AirMenuBar 安装与使用说明（Apple Silicon / macOS 26+）
====================================================

1. 安装方法
   将 AirMenuBar.app 拖入右侧的 Applications 文件夹即可。

2. 首次打开若提示“无法验证开发者”或“已损坏”
   本软件为本地 ad-hoc 签名（未购买 Apple 开发者公证证书），
   从网络下载后会被 macOS 加上隔离属性。请任选以下一种方式放行：
   - 方法 A：双击打开一次 → 打开「系统设置 → 隐私与安全性」→ 底部点击「仍要打开」。
   - 方法 B：打开「终端」，执行：
     xattr -cr /Applications/AirMenuBar.app
     然后重新打开即可。

3. 查找检测仪 IP（如接手机热点或路由器看不到 IP）
   - 方式 A：打开设置窗口，点击「自动扫描局域网设备」一键发现并填入。
   - 方式 B：确保 Mac 与检测仪在同一局域网，在「终端」运行本包附带的：
     bash find_sensor.sh

4. 首次连接空气检测仪
   - 弹出“本地网络”权限请求时请点击「允许」。
   - 点击顶部菜单栏读数展开面板 → 点击右上角齿轮进入「设置」。
   - 输入设备局域网 IP（支持自动清洗 http://），或开启双传感器模式同时监控两台设备。

5. 系统要求
   - Apple Silicon（M 系列芯片）Mac
   - macOS 26.0 及以上（使用原生液态玻璃界面）
EOF

echo "==> 3. 生成压缩 DMG：${DMG_OUTPUT}"
rm -f "${DMG_OUTPUT}"
hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_OUTPUT}"

echo "==> 4. 校验 DMG 完整性..."
hdiutil verify "${DMG_OUTPUT}"

echo "==> 打包完成：${DMG_OUTPUT}"
ls -lh "${DMG_OUTPUT}"
