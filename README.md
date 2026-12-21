# AirMenuBar

> **非官方第三方开源项目声明**：本项目为独立开发的开源工具，与大金工业株式会社（Daikin Industries, Ltd.）及任何硬件厂商无隶属、授权或赞助关系。文中提及的品牌及型号仅用于说明兼容性。

**AirMenuBar** 是一款轻量、纯原生 Swift（AppKit + Core Graphics + macOS 26 液态玻璃 `NSGlassEffectView`）编写的 macOS 菜单栏空气质量监控应用，适用于局域网内刷入社区开源固件 [`phicomm-io/iotcloud-community-firmware`](https://github.com/phicomm-io/iotcloud-community-firmware) 的空气检测仪（如 Daikin BRY88AA151K / BRY88AB151K / BRY88AX151K 系列）。

## 主要特性

- **原生液态玻璃界面 & 深色模式优化**：基于 macOS 26+ `NSGlassEffectView` 构建，支持浅色/深色模式高对比度自适应与卡片/按钮鼠标悬浮高光。
- **自定义菜单栏指标**：自由勾选顶部菜单栏要展示的参数（`CO₂`、`PM2.5`、`PM10`、`TVOC`、`温度`、`湿度`、`甲醛`），采用等宽数字防抖动，CO₂ ≥ 1000 ppm 橙色、≥ 1500 ppm 红色警示；右键菜单栏图标可快速刷新、打开设置或退出。
- **双传感器并发监控模式**：支持同时连接同一空间不同位置的两台检测仪（如“书桌”与“窗边”），提供 3 种状态栏显示方式及双曲线同屏对比趋势图。
- **近 1 小时趋势折线图**：Core Graphics 自绘内存趋势图（不写磁盘日志），点击任意指标卡片即可切换对应曲线。
- **局域网设备自动扫描**：内置零依赖局域网/手机热点扫描器，在设置窗口一键发现设备并填入 IP；另附独立命令行扫描脚本 `find_sensor.sh`。
- **双协议自动兼容（v0.9.x 与 v1.0.0+）**：内置零依赖纯 Swift MessagePack 编解码器，遇到 `v1.0.0+` 固件的二进制接口（`application/msgpack`）时自动协商切换，与旧版 `v0.9.x` JSON 固件无缝共存。
- **代理免疫与可选模块保护**：强制绕过本机 HTTP/SOCKS 代理直连局域网设备；甲醛等可选模块仅在设备返回 `valid: true` 时展示，缺失或异常时绝不伪造 `0`。
- **CO₂ 超标本地通知（默认关闭）**：可自定义阈值，内置 20 分钟冷却时间与回落 100 ppm 重置逻辑。

## 系统要求

- Apple Silicon（M 系列芯片）Mac
- macOS 26.0 及以上
- 编译源码仅需 Xcode Command Line Tools（无需完整 Xcode）

## 快速开始

### 1. 从源码一键编译并运行

```bash
git clone https://github.com/<你的用户名>/AirMenuBar.git
cd AirMenuBar
chmod +x build.sh find_sensor.sh package_dmg.sh
./build.sh
```

脚本会自动以 `arm64-apple-macos26.0` Release 模式编译、生成 `Info.plist`、执行 ad-hoc 签名并输出到 `~/Applications/AirMenuBar.app` 启动。如果仅编译不启动，可执行 `./build.sh --no-launch`。

### 2. 打包为 DMG（用于发布到 GitHub Releases）

```bash
./package_dmg.sh
```

将在当前目录生成 `AirMenuBar-1.0.3-arm64.dmg`。

> **提示**：由于本应用使用本地 ad-hoc 签名（未公证），其他用户从 GitHub Releases 下载后首次打开如遇 macOS 隔离提示，可在终端执行：
> ```bash
> xattr -cr /Applications/AirMenuBar.app
> ```
> 或在 **系统设置 → 隐私与安全性** 中点击 **仍要打开**。

## 首次使用

1. 首次访问局域网设备时，macOS 会弹出「AirMenuBar 想要查找并连接到本地网络上的设备」，请点击 **允许**。
2. 点击菜单栏读数展开面板，点击右上角齿轮进入 **设置**。
3. 输入你的检测仪 IP（默认占位 `192.168.1.100`），或直接点击 **自动扫描局域网设备** 一键发现并填入。
4. 如需开机自启，可在 **系统设置 → 通用 → 登录项与扩展** 中手动添加 `AirMenuBar.app`。

## 常见问题排查

- **开了代理/梯子后连不上设备？** App 内部已通过 `URLSessionConfiguration.ephemeral` 与 `connectionProxyDictionary = [:]` 绕过系统代理。如仍超时，请确认 Mac 与检测仪在同一网段，且未被虚拟网卡路由劫持局域网段。
- **设备重启后断连？** 路由器 DHCP 可能重新分配了 IP，建议在路由器后台为检测仪绑定静态 IP，或在设置里重新点击自动扫描。
- **需要排查设备返回 JSON？** 点击详情面板底部的 **复制 JSON** 即可复制最近一次原始响应。

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
