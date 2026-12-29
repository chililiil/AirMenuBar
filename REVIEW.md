# AirMenuBar 1.0.3 历史审查记录

本文保留 1.0.3 的审查发现及随后完成的修复。表中行号对应[当时的源码快照](https://github.com/chililiil/AirMenuBar/tree/51c09d18dc69323fd83a33aa510e599efaf9f2b7)。这些修复已纳入 1.3.0，当前安装方式、系统要求和测试命令见[使用说明](README.md)。

## 发现与处理

高优先级表示可能退出、干扰已安装的应用或造成错误设备数据。中优先级表示容易误导用户、漏报或让功能失效。表中“复现”来自离线样例或模拟回调，“代码检查”来自控制流或 API 使用方式。

| 优先级 | 原始位置 | 触发条件与影响 | 修复方式 |
| --- | --- | --- | --- |
| 高 | `build.sh` 5–24 | 代码检查。原脚本即使加 `--no-launch` 也会先按正式版进程名执行 `pkill`，随后直接写入正式版包。 | [构建修复](https://github.com/chililiil/AirMenuBar/commit/b0c057ac2395194da7c37c6e4be7963c5b2404e1)拆分应用身份，先完成编译、签名和目标校验，再原位替换。取消按进程名结束应用的操作。 |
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

此外，原代码在 Swift 6 严格并发模式下有主线程隔离和跨线程捕获错误。修复后，应用将界面与监控控制器隔离到主线程，网络任务和扫描结果用互斥锁保护，应用与测试均以 Swift 6 模式编译。

## 验证范围

最初的回归测试覆盖了 JSON 与 MessagePack 解码、设备地址校验、双机轮询、休眠唤醒、通知授权、历史淘汰、菜单栏显示和 AppKit 离屏绘制。安装测试模拟了编译失败，检查已有应用是否保持完整。测试使用隔离偏好和模拟设备响应，未覆盖实体设备、代理及 VPN 路由差异、真实通知投递或全部 macOS 版本。

- [初次审查与验证记录](https://github.com/chililiil/AirMenuBar/blob/ede25ad7b48767c1761ed0265eefde9bb59075d6/REVIEW.md)
- [传感器解析、双机状态和提醒修复](https://github.com/chililiil/AirMenuBar/commit/787730213139e8a33c03102ee00ba01b17b75080)
- [Swift 6 并发与界面隔离修复](https://github.com/chililiil/AirMenuBar/commit/9d56274a961b1a9ca5ea9a464f8c081e08d3d85f)
- [当前回归测试](Tests/)

## 上游协议资料

审查参考了社区固件的[设备接口说明](https://github.com/phicomm-io/iotcloud-community-firmware/blob/main/docs/public/device-api.md)、[状态字段](https://github.com/phicomm-io/iotcloud-community-firmware/blob/main/DAIKIN/src/commands.inc)和[指标单位定义](https://github.com/phicomm-io/iotcloud-community-firmware/blob/main/DAIKIN/src/main.cpp)。固件更新后应按实际设备响应核对有效标志、单位和数据时限。
