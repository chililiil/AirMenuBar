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
    func removeAlert(identifier: String)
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

    func removeAlert(identifier: String) {
        removePendingNotificationRequests(withIdentifiers: [identifier])
        removeDeliveredNotifications(withIdentifiers: [identifier])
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

    private var alerts: [AlertKey: AlertState] = [:]
    private var alertCheckID: UUID?
    private var authorizationDeniedAt: Date?
    private var offlineNotices: Set<SensorSlot> = []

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
        // 退出期间仍可能有上一轮的离线通知，首次恢复连接时一并撤销。
        if self.settings.smartAlerts.offlineEnabled {
            offlineNotices.insert(.primary)
            if self.settings.isDualActive { offlineNotices.insert(.secondary) }
        }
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
        let alertToggledOn = !settings.anyAlertEnabled && newSettings.anyAlertEnabled
        let previous = settings

        settings = newSettings
        settings.save(to: defaults)

        updateAlertRules(previous: previous)
        if primaryHostChanged {
            primaryHistory.clear()
            primaryState = .loading
        }
        if secondaryHostChanged || dualToggled {
            secondaryHistory.clear()
            secondaryState = .loading
        }

        if alertToggledOn {
            requestAlertPermission()
        } else {
            if !settings.anyAlertEnabled { alertPermissionRequestID = nil }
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
                var sample: HistorySample?

                switch outcome {
                case .snapshot(let incoming):
                    guard incoming.deviceHost == targetHost else { return }
                    let snapshot = incoming.checkedForMonitoring(at: now, pollInterval: self.settings.pollInterval)
                    sample = self.history(for: slot).append(from: snapshot)
                    newState = .connected(snapshot)
                case .unmatched(let endpoint, let rawJSON):
                    newState = .unmatched(endpoint: endpoint, rawJSON: rawJSON, timestamp: now)
                case .authRequired(let statusCode, let endpoint):
                    newState = .authRequired(statusCode: statusCode, endpoint: endpoint, timestamp: now)
                case .failure(let reason):
                    newState = .offline(reason: reason, lastSnapshot: self.state(for: slot).latestSnapshot, timestamp: now)
                }

                self.archive?.recordPoll(sample, at: sample?.timestamp ?? now, host: targetHost, slot: slot)
                switch slot {
                case .primary: self.primaryState = newState
                case .secondary: self.secondaryState = newState
                }
                self.evaluateAlerts(slot: slot, at: now)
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
        alertCheckID = nil
        for key in alerts.keys { alerts[key]?.interrupt() }
    }

    @objc private func handleDidWake() {
        isSleeping = false
        if case .connected = primaryState { primaryState = .loading }
        if case .connected = secondaryState { secondaryState = .loading }
        onStateChange?()
        wakeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isSleeping else { return }
            self.startPolling()
        }
        wakeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    // MARK: - 通知权限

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
                    self.authorizationDeniedAt = nil
                    self.notificationStatusText = "通知权限已授权"
                case .denied:
                    self.notificationStatusText = "系统通知已被拒绝（请在系统设置→通知中开启）"
                case .notDetermined:
                    self.notificationStatusText = self.settings.anyAlertEnabled ? "等待授权通知权限" : "未启用"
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
                    if granted, error == nil { self.authorizationDeniedAt = nil }
                }
                completion(granted && error == nil, message)
            }
        }
    }

    private func requestAlertPermission() {
        let id = UUID()
        alertPermissionRequestID = id
        authorizationDeniedAt = nil
        requestNotificationPermission { [weak self] granted, _ in
            guard let self, self.alertPermissionRequestID == id else { return }
            self.alertPermissionRequestID = nil
            if granted {
                // 授权弹窗期间收到的读数也要复核，且等待时间不能计入持续时长。
                self.checkEligibleAlerts(at: self.now())
            } else {
                self.authorizationDeniedAt = self.now()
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
            content.body = "已收到测试通知。实际提醒按设置的阈值和持续时间触发。"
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

    // MARK: - 持续超标与离线提醒

    private var maximumAlertGap: TimeInterval {
        let interval = AppSettings.clampPollInterval(settings.pollInterval)
        // 给网络往返和调度误差留余量，长时间没有新样本时重新开始计时。
        return interval + min(15, 5 + interval * 0.20)
    }

    private func updateAlertRules(previous: AppSettings) {
        for slot in SensorSlot.allCases {
            let hostChanged = settings.host(for: slot) != previous.host(for: slot)
            let activeChanged = slot == .secondary && settings.isDualActive != previous.isDualActive
            let offlineChanged = settings.smartAlerts.offlineEnabled != previous.smartAlerts.offlineEnabled ||
                settings.smartAlerts.offlineMinutes != previous.smartAlerts.offlineMinutes
            if hostChanged || activeChanged || offlineChanged { removeOfflineNotice(slot) }
            for key in Array(alerts.keys) where key.slot == slot {
                let ruleChanged = key.metric.map { settings.alertRule(for: $0) != previous.alertRule(for: $0) }
                    ?? offlineChanged
                if hostChanged {
                    alerts[key] = nil
                } else if activeChanged || ruleChanged {
                    // 同一设备已提交的通知仍计入冷却；设置变更只重置连续时长和回落状态。
                    alerts[key] = AlertState(lastSent: alerts[key]?.lastSent, sending: alerts[key]?.sending)
                } else if previous.pollInterval != settings.pollInterval {
                    alerts[key]?.interrupt()
                }
            }
        }
        if !alerts.contains(where: { isEligible($0.key, state: $0.value, at: now()) }) {
            alertCheckID = nil
        }
    }

    private func removeOfflineNotice(_ slot: SensorSlot) {
        if offlineNotices.remove(slot) != nil {
            notifications?.removeAlert(identifier: AlertKey(slot: slot, metric: nil).identifier)
        }
    }

    private func evaluateAlerts(slot: SensorSlot, at date: Date) {
        guard notifications != nil, settings.anyAlertEnabled else { return }
        let current = state(for: slot)
        let gap = maximumAlertGap
        for metric in AlertRule.metrics {
            let rule = settings.alertRule(for: metric)
            guard rule.enabled else { continue }
            let key = AlertKey(slot: slot, metric: metric)
            let value = current.liveSnapshot?.freshValue(for: metric, at: date, pollInterval: settings.pollInterval)
            alerts[key, default: AlertState()].observe(
                matches: value.map { $0 >= rule.threshold } ?? false,
                recovered: value.map { $0 <= rule.resetThreshold(for: metric) } ?? false,
                at: date, maximumGap: gap
            )
        }

        if settings.smartAlerts.offlineEnabled {
            let key = AlertKey(slot: slot, metric: nil)
            if case .offline = current {
                alerts[key, default: AlertState()].observe(matches: true, recovered: false, at: date, maximumGap: gap)
            } else {
                // 鉴权失败和格式不兼容都说明设备仍能响应，不计为离线。
                alerts[key]?.observe(matches: false, recovered: true, at: date, maximumGap: gap)
                removeOfflineNotice(slot)
            }
        }
        checkEligibleAlerts(at: date)
    }

    private func isEligible(_ key: AlertKey, state: AlertState, at date: Date) -> Bool {
        let minutes: Int
        if let metric = key.metric {
            let rule = settings.alertRule(for: metric)
            guard rule.enabled else { return false }
            minutes = rule.durationMinutes
        } else {
            guard settings.smartAlerts.offlineEnabled, (1...60).contains(settings.smartAlerts.offlineMinutes) else { return false }
            minutes = settings.smartAlerts.offlineMinutes
        }
        return state.eligible(minutes: minutes, at: date, maximumGap: maximumAlertGap)
    }

    private func checkEligibleAlerts(at date: Date) {
        guard !isSleeping, let notifications, alertPermissionRequestID == nil,
              alerts.contains(where: { isEligible($0.key, state: $0.value, at: date) }) else {
            alertCheckID = nil
            return
        }
        // 同时超标的指标共用一次权限查询。用户拒绝通知后不逐轮询问系统。
        guard alertCheckID == nil else { return }
        if let denied = authorizationDeniedAt, (0..<300).contains(date.timeIntervalSince(denied)) { return }
        let id = UUID()
        alertCheckID = id
        notifications.authorizationStatus { [weak self] status in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alertCheckID == id else { return }
                self.alertCheckID = nil
                let date = self.now()
                guard status == .authorized || status == .provisional else {
                    self.authorizationDeniedAt = date
                    self.notificationStatusText = "未获通知权限，已跳过推送"
                    return
                }
                self.authorizationDeniedAt = nil
                for slot in SensorSlot.allCases {
                    self.submitAlerts(for: slot, at: date)
                }
            }
        }
    }

    /// 一台设备同轮到期的多个指标合并为一条提醒。发送锁和冷却仍按原始指标分别维护。
    private func submitAlerts(for slot: SensorSlot, at date: Date) {
        guard !isSleeping, let notifications, slot == .primary || settings.isDualActive else { return }
        let state = state(for: slot)
        let prefix = settings.isDualActive ? "[\(settings.label(for: slot))] " : ""
        let content = UNMutableNotificationContent()
        var keys: [AlertKey] = []
        let identifier: String
        if case .offline = state {
            let key = AlertKey(slot: slot, metric: nil)
            guard let pending = alerts[key], isEligible(key, state: pending, at: date) else { return }
            keys = [key]
            identifier = key.identifier
            content.title = "\(prefix)检测仪离线"
            content.body = "已连续至少 \(settings.smartAlerts.offlineMinutes) 分钟未能连接，恢复连接后将撤销此提醒。"
            offlineNotices.insert(slot)
        } else {
            guard let snapshot = state.liveSnapshot else { return }
            var lines: [String] = []
            for metric in AlertRule.metrics {
                let key = AlertKey(slot: slot, metric: metric)
                guard let pending = alerts[key], isEligible(key, state: pending, at: date) else { continue }
                let rule = settings.alertRule(for: metric)
                guard let value = snapshot.freshValue(for: metric, at: date, pollInterval: settings.pollInterval),
                      value >= rule.threshold else {
                    alerts[key]?.interrupt()
                    continue
                }
                let duration = rule.durationMinutes == 0 ? "" : "，持续至少 \(rule.durationMinutes) 分钟"
                let reading = "\(metric.displayName) \(metric.formatValue(value)) \(metric.defaultUnit)"
                lines.append("\(reading)（阈值 \(metric.formatValue(rule.threshold))\(duration)）")
                keys.append(key)
            }
            guard let first = keys.first else { return }
            identifier = keys.count == 1 ? first.identifier : "airmenubar.group.alert.\(slot.rawValue)"
            content.title = "\(prefix)\(keys.compactMap { $0.metric?.displayName }.joined(separator: "、")) 偏高"
            content.body = lines.joined(separator: "\n")
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        let id = UUID()
        // 提交时即锁定，期间若已回落，成功回调不能覆盖新的重置状态。
        for key in keys {
            alerts[key]?.sending = id
            alerts[key]?.armed = false
        }
        notifications.submit(request) { [weak self, keys] error in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let completedAt = self.now()
                for key in keys {
                    // 设备在系统完成投递前已恢复或更换，再次清理刚到达的旧通知。
                    if key.metric == nil, error == nil, !self.offlineNotices.contains(key.slot) {
                        self.notifications?.removeAlert(identifier: key.identifier)
                    }
                    guard self.alerts[key]?.sending == id else { continue }
                    self.alerts[key]?.sending = nil
                    if let error {
                        self.alerts[key]?.armed = true
                        self.notificationStatusText = "通知推送失败（\(error.localizedDescription)）"
                    } else {
                        self.alerts[key]?.lastSent = completedAt
                    }
                }
            }
        }
    }
}
