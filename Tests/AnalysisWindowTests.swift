import AppKit

@MainActor
func testAnalysisWindow() {
    let domain = "AirMenuBar.analysis-ui.\(UUID().uuidString)"
    let root = FileManager.default.temporaryDirectory.appending(path: domain, directoryHint: .isDirectory)
    let defaults = UserDefaults(suiteName: domain)!
    defer {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: root)
    }
    let archive = HistoryArchive(fileURL: root.appending(path: "history-v1.bin"), defaults: defaults)
    var settings = AppSettings.load(from: defaults)
    settings.deviceHost = "a.invalid"
    settings.primaryLabel = "书桌"
    settings.secondaryHost = "b.invalid"
    settings.secondaryLabel = "窗边"
    settings.dualSensorEnabled = true
    settings.save(to: defaults)
    let a = MonitorClientStub()
    let b = MonitorClientStub()
    let controller = MonitorController(primaryClient: a, secondaryClient: b, defaults: defaults, notifications: nil,
                                       workspace: NotificationCenter(), archive: archive)
    let session = VentilationSession()
    let original = #"{"co2":1440,"pm25":12,"pm10":19,"tvoc":370,"temperature":24.5,"humidity":59,"hcho":{"value":0.043,"valid":true}}"#
    let changed = #"{"co2":780,"pm25":19,"pm10":25,"tvoc":210,"temperature":22.1,"humidity":51,"hcho":{"value":0.027,"valid":true}}"#
    let reference = #"{"co2":720,"pm25":18,"pm10":20,"tvoc":190,"temperature":21.6,"humidity":53,"hcho":{"value":0.024,"valid":true}}"#
    let now = Date()
    let base = Calendar.current.startOfDay(for: now)
    for i in stride(from: -24 * 60, to: Int(now.timeIntervalSince(base) / 60) - 5, by: 5) {
        if i % 95 == 0 { continue }
        let timestamp = base.addingTimeInterval(Double(i * 60))
        let data = i > 0 && i % 15 == 0 ? original : changed
        let snap = sampleSnapshot(data, date: timestamp, host: settings.deviceHost)
        archive.record(HistorySample(snapshot: snap)!, host: snap.deviceHost, slot: .primary)
    }
    @MainActor func poll(_ payload: String) {
        controller.refreshNow()
        a.respond(.snapshot(sampleSnapshot(payload, host: settings.deviceHost)))
        b.respond(.snapshot(sampleSnapshot(reference, host: settings.secondaryHost)))
        drainMonitorCallbacks()
    }
    poll(original)
    let writes = archive.writeCount
    let panel = AnalysisWindowController(controller: controller, archive: archive, session: session)
    guard let view = panel.window?.contentView,
          let selector = uiComponents(view, NSSegmentedControl.self).first else {
        check(false, "缺少分析窗口或标签")
        return
    }
    func select(_ page: AnalysisPage) {
        selector.selectedSegment = page.rawValue
        _ = selector.sendAction(selector.action, to: selector.target)
    }
    func button(_ root: NSView, _ text: String) -> NSButton? {
        uiComponents(root, NSButton.self).first { $0.title == text }
    }
    func has(_ root: NSView, _ text: String) -> Bool {
        uiComponents(root, NSTextField.self).contains { !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == text }
    }
    var opens: [String] = []
    panel.onHistory = { opens.append("历史") }
    panel.onSettings = { opens.append("设置") }
    panel.onClose = { opens.append("关闭") }
    button(view, "历史记录…")?.performClick(nil)
    button(view, "设置…")?.performClick(nil)
    check(opens == ["历史", "设置"], "分析窗口可直接打开历史和设置")
    panel.select(.daily)
    view.appearance = NSAppearance(named: .aqua)
    check(processUntil { uiComponents(view, DailyReportView.self).first?.report?.hasData == true },
          "分析窗口显示今天的汇总")
    verifyNativeView(view, "完整日报")
    var changedSettings = settings
    changedSettings.co2AlertThreshold = 1600
    controller.updateSettings(changedSettings)
    panel.refresh(force: true)
    check(processUntil { uiComponents(view, DailyReportView.self).first?.report?.threshold == 1600 },
          "日报按修改后的 CO₂ 阈值重算")
    let history = HistoryWindowController(controller: controller, archive: archive)
    history.reload()
    check(uiComponents(history.window!.contentView!, TrendChartView.self).first?.guideThreshold == 1600,
          "历史曲线与日报使用同一阈值")
    history.window?.close()
    for page in [AnalysisPage.ventilation, .difference, .daily, .difference] {
        select(page)
        check(panel.selected == page && uiComponents(view, ComparisonTableSurface.self).count == 1,
              "反复切换标签只显示一张表 \(page.title)")
    }
    panel.window?.setContentSize(panel.window!.contentMinSize)
    view.appearance = NSAppearance(named: .darkAqua)
    verifyNativeView(view, "完整差值")
    check(has(view, "+720"), "集成窗口显示第一台减第二台")
    select(.ventilation)
    button(view, "开始记录")?.performClick(nil)
    check(button(view, "结束记录")?.isEnabled == false, "还没有新采样时不能结束通风记录")
    panel.window?.close()
    check(opens.last == "关闭", "关闭分析窗口可以释放持有者")
    check(a.requests.count == 1 && b.requests.count == 1 && archive.writeCount == writes,
          "浏览、切换和开始记录均不额外轮询或保存")
    poll(changed)
    let reopened = AnalysisWindowController(controller: controller, archive: archive, session: session)
    check(reopened.selected == .ventilation, "通风中重开分析窗口优先回到记录页")
    reopened.select(reopened.selected)
    guard let content = reopened.window?.contentView else { check(false, "未能重建通风页面"); return }
    content.appearance = NSAppearance(named: .aqua)
    button(content, "结束记录")?.performClick(nil)
    verifyNativeView(content, "完整通风")
    check(has(content, "−660") && button(content, "清除记录") != nil, "关闭窗口后重开仍能比较起点和终点")
    session.reset()
    reopened.refresh(force: true)
    check(button(content, "开始记录") != nil && !has(content, "−660"), "清除时同步删除通风前后记录")
    reopened.window?.close()
}
