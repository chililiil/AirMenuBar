import AppKit
import Foundation
import UserNotifications

final class MonitorController {
    private let primaryClient = SensorAPIClient()
    private let secondaryClient = SensorAPIClient()

    let primaryHistory = HistoryRingBuffer(maxDuration: 3600, maxCapacity: 720)
    let secondaryHistory = HistoryRingBuffer(maxDuration: 3600, maxCapacity: 720)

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
    private var lastAlertDates: [SensorSlot: Date] = [:]
    private var alertArmed: [SensorSlot: Bool] = [.primary: true, .secondary: true]

    var onStateChange: (() -> Void)?
    var onSettingsChange: ((AppSettings) -> Void)?

    init() {
        self.settings = AppSettings.load()
        setupWorkspaceObservers()
        refreshNotificationStatus()
    }

    deinit {
        stopPolling()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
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
        startPolling(immediate: true)
    }

    func refreshNow() {
        guard !isSleeping else { return }
        fetchAllActive()
    }

    func updateSettings(_ newSettings: AppSettings) {
        let primaryHostChanged = newSettings.deviceHost != settings.deviceHost
        let secondaryHostChanged = newSettings.secondaryHost != settings.secondaryHost
        let dualToggled = newSettings.dualSensorEnabled != settings.dualSensorEnabled
        let intervalChanged = newSettings.pollInterval != settings.pollInterval
        let alertToggledOn = !settings.co2AlertEnabled && newSettings.co2AlertEnabled

        settings = newSettings
        settings.save()

        if primaryHostChanged {
            primaryHistory.clear()
            primaryState = .loading
            alertArmed[.primary] = true
        }
        if secondaryHostChanged || dualToggled {
            secondaryHistory.clear()
            secondaryState = .loading
            alertArmed[.secondary] = true
            if !settings.isDualActive {
                secondaryClient.cancelInFlight()
            }
        }

        if alertToggledOn {
            requestNotificationPermission()
        } else {
            refreshNotificationStatus()
        }

        onSettingsChange?(settings)
        onStateChange?()

        if primaryHostChanged || secondaryHostChanged || dualToggled || intervalChanged {
            startPolling(immediate: primaryHostChanged || secondaryHostChanged || dualToggled)
        }
    }

