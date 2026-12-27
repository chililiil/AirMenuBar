import AppKit
import UserNotifications

// 用队列标记确认已提交的主线程回调执行完毕，不依赖固定 sleep 时间。
func drainMonitorCallbacks() {
    let marker = DispatchSemaphore(value: 0)
    DispatchQueue.main.async { marker.signal() }
    let limit = Date().addingTimeInterval(2)
    while marker.wait(timeout: .now()) == .timedOut {
        precondition(Date() < limit, "未能清空监控回调")
        _ = RunLoop.main.run(mode: .default, before: limit)
    }
}

final class MonitorClientStub: MonitorSensorClient {
    private(set) var requests: [String] = []
    private(set) var pending: ((FetchOutcome) -> Void)?

    func fetchStatus(host: String, completion: @escaping @Sendable (FetchOutcome) -> Void) {
        requests.append(host)
        pending = completion
    }

    func cancelInFlight() { pending = nil }

    @MainActor func respond(_ outcome: FetchOutcome) {
        guard let callback = pending else {
            check(false, "没有等待响应的监控请求")
            return
        }
        pending = nil
        callback(outcome)
    }
}

final class MonitorNotificationsStub: MonitorNotifications {
    var checks: [(UNAuthorizationStatus) -> Void] = []
    var permissions: [(Bool, Error?) -> Void] = []
    var submissions: [UNNotificationRequest] = []
    var deliveries: [(Error?) -> Void] = []
    var removals: [String] = []

    func removeAlert(identifier: String) {
        removals.append(identifier)
    }

    func authorizationStatus(_ completion: @escaping @Sendable (UNAuthorizationStatus) -> Void) {
        checks.append(completion)
    }

    func requestPermission(_ completion: @escaping @Sendable (Bool, Error?) -> Void) {
        permissions.append(completion)
    }

    func submit(_ request: UNNotificationRequest, completion: @escaping @Sendable (Error?) -> Void) {
        submissions.append(request)
        deliveries.append(completion)
    }

    func answer(_ status: UNAuthorizationStatus = .authorized) {
        let callbacks = checks
        checks.removeAll()
        callbacks.forEach { $0(status) }
        drainMonitorCallbacks()
    }

    @MainActor func finish(_ error: Error? = nil) {
        guard !deliveries.isEmpty else {
            check(false, "没有等待系统回调的通知")
            return
        }
        deliveries.removeFirst()(error)
        drainMonitorCallbacks()
    }
}

