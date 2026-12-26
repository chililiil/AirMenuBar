import AppKit
import Foundation
import UserNotifications

protocol MonitorSensorClient: AnyObject {
    func fetchStatus(host: String, completion: @escaping @Sendable (FetchOutcome) -> Void)
    func cancelInFlight()
}

extension SensorAPIClient: MonitorSensorClient {}

protocol MonitorNotifications: AnyObject {
    func authorizationStatus(_ completion: @escaping @Sendable (UNAuthorizationStatus) -> Void)
    func requestPermission(_ completion: @escaping @Sendable (Bool, Error?) -> Void)
    func submit(_ request: UNNotificationRequest, completion: @escaping @Sendable (Error?) -> Void)
}

extension UNUserNotificationCenter: MonitorNotifications {
    func authorizationStatus(_ completion: @escaping @Sendable (UNAuthorizationStatus) -> Void) {
        getNotificationSettings { completion($0.authorizationStatus) }
    }

    func requestPermission(_ completion: @escaping @Sendable (Bool, Error?) -> Void) {
        requestAuthorization(options: [.alert, .sound]) { completion($0, $1) }
    }

    func submit(_ request: UNNotificationRequest, completion: @escaping @Sendable (Error?) -> Void) {
        add(request) { completion($0) }
    }
}

@MainActor
final class MonitorController {
    private let primaryClient: MonitorSensorClient
    private let secondaryClient: MonitorSensorClient
    private let defaults: UserDefaults
    private let notifications: MonitorNotifications?
    private let workspace: NotificationCenter
    private let now: () -> Date
    private var pendingFetch: [SensorSlot: UUID] = [:]
    private var statusRequestID: UUID?
    private var alertPermissionRequestID: UUID?

    let primaryHistory = HistoryRingBuffer(maxDuration: 3600, maxCapacity: 720)
    let secondaryHistory = HistoryRingBuffer(maxDuration: 3600, maxCapacity: 720)
    let archive: HistoryArchive?

    private(set) var settings: AppSettings
    private(set) var primaryState: AirMonitorState = .loading
    private(set) var secondaryState: AirMonitorState = .loading
    private(set) var notificationStatusText: String = "未启用"

    private var pollTimer: Timer?
    private var wakeWorkItem: DispatchWorkItem?
    private var isSleeping = false

    // 每个传感器的 CO₂ 通知防刷屏与回落重置状态
    private let alertCooldownSeconds: TimeInterval = 20 * 60
    private let alertResetHysteresis: Double = 100
    private struct AlertState {
        var lastSent: Date?
        var armed = true
        var checkingPermission: UUID?
        var sending: UUID?
    }
    private var alerts: [SensorSlot: AlertState] = [:]

    var onStateChange: (() -> Void)?

    convenience init() {
        self.init(
            primaryClient: SensorAPIClient(), secondaryClient: SensorAPIClient(),
            defaults: .standard,
            notifications: Bundle.main.bundleURL.pathExtension == "app" ? UNUserNotificationCenter.current() : nil,
            workspace: NSWorkspace.shared.notificationCenter, archive: .local()
        )
    }

    init(primaryClient: MonitorSensorClient, secondaryClient: MonitorSensorClient,
         defaults: UserDefaults, notifications: MonitorNotifications?,
         workspace: NotificationCenter, archive: HistoryArchive? = nil, now: @escaping () -> Date = Date.init) {
        self.archive = archive
        self.primaryClient = primaryClient
        self.secondaryClient = secondaryClient
        self.defaults = defaults
        self.notifications = notifications
        self.workspace = workspace
        self.now = now
        self.settings = AppSettings.load(from: defaults)
        setupWorkspaceObservers()
        refreshNotificationStatus()
    }

    isolated deinit {
        stopPolling()
        workspace.removeObserver(self)
    }

    func state(for slot: SensorSlot) -> AirMonitorState {
        switch slot {
        case .primary: return primaryState
        case .secondary: return secondaryState
        }
    }

    func history(for slot: SensorSlot) -> HistoryRingBuffer {
        switch slot {
        case .primary: return primaryHistory
        case .secondary: return secondaryHistory
        }
    }

    func start() {
        startPolling()
    }

    func refreshNow() {
        guard !isSleeping else { return }
        fetchAllActive()
    }

