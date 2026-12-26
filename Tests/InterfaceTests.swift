import AppKit

/// 可选的离屏界面回归，需要能使用 WindowServer 的本地会话。
@MainActor
func testInterface() {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let domain = "AirMenuBar.ui-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let primary = MonitorClientStub()
    let secondary = MonitorClientStub()
    let monitor = MonitorController(primaryClient: primary, secondaryClient: secondary,
                                    defaults: defaults, notifications: nil, workspace: NotificationCenter())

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
    let controls = descendants(settingsView)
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
    monitor.refreshNow()
    primary.respond(.failure(reason: "测试断线"))
    drainMonitorCallbacks()
    render(view, "离线")
    let offline = labels(view)
    check(!offline.contains { $0.contains("CO₂ 788") || $0.contains("0.046 mg/m³") },
          "离线对比行和甲醛横条不应继续展示旧值")
    check(offline.contains { $0.contains("上次成功采样") }, "对缓存值明确标注")
}
