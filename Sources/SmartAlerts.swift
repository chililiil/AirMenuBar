import Foundation

/// 阈值只是一组可调整的菜单栏提醒配置。零分钟表示第一条有效超标读数即可触发。
struct AlertRule: Equatable, Codable, Sendable {
    static let metrics: [MetricKey] = [.co2, .pm25, .tvoc, .formaldehyde]
    var enabled: Bool
    var threshold: Double
    var durationMinutes: Int

    static func thresholdRange(for metric: MetricKey) -> ClosedRange<Double> {
        switch metric {
        case .co2: return 600...5000
        case .pm25: return 1...1000
        case .tvoc: return 1...65535
        case .formaldehyde: return 0.001...10
        default: return 0...0
        }
    }

    static func standard(for metric: MetricKey) -> Self {
        let threshold: Double
        switch metric {
        case .co2: threshold = Double(AppSettings.defaultCO2AlertThreshold)
        case .pm25: threshold = 35
        case .tvoc: threshold = 500
        case .formaldehyde: threshold = 0.100
        default: threshold = 0
        }
        return Self(enabled: false, threshold: threshold, durationMinutes: metric == .co2 ? 0 : 5)
    }

    func normalized(for metric: MetricKey) -> Self {
        guard Self.metrics.contains(metric), Self.thresholdRange(for: metric).contains(threshold),
              (0...60).contains(durationMinutes) else { return .standard(for: metric) }
        let scale = metric == .formaldehyde ? 1000.0 : 1.0
        let rounded = (threshold * scale).rounded() / scale
        guard abs(rounded - threshold) < 1e-10 else { return .standard(for: metric) }
        return Self(enabled: enabled, threshold: rounded, durationMinutes: durationMinutes)
    }

    func resetThreshold(for metric: MetricKey) -> Double {
        metric == .co2 ? threshold - 100 : threshold * 0.9
    }
}

struct SmartAlertSettings: Equatable, Codable, Sendable {
    private static let key = "airmenubar.smartAlerts.v1"
    fileprivate var co2DurationMinutes = 0
    fileprivate var rules: [String: AlertRule] = [:]
    var offlineEnabled = false
    var offlineMinutes = 5

    fileprivate var validated: Self {
        var result = Self()
        if (0...60).contains(co2DurationMinutes) { result.co2DurationMinutes = co2DurationMinutes }
        if (1...60).contains(offlineMinutes) {
            result.offlineEnabled = offlineEnabled
            result.offlineMinutes = offlineMinutes
        }
        for metric in AlertRule.metrics where metric != .co2 {
            if let rule = rules[metric.rawValue] {
                result.set(rule, for: metric)
            }
        }
        return result
    }

    fileprivate mutating func set(_ rule: AlertRule, for metric: MetricKey) {
        let valid = rule.normalized(for: metric)
        rules[metric.rawValue] = valid == .standard(for: metric) ? nil : valid
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self()
        }
        return value.validated
    }

    /// 仅用户保存设置时提交一份配置。提醒计时、冷却、连续采样状态不持久化。
    func save(to defaults: UserDefaults) {
        let value = validated
        guard Self.load(from: defaults) != value else { return }
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: Self.key)
        }
    }
}

extension AppSettings {
    // CO₂ 阈值还用于日报，其他指标仅在开启提醒时显示阈值参考线。
    func chartThreshold(for metric: MetricKey) -> Double? {
        guard AlertRule.metrics.contains(metric) else { return nil }
        let rule = alertRule(for: metric)
        return metric == .co2 || rule.enabled ? rule.threshold : nil
    }

    var anyAlertEnabled: Bool {
        smartAlerts.offlineEnabled || AlertRule.metrics.contains { alertRule(for: $0).enabled }
    }

    // 沿用旧版 CO₂ 开关和阈值，各界面读写同一份数据。
    func alertRule(for metric: MetricKey) -> AlertRule {
        if metric == .co2 {
            return AlertRule(enabled: co2AlertEnabled, threshold: Double(co2AlertThreshold),
                             durationMinutes: smartAlerts.co2DurationMinutes)
        }
        return smartAlerts.rules[metric.rawValue] ?? .standard(for: metric)
    }

    mutating func setAlertRule(_ rule: AlertRule, for metric: MetricKey) {
        guard AlertRule.metrics.contains(metric) else { return }
        if metric == .co2 {
            let valid = rule.normalized(for: metric)
            co2AlertEnabled = valid.enabled
            co2AlertThreshold = Int(valid.threshold)
            smartAlerts.co2DurationMinutes = valid.durationMinutes
        } else {
            smartAlerts.set(rule, for: metric)
        }
    }
}

/// 每个设备每种事件各自计时。nil 指标代表设备离线。
struct AlertKey: Hashable, Sendable {
    let slot: SensorSlot
    let metric: MetricKey?

    var identifier: String {
        "airmenubar.\(metric?.rawValue ?? "offline").alert.\(slot.rawValue)"
    }
}

struct AlertState {
    static let cooldown: TimeInterval = 20 * 60
    var lastSent: Date?
    var armed = true
    var sending: UUID?
    private var firstMatch: Date?
    private var lastMatch: Date?

    mutating func interrupt() {
        firstMatch = nil
        lastMatch = nil
    }

    mutating func observe(matches: Bool, recovered: Bool, at date: Date, maximumGap: TimeInterval) {
        if let lastSent, date < lastSent { self.lastSent = date }
        guard matches else {
            interrupt()
            if recovered { armed = true }
            return
        }
        if let previous = lastMatch, !(0...maximumGap).contains(date.timeIntervalSince(previous)) {
            interrupt()
        }
        if firstMatch == nil { firstMatch = date }
        lastMatch = date
    }

    func eligible(minutes: Int, at now: Date, maximumGap: TimeInterval) -> Bool {
        // 只累计两个已观测样本间的时间。等待系统授权不计入超标时长。
        guard armed, sending == nil, let firstMatch, let lastMatch,
              (0...maximumGap).contains(now.timeIntervalSince(lastMatch)),
              lastMatch.timeIntervalSince(firstMatch) >= Double(minutes) * 60 else { return false }
        guard let lastSent else { return true }
        return now.timeIntervalSince(lastSent) >= Self.cooldown
    }
}