    func updateSettings(_ newSettings: AppSettings) {
        let primaryHostChanged = newSettings.deviceHost != settings.deviceHost
        let secondaryHostChanged = newSettings.secondaryHost != settings.secondaryHost
        let dualToggled = newSettings.isDualActive != settings.isDualActive
        let intervalChanged = newSettings.pollInterval != settings.pollInterval
        let alertToggledOn = !settings.co2AlertEnabled && newSettings.co2AlertEnabled
        let alertChanged = newSettings.co2AlertEnabled != settings.co2AlertEnabled ||
            newSettings.co2AlertThreshold != settings.co2AlertThreshold

        settings = newSettings
        settings.save(to: defaults)

        if alertChanged {
            for slot in SensorSlot.allCases {
                alerts[slot] = AlertState(lastSent: alerts[slot]?.lastSent)
            }
        }
        if primaryHostChanged {
            primaryHistory.clear()
            primaryState = .loading
            alerts[.primary] = nil
        }
        if secondaryHostChanged || dualToggled {
            secondaryHistory.clear()
            secondaryState = .loading
            alerts[.secondary] = secondaryHostChanged ? nil : AlertState(lastSent: alerts[.secondary]?.lastSent)
        }

        if alertToggledOn {
            requestAlertPermission()
        } else {
            if !settings.co2AlertEnabled { alertPermissionRequestID = nil }
            refreshNotificationStatus()
        }

        onStateChange?()

        if primaryHostChanged || secondaryHostChanged || dualToggled {
            startPolling()
        } else if intervalChanged, pollTimer != nil {
            // 只调整下一次触发时间，避免取消首个请求后整段轮询周期内没有数据。
            scheduleTimer()
        }
    }

    private func startPolling() {
        stopPolling()
        guard !isSleeping, !settings.host(for: .primary).isEmpty else { return }
        scheduleTimer()
        fetchAllActive()
    }

    private func scheduleTimer() {
        pollTimer?.invalidate()
        let interval = AppSettings.clampPollInterval(settings.pollInterval)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            // 这个定时器只添加到主 RunLoop。
            MainActor.assumeIsolated { self?.fetchAllActive() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        wakeWorkItem?.cancel()
        wakeWorkItem = nil
        pendingFetch.removeAll()
        primaryClient.cancelInFlight()
        secondaryClient.cancelInFlight()
    }

    private func fetchAllActive() {
        guard !isSleeping, !settings.host(for: .primary).isEmpty else { return }
        archive?.rotateIfNeeded(at: now())
        fetch(slot: .primary)
        if settings.isDualActive {
            fetch(slot: .secondary)
        }
    }

    private func fetch(slot: SensorSlot) {
        guard !isSleeping, pendingFetch[slot] == nil else { return }
        let targetHost = settings.host(for: slot)
        guard !targetHost.isEmpty else { return }

        let client = (slot == .primary) ? primaryClient : secondaryClient
        // 取消网络任务不能撤销已经排入主队列的回调，且地址可能 A → B → A。
        let requestID = UUID()
        pendingFetch[slot] = requestID

        client.fetchStatus(host: targetHost) { [weak self] outcome in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.pendingFetch[slot] == requestID else { return }
                self.pendingFetch[slot] = nil
                guard !self.isSleeping, self.settings.host(for: slot) == targetHost else { return }
                if slot == .secondary && !self.settings.isDualActive { return }

                let now = self.now()
                let newState: AirMonitorState

                switch outcome {
                case .snapshot(let snapshot):
                    guard snapshot.deviceHost == targetHost else { return }
                    if let sample = self.history(for: slot).append(from: snapshot) {
                        self.archive?.record(sample, host: snapshot.deviceHost, slot: slot)
                    }
                    newState = .connected(snapshot)
                case .unmatched(let endpoint, let rawJSON):
                    newState = .unmatched(endpoint: endpoint, rawJSON: rawJSON, timestamp: now)
                case .authRequired(let statusCode, let endpoint):
                    newState = .authRequired(statusCode: statusCode, endpoint: endpoint, timestamp: now)
                case .failure(let reason):
                    newState = .offline(reason: reason, lastSnapshot: self.state(for: slot).latestSnapshot, timestamp: now)
                }

                switch slot {
                case .primary: self.primaryState = newState
                case .secondary: self.secondaryState = newState
                }
                self.evaluateCO2Alert(slot: slot)
                self.onStateChange?()
            }
        }
    }

    // MARK: - Sleep / Wake

    private func setupWorkspaceObservers() {
        workspace.addObserver(
            self,
            selector: #selector(handleWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        workspace.addObserver(
            self,
            selector: #selector(handleDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleWillSleep() {
        isSleeping = true
        stopPolling()
        for slot in SensorSlot.allCases {
            alerts[slot]?.checkingPermission = nil
        }
    }

    @objc private func handleDidWake() {
        isSleeping = false
        wakeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isSleeping else { return }
            self.startPolling()
        }
        wakeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    // MARK: - Opt-in CO₂ Notifications

    func refreshNotificationStatus(completion: (@MainActor @Sendable (String) -> Void)? = nil) {
        guard let notifications else {
            notificationStatusText = "当前非 .app 环境，系统通知不可用"
            completion?(notificationStatusText)
            return
        }

        let id = UUID()
        statusRequestID = id
        notifications.authorizationStatus { [weak self] status in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.statusRequestID == id else { return }
                switch status {
                case .authorized, .provisional:
                    self.notificationStatusText = "通知权限已授权"
                case .denied:
                    self.notificationStatusText = "系统通知已被拒绝（请在系统设置→通知中开启）"
                case .notDetermined:
                    self.notificationStatusText = self.settings.co2AlertEnabled ? "等待授权通知权限" : "未启用"
                @unknown default:
                    self.notificationStatusText = "通知状态未知（已安全降级）"
                }
                completion?(self.notificationStatusText)
            }
        }
    }

