import AppKit

@MainActor
func testVentilation() {
    let domain = "AirMenuBar.ventilation-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let host = "desk.invalid"
    let other = "window.invalid"
    var settings = AppSettings.load(from: defaults)
    settings.deviceHost = host
    settings.secondaryHost = other
    settings.dualSensorEnabled = true
    settings.pollInterval = 10
    settings.save(to: defaults)
    let initial = Date(timeIntervalSince1970: 1_800_000_000)
    func date(_ seconds: TimeInterval) -> Date { initial.addingTimeInterval(seconds) }
    let before = sampleSnapshot(#"""
        {"co2":1580,"pm25":{"value":0,"age_ms":8000},"temperature":-1.5,"humidity":42,
         "hcho":{"value":0.046,"valid":true},"tvoc":{"value":123,"unit":"mg/m³"}}
        """#, date: initial, host: host)
    let nearby = sampleSnapshot(#"{"co2":720,"pm25":18,"temperature":2.5,"humidity":40,"tvoc":150}"#,
                                date: date(5), host: other)
    func capture(_ snapshot: AirQualitySnapshot, at seconds: TimeInterval = 5) -> ComparisonSample {
        ComparisonSample(state: .connected(snapshot), host: snapshot.deviceHost, now: date(seconds), interval: 10)
    }
    let a = capture(before)
    let b = capture(nearby)
    let dual = ComparisonMode.devices(interval: 10)
    check(dual.compare(a, b, key: .co2) == .delta(860, gap: 5), "半个轮询周期的边界仍允许比较，1 减 2")
    check(dual.compare(a, b, key: .temperature) == .delta(-4, gap: 5), "双机负温度可比较")
    check(dual.compare(a, b, key: .pm25) == .outOfSync(gap: 13), "逐项减去读数年龄，过大的采样时差不作比较")
    check(dual.compare(a, b, key: .formaldehyde) == .missing && dual.compare(a, b, key: .tvoc) == .missing,
          "缺测与错误单位不参与差值")
    check(a.values[.pm25]?.number == 0 && a.values[.co2]?.usesReceiptTime == true,
          "保留有效零值，缺少年龄时使用接收时间")
    check(ComparisonMode.devices(interval: 5).compare(a, b, key: .co2) == .outOfSync(gap: 5), "短轮询采用更小时间容差")
    let late = sampleSnapshot(#"{"co2":600}"#, date: date(31), host: other)
    check(ComparisonMode.devices(interval: 300).compare(a, capture(late, at: 31), key: .co2) == .outOfSync(gap: 31),
          "长轮询的双机时差上限为 30 秒")
    check(capture(before, at: 120).values.isEmpty, "排除已过期的读数")
    let warm = sampleSnapshot(#"{"co2_warmup_seconds_remaining":30,"sensors":{"co2":850}}"#, date: initial, host: host)
    check(capture(warm).values.isEmpty, "预热中的 CO₂ 不进入比较")
    let wrongHost = ComparisonSample(state: .connected(before), host: other, now: date(5), interval: 10)
    check(wrongHost.values.isEmpty, "不接收旧设备数据")
    check(ComparisonResult.signed(2, for: .humidity) == "+2.0 个百分点", "湿度差使用百分点")
    check(ComparisonResult.signed(-0.0001, for: .formaldehyde) == "0.000", "舍入后不显示负零")
    check(ComparisonResult.signed(-0.003, for: .formaldehyde) == "−0.003", "甲醛显示千分位精度")
    check(ComparisonResult.signed(.infinity, for: .co2) == "—", "异常差值安全处理")

    let primary = MonitorClientStub()
    let secondary = MonitorClientStub()
    var clock = initial
    let monitor = MonitorController(primaryClient: primary, secondaryClient: secondary, defaults: defaults,
                                    notifications: nil, workspace: NotificationCenter(), now: { clock })
    let session = VentilationSession()
    monitor.onStateChange = { [weak monitor] in
        if let monitor { session.update(controller: monitor, at: clock) }
    }
    func sample(_ raw: String, at seconds: TimeInterval) {
        clock = date(seconds)
        monitor.refreshNow()
        primary.respond(.snapshot(sampleSnapshot(raw, date: clock, host: host)))
        drainMonitorCallbacks()
    }
    monitor.start()
    check(!session.start(controller: monitor, slot: .primary, at: clock), "尚无有效读数时不可开始")
    primary.respond(.snapshot(before))
    drainMonitorCallbacks()
    check(session.start(controller: monitor, slot: .primary, at: clock), "选择已连接的设备开始记录")
    check(!session.start(controller: monitor, slot: .secondary, at: clock), "记录中禁止覆盖原始采样")
    check(!session.finish(controller: monitor, at: clock), "同一份读数不能同时作为前后两端")
    sample(#"{"co2":{"value":1580,"age_ms":5000}}"#, at: 5)
    check(!session.finish(controller: monitor, at: clock), "重复上报开始时的读数不能作结束值")
    sample(#"{"pm10":33}"#, at: 10)
    check(!session.finish(controller: monitor, at: clock), "需要至少一项前后均有效的指标")
    clock = date(20)
    monitor.refreshNow()
    primary.respond(.failure(reason: "测试断线"))
    drainMonitorCallbacks()
    check(session.hadGap && !session.finish(controller: monitor, at: clock), "断线不可使用缓存充当结束值")
    sample(#"{"co2":720,"pm25":18,"temperature":2.5,"humidity":40}"#, at: 900)
    check(session.finish(controller: monitor, at: clock), "重连原设备后可手动结束")
    sample(#"{"co2":1100}"#, at: 905)
    guard case .finished(let start, let stop, let end) = session.state else { check(false, "结束状态缺失"); return }
    let mode = ComparisonMode.ventilation(startedAt: start.date)
    check(stop.timeIntervalSince(start.date) == 900 && ComparisonPage.duration(900) == "15 分 0 秒", "保留手动记录时长")
    check(mode.compare(start.sample, end, key: .co2) == .delta(-860, gap: 900), "结束减开始，结果不随后续轮询变化")
    check(mode.compare(start.sample, end, key: .pm25) == .delta(18, gap: 908), "采样间隔可与操作时长不同")
    check(mode.compare(start.sample, end, key: .formaldehyde) == .missing, "一端缺失的指标保留空值")
    check(!session.start(controller: monitor, slot: .primary, at: clock), "避免未确认时覆盖已完成记录")
    session.reset()
    check(!session.hadGap && session.start(controller: monitor, slot: .primary, at: clock), "清除后可以开始新记录")
    session.update(controller: monitor, at: date(910))
    check(!session.finish(controller: monitor, at: date(909)), "时钟回拨后禁止结束")
    if case .interrupted = session.state { check(true, "时钟回退中止") }
    else { check(false, "时钟回退未中止") }
    session.reset()
    session.start(controller: monitor, slot: .primary, at: clock)
    settings.deviceHost = "changed.invalid"
    monitor.updateSettings(settings)
    settings.deviceHost = host
    monitor.updateSettings(settings)
    sample(#"{"co2":500}"#, at: 930)
    check(!session.finish(controller: monitor, at: clock), "原设备 A → B → A 不能继续旧记录")
    session.reset()
    secondary.respond(.snapshot(sampleSnapshot(#"{"co2":640}"#, date: clock, host: other)))
    drainMonitorCallbacks()
    check(session.start(controller: monitor, slot: .secondary, at: clock), "支持单独记录第二台")
    settings.dualSensorEnabled = false
    monitor.updateSettings(settings)
    if case .interrupted = session.state { check(true, "第二台停用中止") }
    else { check(false, "第二台停用后保留旧记录") }
    session.reset()
    check(!session.start(controller: monitor, slot: .secondary, at: clock), "单机模式不可选第二台")
}

@MainActor
func testAnalysisComparisonsUI() {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let domain = "AirMenuBar.comparison-ui-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let primary = MonitorClientStub()
    let secondary = MonitorClientStub()
    let monitor = MonitorController(primaryClient: primary, secondaryClient: secondary, defaults: defaults,
                                    notifications: nil, workspace: NotificationCenter())
    let session = VentilationSession()
    let ventilation = VentilationView(controller: monitor, session: session)
    let difference = DifferenceView(controller: monitor)
    func descendants(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { descendants($0) }
    }
    func labels(_ root: NSView) -> [String] {
        descendants(root).compactMap { ($0 as? NSTextField)?.stringValue }
    }
    func button(_ root: NSView, _ title: String) -> NSButton? {
        descendants(root).compactMap { $0 as? NSButton }.first { $0.title == title }
    }
    func render(_ root: NSView, _ dark: Bool) {
        root.setFrameSize(NSSize(width: dark ? 730 : 900, height: dark ? 470 : 560))
        root.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        root.layoutSubtreeIfNeeded()
        let grid = descendants(root).compactMap { $0 as? ComparisonTableSurface }.first
        check(!root.hasAmbiguousLayout && root.fittingSize.height <= root.bounds.height && (grid?.frame.height ?? 0) >= 232,
              "比较界面布局空间充足")
        if let buffer = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: buffer)
            check(buffer.pixelsWide > 0 && buffer.pixelsHigh > 0, "比较界面可离屏绘制")
        } else { check(false, "比较界面无法离屏绘制") }
    }
    check(button(ventilation, "开始记录")?.isEnabled == false, "空读数禁用开始按钮")
    check(labels(difference).contains { $0.contains("启用双传感器模式") }, "单机给出配置提示")
    var settings = monitor.settings
    settings.deviceHost = "desk.invalid"
    settings.secondaryHost = "window.invalid"
    settings.dualSensorEnabled = true
    settings.primaryLabel = "书桌"
    settings.secondaryLabel = "窗边"
    monitor.updateSettings(settings)
    let initial = Date()
    primary.respond(.snapshot(sampleSnapshot(#"{"co2":1580,"pm25":{"age_ms":12000,"value":0},"humidity":48}"#,
                                             date: initial, host: settings.deviceHost)))
    secondary.respond(.snapshot(sampleSnapshot(#"{"co2":720,"pm25":18,"humidity":43.5}"#,
                                               date: initial, host: settings.secondaryHost)))
    drainMonitorCallbacks()
    difference.refresh()
    ventilation.refresh()
    render(difference, true)
    let texts = labels(difference)
    check(texts.contains("+860") && texts.contains("不同步") && texts.contains("+4.5 个百分点"), "双机显示方向、时差和湿度单位")
    guard let picker = descendants(ventilation).compactMap({ $0 as? NSPopUpButton }).first else {
        check(false, "未找到设备选择器"); return
    }
    picker.selectItem(at: 1)
    _ = picker.sendAction(picker.action, to: picker.target)
    button(ventilation, "开始记录")?.performClick(nil)
    check(!picker.isEnabled && button(ventilation, "结束记录")?.isEnabled == false, "记录中锁定设备，等待下一次有效读数")
    monitor.refreshNow()
    secondary.respond(.snapshot(sampleSnapshot(#"{"co2":650}"#, host: settings.secondaryHost)))
    drainMonitorCallbacks()
    let reopened = VentilationView(controller: monitor, session: session)
    render(reopened, false)
    check(labels(reopened).contains("−70"), "重建窗口保留第二台的起点与实时变化")
    button(reopened, "结束记录")?.performClick(nil)
    check(labels(reopened).contains { $0.hasPrefix("已完成") } && labels(reopened).contains("−70"), "完成通风记录")
    button(reopened, "清除记录")?.performClick(nil)
    check(button(reopened, "开始记录")?.isEnabled == true, "清除记录后允许再次开始")
    let again = descendants(reopened).compactMap { $0 as? NSPopUpButton }.first
    check(again?.indexOfSelectedItem == 1 && again?.isEnabled == true, "再次记录沿用刚才选择的设备")
    button(reopened, "开始记录")?.performClick(nil)
    button(reopened, "取消记录")?.performClick(nil)
    check(button(reopened, "开始记录")?.isEnabled == true, "可在没有新样本时取消记录")
}
