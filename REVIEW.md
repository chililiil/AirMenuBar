# AirMenuBar 1.0.3 代码审查与 Beta 验证

> 本文记录从 1.0.3 到 1.0.4 的初次审查，文中的本地基线标签对应提交 `51c09d1`。当前 Beta 的功能、验证结果和开发方法见[使用说明](README.md)。

**结论**　正式版源码中发现了能导致进程退出、读数误判和不同设备历史混用的缺陷。修复只进入本地 `beta`。已安装的正式版 1.0.3 (4) 仍保留原行为。测试版使用 1.0.4 (5) 和独立应用标识，本次没有发布新正式版。

审查对象是 `AirMenuBar` 仓库。父目录另有旧的 DaikinAir 工程，本次未改动。原始位置均指 Git 标签 `baseline-1.0.3-local`，包含进入工作区时已有但尚未提交的图标资源及脚本改动。该标签记录了源码状态，不能据此证明已安装二进制由它逐字节构建而来。

## 发现与处理

高优先级表示可能退出、影响正式版或造成错误设备数据。中优先级表示容易误导用户、漏报或让功能失效。表中“复现”来自离线样例或模拟回调，“代码检查”来自控制流或 API 使用方式。

| 优先级 | 原始位置 | 触发条件与影响 | Beta 处理 |
| --- | --- | --- | --- |
| 高 | `build.sh` 5–24 | 代码检查。原脚本即使加 `--no-launch` 也会先按正式版进程名执行 `pkill`，随后直接写入正式版包。 | [构建脚本](build.sh)固定 Beta 身份及路径。签名通过后才[原位替换](Scripts/InstallBeta.swift)，不按进程名结束应用。 |
| 高 | `NetworkParser.swift` 393–413，`Models.swift` 54–95 | 复现。响应带 `"rssi":1e40` 会在解析时退出。`"co2":1e40` 能通过有限性判断，但渲染为整数时退出。 | 元数据用可失败整数转换。读数先验证表示范围，格式化和坐标刻度另做保护。 |
| 高 | `SettingsWindowController.swift` 357、551–559，`Models.swift` 327–329 | 复现。输入 `nan` 后原限幅函数仍返回 NaN，重新打开设置时转为整数可退出。 | 表单拒绝非法输入，模型在加载异常偏好时回退到默认轮询间隔。保留合法小数间隔。 |
| 高 | `DeviceScanner.swift` 40–45、70–78、119–136 | 复现了失效会话创建任务的异常。24 个槽位都被占用时取消，排队任务或协议回退仍可能访问已销毁的会话。 | 等待后复查取消状态。创建任务与取消标记互斥，提前退出归还槽位。回归测试在内存中占满并发槽位再取消。 |
| 高 | `MonitorController.swift` 64–99、117–167，`NetworkParser.swift` 495–558、622–625 | 复现。A 的回调已排入主队列，切换到 B 后仍会显示 A 的值并写入 B 的历史。只比较地址无法覆盖 A → B → A。 | 网络请求与设备槽位分别校验请求标识。更换地址、睡眠或停用副机时丢弃旧响应。只改轮询间隔时保留在途请求。 |
| 高 | `NetworkParser.swift` 393–402 | 复现。Foundation 会将 JSON 数字 0、1 桥接为 Bool，`{"pm25":0}` 等合法读数被丢弃。 | 根据 CF 实际类型区分数值和布尔，覆盖整数、浮点数和 MessagePack 的不同数值编码。 |
| 中 | `NetworkParser.swift` 44–50、297–336、350–386 | 复现。可选甲醛模块未明确有效、设备声明缺失或标志写为 `"false"` 时仍可能显示。原解码器还会接受一帧后的多余字节。 | 可选模块要求明确有效。过滤超出设备明示时限的样本、失败命令信封、单位不匹配值及不完整的 MessagePack 数据。 |
| 中 | `SettingsWindowController.swift` 466–503、551–578 | 代码检查。扫描到 A、B 后将 B 选作主机，会把两个槽位同时填成 B。重扫也可能把位置标签与设备互换。 | 扫描只补空位，支持选择填入哪台。保存时规范化主机名、端口和路径，拦截重复或空地址。 |
| 中 | `AppDelegate.swift` 253–268，`PopoverViewController.swift` 830、875–929 | 代码检查。双机中一台离线仍将单台值标为均值，对比行沿用离线缓存，缺失的型号被写成固定型号。 | 两台同时有有效读数才求均值。对比行只显示在线值，灰色历史卡片标明来源，未知型号不再猜测。 |
| 中 | `Models.swift` 223–255，`TrendChartView.swift` 78–85、170 | 复现。没有新样本时，两个小时前的读数仍能出现在一小时趋势中，末点被标为“现在”。负温度会落到坐标轴外。 | 读历史时也按当前时间裁剪。横轴显示末次实际时间，温度轴允许负数。 |
| 中 | `MonitorController.swift` 74–92、278–328 | 代码检查与模拟回调。换机可能继承上一台的冷却。恰好回落 100 ppm 不重置。等待授权时更换设备、断线或关闭提醒仍可能收到旧告警。 | 每台设备单独管理告警，回落边界包含等号，授权和投递回调均检查状态。前台通知由应用委托声明展示方式。 |