    private func requestNotificationPermission(completion: @escaping @MainActor @Sendable (Bool, String) -> Void) {
        guard let notifications else {
            notificationStatusText = "非 .app 包环境，已安全降级"
            completion(false, notificationStatusText)
            return
        }

        let id = UUID()
        statusRequestID = id
        notifications.requestPermission { [weak self] granted, error in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let message: String
                if let error {
                    message = "通知不可用（\(error.localizedDescription)）"
                } else {
                    message = granted ? "通知权限已授权" : "未获得通知权限（已安全降级）"
                }
                if self.statusRequestID == id {
                    self.notificationStatusText = message
                }
                completion(granted && error == nil, message)
            }
        }
    }

    private func requestAlertPermission() {
        let id = UUID()
        alertPermissionRequestID = id
        requestNotificationPermission { [weak self] granted, _ in
            guard let self, self.alertPermissionRequestID == id else { return }
            self.alertPermissionRequestID = nil
            // 首次授权期间收到的超标读数应在授权后立即复核，无需等到下一轮轮询。
            for slot in SensorSlot.allCases where self.alerts[slot]?.checkingPermission == id {
                self.alerts[slot]?.checkingPermission = nil
                if granted { self.evaluateCO2Alert(slot: slot) }
            }
        }
    }

    func sendTestNotification(completion: @escaping @MainActor @Sendable (String) -> Void) {
        requestNotificationPermission { [weak self] granted, statusMsg in
            guard granted, let notifications = self?.notifications else {
                completion(statusMsg)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "\(AppIdentity.displayName) 测试通知"
            content.body = "系统通知可用。当 CO₂ 超过阈值时将按冷却机制提醒。"
            content.sound = .default

            let req = UNNotificationRequest(identifier: "airmenubar.test.\(UUID().uuidString)", content: content, trigger: nil)
            notifications.submit(req) { error in
                DispatchQueue.main.async {
                    if let error {
                        completion("发送失败：\(error.localizedDescription)")
                    } else {
                        completion("测试通知已提交，实际显示取决于系统通知设置")
                    }
                }
            }
        }
    }

    private func currentCO2(for slot: SensorSlot) -> Double? {
        guard !isSleeping, settings.co2AlertEnabled,
              slot == .primary || settings.isDualActive else { return nil }
        return state(for: slot).liveSnapshot?.usableValue(for: .co2)
    }

    private func evaluateCO2Alert(slot: SensorSlot) {
        guard let notifications, let co2 = currentCO2(for: slot) else {
            alerts[slot]?.checkingPermission = nil
            return
        }

        let threshold = Double(settings.co2AlertThreshold)
        var alert = alerts[slot, default: AlertState()]
        if co2 < threshold {
            alert.checkingPermission = nil
            if co2 <= threshold - alertResetHysteresis { alert.armed = true }
            alerts[slot] = alert
            return
        }

        guard alert.armed, alert.checkingPermission == nil, alert.sending == nil else { return }
        if let last = alert.lastSent, now().timeIntervalSince(last) < alertCooldownSeconds { return }

        if let alertPermissionRequestID {
            alert.checkingPermission = alertPermissionRequestID
            alerts[slot] = alert
            return
        }

        let id = UUID()
        alert.checkingPermission = id
        alerts[slot] = alert
        notifications.authorizationStatus { [weak self] status in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alerts[slot]?.checkingPermission == id else { return }
                self.alerts[slot]?.checkingPermission = nil
                // 授权回调发生时读数和设置都可能已变化，只使用最新在线值。
                guard let latest = self.currentCO2(for: slot), latest >= threshold,
                      let ppm = Int(exactly: latest.rounded()) else { return }
                guard status == .authorized || status == .provisional else {
                    self.notificationStatusText = "未获通知权限，已跳过推送"
                    return
                }
                self.submitCO2Alert(slot: slot, ppm: ppm, id: id)
            }
        }
    }

    private func submitCO2Alert(slot: SensorSlot, ppm: Int, id: UUID) {
        guard let notifications else { return }
        let sensorPrefix = settings.isDualActive ? "[\(settings.label(for: slot))] " : ""
        let content = UNMutableNotificationContent()
        content.title = "\(sensorPrefix)CO₂ 浓度偏高"
        content.body = "当前 CO₂ 为 \(ppm) ppm（已达阈值 \(settings.co2AlertThreshold) ppm），建议开窗通风。"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "airmenubar.co2.alert.\(slot.rawValue)",
            content: content,
            trigger: nil
        )

        // 提交时即锁定，期间若已回落，成功回调不能覆盖新的重置状态。
        alerts[slot]?.sending = id
        alerts[slot]?.armed = false
        notifications.submit(request) { [weak self] error in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alerts[slot]?.sending == id else { return }
                self.alerts[slot]?.sending = nil
                if let error {
                    self.alerts[slot]?.armed = true
                    self.notificationStatusText = "通知推送失败：\(error.localizedDescription)"
                } else {
                    self.alerts[slot]?.lastSent = self.now()
                }
            }
        }
    }
}
