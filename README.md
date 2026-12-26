# AirMenuBar Beta

AirMenuBar 是一个独立的 macOS 菜单栏空气质量监控工具，适用于运行 [phicomm-io 社区固件](https://github.com/phicomm-io/iotcloud-community-firmware) 的兼容检测仪。项目与大金工业株式会社或其他硬件厂商无隶属、授权或赞助关系。

本地开发使用 `beta` 分支。后续功能直接在这个分支迭代，每次更新同一个 **AirMenuBar Beta.app**。本轮缺陷、复现步骤与检查范围见[审查报告](REVIEW.md)。

| 项目 | 保留的正式版 | 开发测试版 |
| --- | --- | --- |
| 版本 | 1.0.3 (4) | 1.0.4 (5)，Beta |
| 用户应用程序目录 | `~/Applications/AirMenuBar.app` | `~/Applications/AirMenuBar Beta.app` |
| 应用标识 | `local.airmenubar.app` | `local.airmenubar.app.beta` |
| 可执行文件 | `AirMenuBar` | `AirMenuBarBeta` |
| Git | `main` 保持原提交，`baseline-1.0.3-local` 保存了审查前本地的图标和脚本 | `beta` |

两个版本独立保存设置。测试版菜单栏读数前带 **β**。同时运行并配置同一设备会增加设备收到的请求量，两边都打开通知也可能重复提醒。

## 使用

1. 打开 `AirMenuBar Beta.app`。首次启动点击菜单栏的 **β 设置…**。地址为空时不会请求示例 IP。
2. 填入设备地址，例如 `192.168.1.100`、`sensor.local:8080` 或设备的 HTTP 页面地址。也可以主动点击自动扫描，核对发现的设备后保存。macOS 可能询问局域网访问权限。
3. 双传感器模式需要两个不同的地址。扫描只补空位，已经填写的地址可通过菜单手动更换。双机均值仅计算两侧都在线且有效的指标。
4. 配置后左键展开面板，点击卡片或分段控件切换曲线。右键可立即刷新、打开设置或退出。数据只在内存保留最近一小时，最多 720 个采样点。
5. CO₂ 通知默认关闭。阈值可设为 600–5000 ppm。每台设备独立计时，触发后需至少回落到阈值以下 100 ppm，且距上次通知满 20 分钟，才能再次触发。

## 开发与检查

目标为 Apple Silicon 和 macOS 26 及以上。代码对 macOS 27 的玻璃交互效果做了运行时判断，编译时需使用包含该 API 的 SDK。本轮使用 Command Line Tools，在 macOS 27.3.1、macOS SDK 27.3、Swift 6.4.4 上验证。

在 AirMenuBar 仓库内执行以下命令。如果 Beta 正在运行，先从其带 β 的菜单退出，正式版可以继续运行。

```bash
git switch beta
./test.sh
./build.sh --no-launch
open "$HOME/Applications/AirMenuBar Beta.app"
```

- `./test.sh` 编译并运行离线回归。使用本机图形会话时，`./test.sh --ui` 还会测试设置窗口、双机面板、温度曲线和离线显示。测试使用内存响应和临时偏好域，不会扫描局域网。
- `./build.sh` 默认在安装后启动 Beta。`--no-launch` 仅安装。脚本先在临时目录完成编译与签名，核验身份后再原位替换。遇到目标包不匹配、符号链接或 Beta 正在运行时停止。无需复制源码、创建第二个开发分支或给名称追加 Beta。
- `./package_dmg.sh` 只打包测试版，输出 `AirMenuBar-Beta-arm64.dmg`。源码构建已经安装了 Beta，无需再从 DMG 安装。构建使用本地 ad-hoc 签名，未经公证。
- **不要在 `main` 或基线标签上运行旧版构建脚本来测试新功能。** 旧脚本会停止并直接写入正式版。查看历史可用 `git diff baseline-1.0.3-local..beta`。

## 数据与连接

- 读取 HTTP 的 `status.get` 或 `GET /api/v1/status`，解析 JSON 和 MessagePack。设备若要求鉴权，应用会显示相应状态，当前不提供凭据登录。只应在可信的本地网络使用 HTTP。
- 菜单栏可选择 CO₂、PM2.5、PM10、TVOC、温度、湿度、甲醛。甲醛需要明确有效的读数。单位不符合预期时会标注，避免混入均值、趋势和提醒。
- 设备重启后若离线，先核对 DHCP 地址及热点客户端隔离。应用内自动发现限定为本机私有 IPv4 网络，跳过回环和点对点接口，每个网段最多处理本机所在的 /24。无法发现时可手填地址。仓库原有 `find_sensor.sh` 是独立的旧 JSON 工具，其结果不能排除 MessagePack 设备。
- 灰色读数为断线前的最近一次成功采样。复制 JSON 会提供当前可用的最近响应，MessagePack 会转为 JSON 文本。对外分享前应检查设备名、地址和其他设备信息。

## 开源协议

[MIT License](LICENSE)