    private func startPolling(immediate: Bool) {
        stopPolling()
        guard !isSleeping else { return }

        let timer = Timer(timeInterval: settings.pollInterval, repeats: true) { [weak self] _ in
            self?.fetchAllActive()
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        if immediate {
            fetchAllActive()
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        wakeWorkItem?.cancel()
        wakeWorkItem = nil
        primaryClient.cancelInFlight()
        secondaryClient.cancelInFlight()
    }

    private func fetchAllActive() {
        guard !isSleeping else { return }
        fetch(slot: .primary)
        if settings.isDualActive {
            fetch(slot: .secondary)
        }
    }

    private func fetch(slot: SensorSlot) {
        guard !isSleeping else { return }
        let targetHost = settings.host(for: slot)
        guard !targetHost.isEmpty else { return }

        let client = (slot == .primary) ? primaryClient : secondaryClient
        let previousSnapshot = state(for: slot).latestSnapshot

        client.fetchStatus(host: targetHost) { [weak self] outcome in
            DispatchQueue.main.async {
                guard let self = self, !self.isSleeping else { return }
                if slot == .secondary && !self.settings.isDualActive { return }

                let now = Date()
                let newState: AirMonitorState

                switch outcome {
                case .snapshot(let snapshot):
                    self.history(for: slot).append(from: snapshot)
                    newState = .connected(snapshot)
                    self.evaluateCO2Alert(slot: slot, snapshot: snapshot)
                case .unmatched(let endpoint, let rawJSON):
                    newState = .unmatched(endpoint: endpoint, rawJSON: rawJSON, timestamp: now)
                case .authRequired(let statusCode, let endpoint):
                    newState = .authRequired(statusCode: statusCode, endpoint: endpoint, timestamp: now)
                case .failure(let reason):
                    newState = .offline(reason: reason, lastSnapshot: previousSnapshot, timestamp: now)
                }

                switch slot {
                case .primary: self.primaryState = newState
                case .secondary: self.secondaryState = newState
                }
                self.onStateChange?()
            }
        }
    }

    // MARK: - Sleep / Wake

    private func setupWorkspaceObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(
            self,
            selector: #selector(handleWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        wsCenter.addObserver(
            self,
            selector: #selector(handleDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleWillSleep() {
        isSleeping = true
        stopPolling()
    }

    @objc private func handleDidWake() {
        isSleeping = false
        wakeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isSleeping else { return }
            self.startPolling(immediate: true)
        }
        wakeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    // MARK: - Opt-in CO₂ Notifications

    func refreshNotificationStatus(completion: ((String) -> Void)? = nil) {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            notificationStatusText = "当前非 .app 环境，系统通知不可用"
            completion?(notificationStatusText)
            return
        }

        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch settings.authorizationStatus {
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

    func requestNotificationPermission(completion: ((Bool, String) -> Void)? = nil) {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            notificationStatusText = "非 .app 包环境，已安全降级"
            completion?(false, notificationStatusText)
            return
        }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    self.notificationStatusText = "通知不可用（\(error.localizedDescription)）"
                    completion?(false, self.notificationStatusText)
                    return
                }
                self.notificationStatusText = granted ? "通知权限已授权" : "未获得通知权限（已安全降级）"
                completion?(granted, self.notificationStatusText)
            }
        }
    }

    func sendTestNotification(completion: @escaping (String) -> Void) {
        requestNotificationPermission { granted, statusMsg in
            guard granted else {
                completion(statusMsg)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "AirMenuBar 测试通知"
            content.body = "系统通知可用。当 CO₂ 超过阈值时将按冷却机制提醒。"
            content.sound = .default

            let req = UNNotificationRequest(identifier: "airmenubar.test.\(UUID().uuidString)", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req) { error in
                DispatchQueue.main.async {
                    if let error = error {
                        completion("发送失败（ad-hoc 签名可能受限）：\(error.localizedDescription)")
                    } else {
                        completion("测试通知已投递")
                    }
                }
            }
        }
    }

    private func evaluateCO2Alert(slot: SensorSlot, snapshot: AirQualitySnapshot) {
        guard settings.co2AlertEnabled, let co2 = snapshot.usableValue(for: .co2) else {
            return
        }

        let threshold = Double(settings.co2AlertThreshold)
        if co2 < max(400, threshold - alertResetHysteresis) {
            alertArmed[slot] = true
            return
        }

        guard co2 >= threshold, alertArmed[slot] ?? true else { return }

        if let last = lastAlertDates[slot], Date().timeIntervalSince(last) < alertCooldownSeconds {
            return
        }

        guard Bundle.main.bundleURL.pathExtension == "app" else { return }

        let sensorPrefix = settings.isDualActive ? "[\(settings.label(for: slot))] " : ""

        UNUserNotificationCenter.current().getNotificationSettings { [weak self] notifSettings in
            guard let self = self else { return }
            guard notifSettings.authorizationStatus == .authorized || notifSettings.authorizationStatus == .provisional else {
                DispatchQueue.main.async {
                    self.notificationStatusText = "未获通知权限，已跳过推送"
                }
                return
            }

            let content = UNMutableNotificationContent()
            content.title = "\(sensorPrefix)CO₂ 浓度偏高"
            content.body = "当前 CO₂ 为 \(Int(co2.rounded())) ppm（已达阈值 \(Int(threshold)) ppm），建议开窗通风。"
            content.sound = .default

            let request = UNNotificationRequest(
                identifier: "airmenubar.co2.alert.\(slot.rawValue)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request) { error in
                DispatchQueue.main.async {
                    if let error = error {
                        self.notificationStatusText = "通知推送失败：\(error.localizedDescription)"
                    } else {
                        self.lastAlertDates[slot] = Date()
                        self.alertArmed[slot] = false
                    }
                }
            }
        }
    }
}
