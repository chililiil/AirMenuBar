import AppKit

/// 可选的离屏界面回归，需要能使用 WindowServer 的本地会话。
@MainActor
func testInterface() {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let domain = "AirMenuBar.ui-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    let root = FileManager.default.temporaryDirectory.appending(path: domain, directoryHint: .isDirectory)
    let archive = HistoryArchive(fileURL: root.appending(path: "history.bin"), defaults: defaults)
    defer {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: root)
    }
    let primary = MonitorClientStub()
    let secondary = MonitorClientStub()
    let monitor = MonitorController(primaryClient: primary, secondaryClient: secondary,
                                    defaults: defaults, notifications: nil, workspace: NotificationCenter(), archive: archive)

    func descendants(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { descendants($0) }
    }
    func labels(_ root: NSView) -> [String] {
        descendants(root).compactMap { view in
            guard let label = view as? NSTextField, !label.isHiddenOrHasHiddenAncestor else { return nil }
            return label.stringValue
        }
    }
    func render(_ root: NSView, _ name: String) {
        root.layoutSubtreeIfNeeded()
        check(!root.hasAmbiguousLayout && root.bounds.width > 0 && root.bounds.height >= root.fittingSize.height,
              "\(name) 布局能容纳全部控件")
        guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else {
            check(false, "\(name) 无法渲染")
            return
        }
        root.cacheDisplay(in: root.bounds, to: rep)
        check(rep.pixelsWide > 0 && rep.pixelsHigh > 0, "\(name) 能离屏绘制")
    }

    let settingsWindow = SettingsWindowController(controller: monitor)
    guard let settingsView = settingsWindow.window?.contentView else {
        check(false, "设置窗口必须有内容")
        return
    }
    render(settingsView, "设置")
    check(settingsWindow.window?.title == "AirMenuBar 设置", "设置窗口使用正式版名称")
    check(labels(settingsView).contains("状态栏预览：CO₂ 642 · PM 12"), "菜单栏预览直接以指标开头")
    let controls = descendants(settingsView)
    var storageOpened = false
    settingsWindow.onOpenHistory = { storageOpened = true }
    controls.compactMap { $0 as? NSButton }.first { $0.title == "历史与存储…" }?.performClick(nil)
    check(storageOpened, "设置中可以先管理历史存储")
    guard let save = controls.compactMap({ $0 as? NSButton }).first(where: { $0.title == "保存" }),
          let dual = controls.compactMap({ $0 as? NSButton }).first(where: { $0.title.hasPrefix("开启双传感器") }),
          let firstField = controls.compactMap({ $0 as? NSTextField }).first(where: { $0.placeholderString?.hasPrefix("IP，") == true }),
          let secondField = controls.compactMap({ $0 as? NSTextField }).first(where: { $0.placeholderString == "第二台传感器 IP" })
    else { check(false, "找不到设备设置控件"); return }
    save.performClick(nil)
    check(primary.requests.isEmpty && labels(settingsView).contains { $0.contains("请填写传感器 1") },
          "空地址不能意外轮询默认 IP")
    firstField.stringValue = "http://a.invalid:80/"
    dual.performClick(nil)
    secondField.stringValue = "a.invalid"
    save.performClick(nil)
    check(monitor.settings.deviceHost.isEmpty && labels(settingsView).contains { $0.contains("两个不同") },
          "相同地址不能保存为双机")
    secondField.stringValue = "b.invalid"
    save.performClick(nil)
    check(monitor.settings.isDualActive && primary.requests == ["a.invalid"] && secondary.requests == ["b.invalid"],
          "正确保存两个地址后启动双机监测")

    let panel = PopoverViewController(controller: monitor)
    let view = panel.view
    monitor.onStateChange = { [weak panel] in panel?.renderAll() }
    primary.respond(.snapshot(sampleSnapshot(#"""
      {"version":"v1.0.3","sensors":{"co2":788,"pm25":0,"pm10":1,"tvoc":200,"temperature":-6.2,
       "humidity":61,"hcho":{"value":0.046,"valid":true}}}
    """#, host: "a.invalid")))
    secondary.respond(.snapshot(sampleSnapshot(#"{"co2":1689,"temperature":21.6}"#, host: "b.invalid")))
    drainMonitorCallbacks()
    view.appearance = NSAppearance(named: .darkAqua)
    render(view, "双机深色")
    let texts = labels(view)
    check(texts.contains("传感器 1"), "在线面板直接显示设备名")
    check(texts.contains("0") && texts.contains("1") && texts.contains("-6.2"), "零值、1 和负温度在卡片上可见")
    check(texts.contains("v1.0.3") && !texts.contains { $0.contains("BRY88") }, "不重复版本前缀或虚构型号")
    check(texts.contains { $0.contains("0.046 mg/m³") }, "展示有效的甲醛模块")
    let chart = descendants(view).compactMap { $0 as? NSSegmentedControl }.first { $0.segmentCount == 7 }
    check(chart != nil, "可选模块启用后出现对应曲线")
    if let chart {
        chart.selectedSegment = 4
        _ = chart.sendAction(chart.action, to: chart.target)
        view.appearance = NSAppearance(named: .aqua)
        render(view, "浅色负温度")
        check(labels(view).contains { $0.hasPrefix("温度（°C）") }, "切换到温度图")
    }
    var selection: (MetricKey, SensorSlot)?
    panel.onOpenHistory = { selection = ($0, $1) }
    descendants(view).compactMap { $0 as? NSButton }.first { $0.title == "历史记录…" }?.performClick(nil)
    check(selection?.0 == .temperature && selection?.1 == .primary, "面板历史入口携带当前指标和设备")
    var openedAnalysis = false
    panel.onOpenAnalysis = { openedAnalysis = true }
    descendants(view).compactMap { $0 as? NSButton }.first { $0.title == "分析…" }?.performClick(nil)
    check(openedAnalysis, "面板分析入口可以打开日报、通风和双机差值")
    monitor.refreshNow()
    primary.respond(.failure(reason: "测试断线"))
    drainMonitorCallbacks()
    render(view, "离线")
    let offline = labels(view)
    check(offline.contains("传感器 1 · 离线"), "离线面板直接显示设备名和连接状态")
    check(!offline.contains { $0.contains("CO₂ 788") || $0.contains("0.046 mg/m³") },
          "离线对比行和甲醛横条不应继续展示旧值")
    check(offline.contains { $0.contains("上次成功采样") }, "对缓存值明确标注")

    let history = HistoryWindowController(controller: monitor, archive: archive)
    guard let historyView = history.window?.contentView else { check(false, "历史窗口必须有内容"); return }
    let elements = descendants(historyView)
    let segments = elements.compactMap { $0 as? NSSegmentedControl }
    let buttons = elements.compactMap { $0 as? NSButton }
    guard let ranges = segments.first(where: { $0.segmentCount == 3 }),
          let metrics = segments.first(where: { $0.segmentCount == 7 }),
          let slots = segments.first(where: { $0.segmentCount == 2 }),
          let enabled = buttons.first(where: { $0.title == "本地保存历史" }),
          let export = buttons.first(where: { $0.title == "导出 CSV…" }),
          let graph = elements.compactMap({ $0 as? TrendChartView }).first
    else { check(false, "历史窗口缺少控件"); return }
    func select(_ control: NSSegmentedControl, _ index: Int) {
        control.selectedSegment = index
        _ = control.sendAction(control.action, to: control.target)
    }
    history.reload()
    check(processUntil { export.isEnabled && labels(historyView).contains("788") }, "自动显示双机未持久化的历史")
    render(historyView, "历史初次打开")
    select(slots, 1)
    check(labels(historyView).contains("1689"), "切换统计设备")
    select(metrics, 4)
    check(labels(historyView).contains("21.6"), "切换历史温度指标")
    select(ranges, 1)
    select(ranges, 2)
    check(processUntil { export.isEnabled && labels(historyView).contains { $0.contains("/ 8640") } }, "快速切换时段时保留最新结果")
    check(archive.writeCount == 0, "历史窗口不主动写盘")
    historyView.appearance = NSAppearance(named: .darkAqua)
    render(historyView, "历史深色")
    let rightEdge = graph.convert(NSPoint(x: graph.bounds.width - 12, y: graph.bounds.midY), to: nil)
    if let event = NSEvent.mouseEvent(with: .mouseMoved, location: rightEdge, modifierFlags: [], timestamp: 0,
                                     windowNumber: history.window!.windowNumber, context: nil, eventNumber: 1,
                                     clickCount: 0, pressure: 0) {
        graph.mouseMoved(with: event)
    }
    check(labels(historyView).contains { $0.contains("-6.2 °C") && $0.contains("21.6 °C") }, "悬停查看双机读数和单位")
    graph.onInspect?(nil, nil, nil)
    enabled.performClick(nil)
    check(!archive.enabled && labels(historyView).contains { $0.hasPrefix("仅内存") }, "关闭持久化操作即时生效")
    check(archive.writeCount == 1, "停用时补存当前小时")
    enabled.performClick(nil)
    check(archive.enabled && archive.writeCount == 1, "重新启用不重复写入")

    // 在模拟的双机曲线中保留断档和孤立点。
    let end = Int(Date().timeIntervalSince1970) / 300 * 300
    for i in 1..<288 where !(75...99).contains(i) && !(101...114).contains(i) {
        let timestamp = Date(timeIntervalSince1970: Double(end - (288 - i) * 300))
        for slot in SensorSlot.allCases {
            let value = 740 + slot.rawValue * 240 + Int(sin(Double(i) / 16) * 180) + i % 25
            let snap = sampleSnapshot("{\"co2\":\(value)}", date: timestamp, host: monitor.settings.host(for: slot))
            archive.record(HistorySample(snapshot: snap)!, host: snap.deviceHost, slot: slot)
        }
    }
    select(slots, 0)
    select(metrics, 0)
    select(ranges, 0)
    check(processUntil { export.isEnabled && labels(historyView).contains { $0.contains("/ 288") } }, "双机 24 小时曲线正常加载")
    historyView.appearance = NSAppearance(named: .aqua)
    render(historyView, "历史浅色")
    check(graph.bounds.height >= 130 && graph.bounds.width >= 600, "历史图表具有足够的绘制区域")
    history.window?.setContentSize(NSSize(width: 660, height: 400))
    render(historyView, "最小历史窗口")
    check(graph.bounds.height >= 130 && graph.bounds.width == 620, "最小尺寸下历史窗口没有裁切")
    history.window?.setContentSize(NSSize(width: 850, height: 560))
    historyView.appearance = NSAppearance(named: .darkAqua)
    render(historyView, "放大历史窗口")
    check(graph.bounds.width == 810 && graph.bounds.height >= 300, "放大窗口时图表随窗口伸展")
    var closed = false
    history.onClose = { closed = true }
    history.window?.close()
    check(closed, "历史窗口关闭时通知持有者释放图表")
}
