import AppKit
import UserNotifications

@MainActor
func testSmartAlerts() {
    let domain = "AirMenuBar.alert-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }

    var settings = AppSettings.load(from: defaults)
    check(!settings.anyAlertEnabled, "新配置不自动启用通知")
    defaults.set(true, forKey: "airmenubar.co2AlertEnabled")
    defaults.set(1300, forKey: "airmenubar.co2AlertThreshold")
    settings = AppSettings.load(from: defaults)
    check(settings.alertRule(for: .co2) == AlertRule(enabled: true, threshold: 1300, durationMinutes: 0),
          "旧 CO₂ 配置保持原阈值和立即提醒行为")
    settings.setAlertRule(AlertRule(enabled: true, threshold: 950, durationMinutes: 4), for: .co2)
    settings.setAlertRule(AlertRule(enabled: true, threshold: 0.075, durationMinutes: 3), for: .formaldehyde)
    settings.smartAlerts.offlineEnabled = true
    settings.smartAlerts.offlineMinutes = 2
    settings.save(to: defaults)
    check(settings.co2AlertThreshold == 950 && settings == AppSettings.load(from: defaults),
          "提醒配置包含甲醛小数阈值，重启后完整恢复")
    for value in [Double.nan, .infinity, -.infinity, 1e25, 3.5] {
        settings.setAlertRule(AlertRule(enabled: true, threshold: value, durationMinutes: 1), for: .pm25)
        check(!settings.alertRule(for: .pm25).enabled, "丢弃非法 PM2.5 阈值 \(value)")
    }
    settings.setAlertRule(AlertRule(enabled: true, threshold: 0.0001, durationMinutes: 1), for: .formaldehyde)
    check(!settings.alertRule(for: .formaldehyde).enabled, "甲醛阈值需在可显示精度内")
    settings.smartAlerts.offlineMinutes = 0
    settings.save(to: defaults)
    check(!AppSettings.load(from: defaults).smartAlerts.offlineEnabled, "离线提醒不能在单次失败时立即推送")
    defaults.removePersistentDomain(forName: domain)

    let primary = MonitorClientStub()
    let secondary = MonitorClientStub()
    let workspace = NotificationCenter()
    let notifications = MonitorNotificationsStub()
    var clock = Date()
    let monitor = MonitorController(primaryClient: primary, secondaryClient: secondary, defaults: defaults,
                                    notifications: notifications, workspace: workspace, now: { clock })
    func configure(_ change: (inout AppSettings) -> Void) {
        var updated = monitor.settings
        change(&updated)
        monitor.updateSettings(updated)
        notifications.answer()
    }
    func event(_ outcome: FetchOutcome, slot: SensorSlot = .primary) {
        monitor.refreshNow()
        (slot == .primary ? primary : secondary).respond(outcome)
        drainMonitorCallbacks()
    }
    func reading(_ json: String, after seconds: TimeInterval = 10, slot: SensorSlot = .primary) {
        clock.addTimeInterval(seconds)
        let data = SensorParser.parse(data: Data(json.utf8), endpoint: "fixture",
                                      host: monitor.settings.host(for: slot), receivedAt: clock)
        guard case .matched(let snapshot) = data else { check(false, "模拟数据无法解析 \(json)"); return }
        event(.snapshot(snapshot), slot: slot)
    }
    func disconnected(_ count: Int, slot: SensorSlot = .primary) {
        for _ in 0..<count {
            clock.addTimeInterval(10)
            event(.failure(reason: "模拟失联"), slot: slot)
        }
    }
    func finishAll() {
        while !notifications.deliveries.isEmpty { notifications.finish() }
    }

    configure {
        $0.deviceHost = "a.invalid"
        $0.pollInterval = 10
        $0.setAlertRule(AlertRule(enabled: true, threshold: 35, durationMinutes: 1), for: .pm25)
    }
    check(notifications.permissions.count == 1, "只启用 PM2.5 也会请求通知授权")
    notifications.permissions.last?(true, nil)
    drainMonitorCallbacks()

    let high = #"{"pm25":35}"#
    for _ in 0..<6 { reading(high) }
    check(notifications.checks.isEmpty, "五十秒超标不满一分钟")
    reading(#"{"pm25":34}"#)
    for _ in 0..<6 { reading(high) }
    check(notifications.checks.isEmpty, "稍低于阈值即中断连续时长")
    reading(#"{"co2":1200}"#)
    for _ in 0..<6 { reading(high) }
    check(notifications.checks.isEmpty, "单项缺测中断连续时长")
    reading(high, after: 120)
    check(notifications.checks.isEmpty, "长时间采样空档不能当作连续超标")
    for _ in 0..<6 { reading(high) }
    check(notifications.checks.count == 1, "持续一分钟覆盖阈值边界")
    notifications.answer()
    check(notifications.submissions.count == 1 &&
          notifications.submissions.last?.content.body.contains("35 µg/m³") == true &&
          notifications.submissions.last?.content.body.contains("1 分钟") == true, "提醒附带单位和持续时长")
    finishAll()
    reading(#"{"pm25":32}"#, after: 1200)
    for _ in 0..<7 { reading(high) }
    check(notifications.checks.isEmpty, "回落不到 10% 不会重新触发")
    reading(#"{"pm25":31.5}"#)
    for _ in 0..<7 { reading(high) }
    check(notifications.checks.count == 1, "刚好回落 10% 后重新累计时间")
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
    notifications.answer()
    check(notifications.submissions.count == 1 && monitor.primaryState == .loading, "睡眠撤销未处理的推送")
    reading(high)
    check(notifications.checks.isEmpty, "唤醒后不能继承连续超标时长")
    monitor.start() // 清除延迟唤醒操作。

    configure {
        $0.deviceHost = "b.invalid"
        $0.secondaryHost = "c.invalid"
        $0.dualSensorEnabled = true
        for metric in AlertRule.metrics {
            var rule = AlertRule.standard(for: metric)
            rule.enabled = true
            rule.durationMinutes = 0
            $0.setAlertRule(rule, for: metric)
        }
    }
    reading(#"{"co2_warmup_seconds_remaining":9,"sensors":{"co2":1800,"pm25":{"value":80,"age_ms":6000,"max_age_ms":5000},"tvoc":{"value":900,"unit":"ppm"},"hcho":{"value":0.2,"valid":false}}}"#)
    check(notifications.checks.isEmpty, "预热、过期、单位错误和无效甲醛全部排除")
    reading(#"{"pm25":{"value":90,"age_ms":0,"max_age_ms":1000}}"#)
    clock.addTimeInterval(2)
    notifications.answer()
    check(notifications.submissions.count == 1, "权限回调前过期的读数不再推送")

    let all = #"{"co2":1450,"pm25":55,"tvoc":800,"hcho":{"value":0.15,"valid":true}}"#
    reading(all)
    reading(high, after: 0, slot: .secondary)
    check(notifications.checks.count == 1, "双设备多项超标合并为一次授权检查")
    notifications.answer()
    let sent = notifications.submissions.dropFirst()
    check(sent.count == 2 && Set(sent.map(\.identifier)).count == 2, "同轮每台设备最多一条通知")
    let grouped = sent.first { $0.content.title.contains(monitor.settings.primaryLabel) }
    check(grouped?.content.body.components(separatedBy: "\n").count == 4 &&
          AlertRule.metrics.allSatisfy { grouped?.content.body.contains($0.displayName) == true },
          "主机同轮超标的四项在同一条通知中列明")
    check(sent.contains { $0.content.title.contains(monitor.settings.secondaryLabel) && !$0.content.body.contains("TVOC") },
          "第二台的单项提醒不会混入主机读数")
    check(sent.contains { $0.content.body.contains("0.150 mg/m³") }, "甲醛阈值不会舍入成 0")
    check(sent.contains { $0.content.body.contains("800 ppb") }, "TVOC 通知使用标准单位")
    finishAll()
    reading(#"{"co2":1450,"pm25":18,"tvoc":800,"hcho":{"value":0.15,"valid":true}}"#)
    reading(all, after: 1189)
    check(notifications.checks.isEmpty, "各项独立执行 20 分钟冷却")
    reading(all, after: 1)
    notifications.answer()
    check(notifications.submissions.count == 4 &&
          notifications.submissions.last?.identifier == AlertKey(slot: .primary, metric: .pm25).identifier,
          "合并推送后只有达到回落条件的 PM2.5 可以再次单独提醒")
    finishAll()
    configure { $0.deviceHost = "d.invalid" }
    reading(all)
    configure {
        var rule = $0.alertRule(for: .tvoc)
        rule.enabled = false
        $0.setAlertRule(rule, for: .tvoc)
    }
    check(notifications.submissions.count == 5 &&
          notifications.submissions.last?.content.body.components(separatedBy: "\n").count == 3 &&
          notifications.submissions.last?.content.title.contains("TVOC") == false,
          "等候授权时只取消被停用的指标")
    notifications.finish(NSError(domain: "fixture", code: 1))
    reading(all)
    notifications.answer()
    check(notifications.submissions.count == 6 &&
          notifications.submissions.last?.content.body.components(separatedBy: "\n").count == 3,
          "合并投递失败后各指标都可以重试")
    configure { $0.setAlertRule(AlertRule(enabled: true, threshold: 45, durationMinutes: 0), for: .pm25) }
    finishAll()
    reading(all)
    check(notifications.checks.isEmpty, "投递中调整同设备阈值不绕开成功后的冷却")

    let beforeOffline = notifications.submissions.count
    configure {
        $0.deviceHost = "e.invalid"
        for metric in AlertRule.metrics { $0.setAlertRule(.standard(for: metric), for: metric) }
        $0.smartAlerts.offlineEnabled = true
        $0.smartAlerts.offlineMinutes = 1
    }
    disconnected(6)
    check(notifications.checks.isEmpty, "短时断线不推送")
    event(.authRequired(statusCode: 401, endpoint: "fixture"))
    disconnected(6)
    event(.unmatched(endpoint: "fixture", rawJSON: "{}"))
    disconnected(6)
    check(notifications.checks.isEmpty, "鉴权和格式异常均打断离线计时")
    disconnected(1)
    check(notifications.checks.count == 1, "持续离线达到阈值")
    reading(high)
    notifications.answer()
    check(notifications.submissions.count == beforeOffline, "权限返回时已联网，取消离线通知")
    disconnected(7)
    notifications.answer()
    let offlineID = AlertKey(slot: .primary, metric: nil).identifier
    check(notifications.submissions.count == beforeOffline + 1 && notifications.submissions.last?.identifier == offlineID,
          "离线事件独立于各指标提醒")
    reading(high)
    check(notifications.removals.last == offlineID, "收到响应后即清理离线提醒")
    let count = notifications.removals.count
    notifications.finish()
    check(notifications.removals.count == count + 1, "处理系统晚于重连投递的离线通知")
    disconnected(7)
    check(notifications.checks.isEmpty, "重连后短期再次断线仍受冷却期限制")
    disconnected(7, slot: .secondary)
    notifications.answer()
    check(notifications.submissions.count == beforeOffline + 2 &&
          notifications.submissions.last?.identifier == AlertKey(slot: .secondary, metric: nil).identifier,
          "一台设备离线冷却不阻止另一台报警")
    finishAll()
    configure { $0.dualSensorEnabled = false }
    check(notifications.removals.last == AlertKey(slot: .secondary, metric: nil).identifier,
          "关闭第二台时清理对应离线通知")

    configure { $0.deviceHost = "f.invalid" }
    disconnected(7)
    notifications.answer(.denied)
    disconnected(7)
    check(notifications.checks.isEmpty && notifications.submissions.count == beforeOffline + 2,
          "系统拒绝通知后不逐次轮询通知权限")
    monitor.refreshNotificationStatus()
    notifications.answer()
    disconnected(1)
    notifications.answer()
    check(notifications.submissions.count == beforeOffline + 3, "用户重新授权后可在下一次轮询提醒")
    finishAll()
    configure { $0.deviceHost = "g.invalid" }
    disconnected(7)
    notifications.answer(.denied)
    monitor.sendTestNotification { _ in }
    notifications.permissions.last?(true, nil)
    drainMonitorCallbacks()
    finishAll()
    disconnected(1)
    notifications.answer()
    check(notifications.submissions.count == beforeOffline + 5 && notifications.submissions.last?.identifier == offlineID,
          "测试通知获授权后立即恢复自动提醒，不等待权限重试间隔")
    finishAll()
    configure { $0.smartAlerts.offlineEnabled = false }
    check(!monitor.settings.anyAlertEnabled && notifications.removals.last == offlineID, "停用离线提醒也清除旧通知")
}
