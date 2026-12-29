import AppKit

@MainActor
private final class LoginStub: LoginItemManaging {
    var state = LoginItemState.off
    var requests: [Bool] = []
    var opens = 0
    var fail = false
    var needsApproval = false
    func setRegistered(_ enabled: Bool) throws {
        requests.append(enabled)
        if fail { throw CocoaError(.featureUnsupported) }
        state = enabled ? (needsApproval ? .approvalRequired : .enabled) : .off
    }
    func openSettings() { opens += 1 }
}

@MainActor
func uiComponents<T: NSView>(_ root: NSView, _ type: T.Type) -> [T] {
    var views: [T] = []
    if let matched = root as? T { views.append(matched) }
    return views + root.subviews.flatMap { uiComponents($0, type) }
}

@MainActor
func verifyNativeView(_ view: NSView, _ title: String) {
    view.layoutSubtreeIfNeeded()
    check(!view.hasAmbiguousLayout && view.bounds.width > 0 && view.bounds.height >= view.fittingSize.height,
          "\(title) 具有完整、无歧义的布局")
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        check(false, "\(title) 无法绘制")
        return
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    check(rep.pixelsHigh > 0 && rep.pixelsWide > 0, "\(title) 能离屏绘制")
}

@MainActor
func testSettingsInterface() {
    let domain = "AirMenuBar.settings-ui.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let client = MonitorClientStub()
    var settings = AppSettings.load(from: defaults)
    settings.deviceHost = "room.invalid"
    settings.co2AlertEnabled = true
    settings.co2AlertThreshold = 1350
    settings.save(to: defaults)
    let monitor = MonitorController(primaryClient: client, secondaryClient: MonitorClientStub(),
                                    defaults: defaults, notifications: nil, workspace: NotificationCenter())
    let login = LoginStub()
    check(AppLoginItem().state == .unavailable, "命令行回归程序不能写入真实登录项")
    let prefs = SettingsWindowController(controller: monitor, loginService: login)
    guard let view = prefs.window?.contentView else { check(false, "无法显示设置"); return }
    view.appearance = NSAppearance(named: .aqua)
    verifyNativeView(view, "设备与显示")
    let buttons = uiComponents(view, NSButton.self)
    let fields = uiComponents(view, NSTextField.self)
    func label(_ part: String) -> Bool {
        fields.contains { !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains(part) }
    }
    guard let pages = uiComponents(view, NSSegmentedControl.self).first,
          let save = buttons.first(where: { $0.title == "保存" }),
          let toggle = buttons.first(where: { $0.title == "登录时启动 AirMenuBar" }),
          let carbon = buttons.first(where: { $0.identifier?.rawValue == "alert.co2" }),
          let pm = buttons.first(where: { $0.identifier?.rawValue == "alert.pm25" }),
          let carbonValue = fields.first(where: { $0.identifier?.rawValue == "CO₂ 阈值" }),
          let threshold = fields.first(where: { $0.identifier?.rawValue == "PM2.5 阈值" }),
          let duration = fields.first(where: { $0.identifier?.rawValue == "PM2.5 持续时间" }),
          let offline = buttons.first(where: { $0.title == "设备离线" }),
          let offlineDuration = fields.first(where: { $0.identifier?.rawValue == "设备离线持续时间" })
    else { check(false, "缺少智能提醒或登录项控件"); return }

    func page(_ index: Int) {
        pages.selectedSegment = index
        _ = pages.sendAction(pages.action, to: pages.target)
    }
    toggle.performClick(nil)
    check(login.requests.isEmpty && label("保存后生效"), "编辑登录启动不立刻改动系统")
    page(1)
    check(carbon.state == .on && carbonValue.stringValue == "1350" && pm.state == .off, "保留旧版 CO₂ 设置，其他指标默认关闭")
    pm.performClick(nil)
    offline.performClick(nil)
    threshold.stringValue = "20.5"
    duration.stringValue = "8"
    offlineDuration.stringValue = "2"
    view.appearance = NSAppearance(named: .darkAqua)
    verifyNativeView(view, "智能提醒")
    page(0)
    save.performClick(nil)
    check(pages.selectedSegment == 1 && label("PM2.5 请输入") && login.requests.isEmpty, "错误自动定位到提醒页，不注册登录项")
    threshold.stringValue = "28"
    login.fail = true
    save.performClick(nil)
    check(pages.selectedSegment == 0 && label("登录项操作失败") && toggle.state == .off &&
          !monitor.settings.alertRule(for: .pm25).enabled, "系统拒绝时还原实际状态，不部分保存")
    login.fail = false
    login.needsApproval = true
    toggle.performClick(nil)
    save.performClick(nil)
    check(monitor.settings.alertRule(for: .pm25) == AlertRule(enabled: true, threshold: 28, durationMinutes: 8) &&
          monitor.settings.smartAlerts.offlineEnabled && monitor.settings.smartAlerts.offlineMinutes == 2, "保存自定义提醒和断线规则")
    check(label("系统") && label("允许启动") && login.state == .approvalRequired, "待批准登录项不能声称已开启")
    buttons.first(where: { $0.title == "登录项设置…" })?.performClick(nil)
    check(login.opens == 1, "提供登录项系统设置入口")
    toggle.performClick(nil)
    save.performClick(nil)
    check(login.state == .off && login.requests == [true, true, false], "保存时才按意图取消登录项")
    check(AppSettings.load(from: defaults) == monitor.settings, "重启后保留新旧提醒配置")
    let cancelWindow = SettingsWindowController(controller: monitor, loginService: login)
    let next = uiComponents(cancelWindow.window!.contentView!, NSButton.self)
    next.first(where: { $0.title == "登录时启动 AirMenuBar" })?.performClick(nil)
    next.first(where: { $0.title == "取消" })?.performClick(nil)
    check(login.requests.count == 3, "取消设置不改变系统登录项")
    let panel = PopoverViewController(controller: monitor)
    monitor.start()
    client.respond(.snapshot(sampleSnapshot(#"""
       {"co2_warmup_seconds_remaining":8,"sensors":{"co2":1900,"pm25":5,
        "pm10":{"value":100,"age_ms":65000},"tvoc":{"value":500,"received":false},
        "temperature":{"value":39,"unit":"°F"},"humidity":45,"hcho":{"value":0.14,"valid":true,"age_ms":80000}}}
    """#, host: settings.deviceHost)))
    drainMonitorCallbacks()
    let popover = panel.view
    let chart = uiComponents(popover, TrendChartView.self).first
    check(chart?.guideThreshold == 1350, "面板沿用保存的自定义 CO₂ 参考值")
    if let segment = uiComponents(popover, NSSegmentedControl.self).first(where: { $0.segmentCount >= 6 }) {
        segment.selectedSegment = 1
        _ = segment.sendAction(segment.action, to: segment.target)
        check(chart?.guideThreshold == 28, "切换 PM2.5 曲线时采用该项提醒阈值")
        segment.selectedSegment = 2
        _ = segment.sendAction(segment.action, to: segment.target)
        check(chart?.guideThreshold == nil, "没有规则的指标不沿用上一个参考值")
    }
    popover.appearance = NSAppearance(named: .aqua)
    verifyNativeView(popover, "数据新鲜度")
    let texts = uiComponents(popover, NSTextField.self).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    check(["预热中", "已过期", "未收到", "单位不符", "5"].allSatisfy(texts.contains), "各指标独立显示读数有效状态")
    check(!texts.contains("1900") && !texts.contains("100") &&
          texts.contains { $0.contains("甲醛") && $0.contains("已过期") }, "预热和过期数字均从卡片隐藏")
    check(!monitor.primaryHistory.contains(.co2) && !monitor.primaryHistory.contains(.pm10) && monitor.primaryHistory.contains(.pm25),
          "真实监测回调不会将过期指标写入内存趋势")
}