此外，原代码在 Swift 6 严格并发模式下有主线程隔离和跨线程捕获错误。测试版将界面与监控控制器隔离到主线程，网络任务和扫描结果用互斥锁保护，应用与测试均以 Swift 6 模式编译。

## 验证记录

在 Apple Silicon、macOS 27.3.1、macOS SDK 27.3 和 Swift 6.4.4 上执行。应用编译目标为 `arm64-apple-macos26.0`。以下为检查项数量，不能解释为缺陷数量或代码覆盖率。

| 检查内容 | 通过项 | 可复查代码 |
| --- | ---: | --- |
| JSON、MessagePack、设备有效标志和时限 | 46 | [ParserTests.swift](Tests/ParserTests.swift) |
| 地址填充、重复设备、间隔与阈值 | 33 | [SettingsTests.swift](Tests/SettingsTests.swift) |
| 主副机轮询、睡眠、告警与异步授权 | 28 | [MonitorTests.swift](Tests/MonitorTests.swift) |
| 地址、历史、数值边界和菜单栏 | 51 | [ModelTests.swift](Tests/ModelTests.swift) |
| URLSession 内存响应、协议回退和并发取消 | 20 | [NetworkTests.swift](Tests/NetworkTests.swift) |
| AppKit 离屏界面、保存校验、单侧离线与负温度 | 18 | [InterfaceTests.swift](Tests/InterfaceTests.swift) |
| **合计** | **196** | **0 项失败** |

在仓库内运行 `./test.sh` 可执行前 178 项。Swift 6 优化构建曾连续重复 30 轮通过。`./test.sh --ui` 需要本机图形会话，含最后 18 项。离屏使用模拟值，不会扫描实际网络。复核时还人工查看了深浅色面板和设置截图。

**安装保护**　首次安装及再次构建均落到 `~/Applications/AirMenuBar Beta.app`。启动检查观测到一个测试版进程，进入菜单栏应用模式后正常退出。模拟编译器返回 70 后，测试版可执行文件 SHA-256 保持一致，未残留临时应用。额外的 Beta 参数、嵌套安装目录和将正式版作为 Beta 打包源均被拒绝。

**正式版完整性**　正式版和测试版均通过 `codesign --verify --deep --strict`。正式版可执行文件、Info.plist、图标、偏好文件及 1.0.2、1.0.3 两份 DMG 的 SHA-256 在工作前后一致。正式版可执行文件摘要为 `caa1a8968cbdc05165e2363d612be566d148cb3be4765762877763f46495c091`。

## 边界与后续真机验收

- 已对照上游[设备接口说明](https://github.com/phicomm-io/iotcloud-community-firmware/blob/main/docs/public/device-api.md)、[大金状态字段](https://github.com/phicomm-io/iotcloud-community-firmware/blob/main/DAIKIN/src/commands.inc)及[单位定义](https://github.com/phicomm-io/iotcloud-community-firmware/blob/main/DAIKIN/src/main.cpp)。实际连接不同固件、局域网权限、代理或 VPN 下的路由、系统通知横幅和 macOS 26 实机表现尚未验证。
- 在发布前应分别用一台 JSON 固件设备与一台 MessagePack 设备对照 WebUI，验证首次授权、断网重连、睡眠唤醒和开关双机。两台不同地址仍可能指向同一设备，例如 IP 与其 DNS 别名。应用只按规范化地址去重。
- 两版可共存。同时轮询同一设备会增加请求量，两版都启用提醒可能收到两次通知。首次配置 Beta 时建议先保持通知关闭。
- 只检查了打包脚本的语法和输入保护。没有制作新的 DMG，也没有推送 Git、创建远程分支或改动 `main`。旧版的独立 `find_sensor.sh` 仅支持 JSON，不属于此次 App 内协议验证范围。