@MainActor
func testMonitor() {
    let domain = "AirMenuBar.monitor-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }

    let primary = MonitorClientStub()
    let secondary = MonitorClientStub()
    let notifications = MonitorNotificationsStub()
    let workspace = NotificationCenter()
    var clock = Date()
    let monitor = MonitorController(
        primaryClient: primary, secondaryClient: secondary, defaults: defaults,
        notifications: notifications, workspace: workspace, now: { clock }
    )
    func configure(_ change: (inout AppSettings) -> Void) {
        var settings = monitor.settings
        change(&settings)
        monitor.updateSettings(settings)
    }
    func reading(_ value: Double, host: String = "a.invalid", unit: String = "ppm") -> FetchOutcome {
        let co2 = SensorReading(key: .co2, value: value, valid: true, received: true, unit: unit, ageMs: 0)
        return .snapshot(AirQualitySnapshot(
            timestamp: clock, endpointPath: "fixture", deviceHost: host, deviceName: nil,
            hardwareModel: nil, firmwareVersion: nil, rssi: nil, co2WarmupRemaining: nil,
            formaldehydePresent: nil, readings: [.co2: co2], rawJSON: "{}"
        ))
    }
    func sample(_ value: Double, unit: String = "ppm") {
        monitor.refreshNow()
        primary.respond(reading(value, host: monitor.settings.deviceHost, unit: unit))
        drainMonitorCallbacks()
    }

    monitor.start()
    monitor.refreshNow()
    check(primary.requests.isEmpty && secondary.requests.isEmpty && monitor.primaryState == .loading,
          "未配置地址时不应轮询示例 IP")
    configure { $0.deviceHost = "a.invalid" }
    monitor.refreshNow()
    check(primary.requests == ["a.invalid"], "首次立即轮询，重复点击不能叠加请求")
    primary.respond(reading(750))
    configure { $0.deviceHost = "b.invalid" }
    let staleFailure = primary.pending
    configure { $0.deviceHost = "a.invalid" }
    staleFailure?(.failure(reason: "旧连接"))
    drainMonitorCallbacks()
    check(monitor.primaryState == .loading && monitor.primaryHistory.count == 0,
          "A→B→A 不能接收过期的成功或失败回调")
    configure { $0.pollInterval = 300 }
    check(primary.requests.count == 3 && primary.pending != nil, "调整间隔保留在途首个请求")
    sample(800)
    check(monitor.primaryHistory.count == 1, "新一轮有效回调仍能更新历史")
    monitor.refreshNow()
    primary.respond(.failure(reason: "超时"))
    drainMonitorCallbacks()
    check(monitor.primaryState.liveSnapshot == nil && monitor.primaryState.latestSnapshot?.usableValue(for: .co2) == 800,
          "离线只能保留上次成功值，不能充当实时值")

    configure { $0.dualSensorEnabled = true; $0.secondaryHost = "b.invalid" }
    check(secondary.requests == ["b.invalid"], "启用双机后立即并行请求第二台")
    secondary.respond(reading(900, host: "b.invalid"))
    configure { $0.dualSensorEnabled = false }
    drainMonitorCallbacks()
    check(monitor.secondaryHistory.count == 0 && monitor.secondaryState == .loading,
          "停用第二台后忽略已排队的回调")
    primary.respond(reading(950))
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    monitor.refreshNow()
    check(primary.pending == nil, "睡眠中不得刷新")
    workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
    drainMonitorCallbacks()
    check(monitor.primaryState.liveSnapshot == nil, "唤醒后收到新读数前不得展示在线值")
    check(monitor.primaryHistory.count == 1, "唤醒后忽略睡眠前的回调")
    sample(1000)
    check(monitor.primaryHistory.count == 2, "唤醒后能手动刷新")
    monitor.start() // 清理唤醒后计划的延迟刷新，后续测试使用手动采样。

    configure { $0.co2AlertEnabled = true; $0.co2AlertThreshold = 1200 }
    notifications.permissions.first?(true, nil)
    notifications.answer(.denied)
    check(monitor.notificationStatusText == "通知权限已授权", "旧权限查询不能覆盖最新授权结果")
    sample(1800, unit: "ppb")
    check(notifications.checks.isEmpty, "单位不符的 CO₂ 不参与 ppm 告警")
    sample(1200)
    sample(1270)
    check(notifications.checks.count == 1, "等待授权时合并同一设备的超标事件")
    notifications.answer()
    check(notifications.submissions.count == 1 && notifications.submissions.last?.content.body.contains("1270 ppm") == true,
          "通知应使用授权完成时的最新值")
    sample(1100)
    notifications.finish()
    clock.addTimeInterval(1199)
    sample(1250)
    check(notifications.checks.isEmpty, "回落重置后仍需满足冷却期")
    clock.addTimeInterval(1)
    sample(1200)
    notifications.answer()
    check(notifications.submissions.count == 2, "刚好回落 100 ppm 且满 20 分钟可以再次告警")
    notifications.finish()
    clock.addTimeInterval(1200)
    sample(1101)
    sample(1300)
    check(notifications.checks.isEmpty, "回落不足 100 ppm 时即使冷却结束也不重复推送")
    sample(1100)
    sample(1300)
    sample(1199)
    notifications.answer()
    check(notifications.submissions.count == 2, "等待授权时已恢复到阈值以下，取消待发通知")
    sample(1350)
    configure { $0.co2AlertEnabled = false }
    notifications.answer()
    check(notifications.submissions.count == 2, "关闭告警后未完成的授权不能触发通知")

    configure { $0.co2AlertEnabled = true }
    sample(1400)
    check(notifications.checks.isEmpty, "等待用户授权时不以未确定的权限状态丢弃告警")
    notifications.permissions.last?(true, nil)
    drainMonitorCallbacks()
    notifications.answer()
    check(notifications.submissions.count == 3, "用户授权后立即复核待发告警")
    notifications.finish()
    configure { $0.deviceHost = "b.invalid" }
    sample(1450)
    notifications.answer()
    check(notifications.submissions.count == 4, "换设备不能沿用上一台的冷却")
    configure { $0.deviceHost = "c.invalid" }
    notifications.finish()
    sample(1500)
    notifications.answer()
    check(notifications.submissions.count == 5, "旧设备延迟投递结果不能锁定新设备")
    notifications.finish(NSError(domain: "fixture", code: 1))
    sample(1500)
    notifications.answer()
    check(notifications.submissions.count == 6, "通知投递失败不能消耗一次告警")
    notifications.finish()

    configure { $0.dualSensorEnabled = true; $0.secondaryHost = "d.invalid" }
    primary.respond(reading(1510, host: "c.invalid"))
    secondary.respond(reading(1350, host: "d.invalid"))
    drainMonitorCallbacks()
    notifications.answer()
    check(notifications.submissions.count == 7 &&
          notifications.submissions.last?.content.title.contains(monitor.settings.secondaryLabel) == true,
          "主设备冷却不影响第二台，双机告警标明来源")
    notifications.finish()
    configure { $0.deviceHost = "e.invalid" }
    sample(1650)
    configure { $0.co2AlertThreshold = 1800 }
    notifications.answer()
    check(notifications.submissions.count == 7, "等待授权时修改阈值应撤销旧告警")
    sample(1900)
    monitor.refreshNow()
    primary.respond(.failure(reason: "断线"))
    drainMonitorCallbacks()
    notifications.answer()
    check(notifications.submissions.count == 7, "等待授权时离线不能使用最后快照推送")
}
