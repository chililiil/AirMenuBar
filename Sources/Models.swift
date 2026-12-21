import Foundation

enum MetricKey: String, CaseIterable, Codable {
    case co2
    case pm25
    case pm10
    case tvoc
    case temperature
    case humidity
    case formaldehyde

    /// 面板顶部固定展示的 6 项核心指标
    static let primarySix: [MetricKey] = [.co2, .pm25, .pm10, .tvoc, .temperature, .humidity]

    /// 状态栏默认展示指标（兼顾刘海屏宽度）
    static let defaultStatusBar: [MetricKey] = [.co2, .pm25]

    var displayName: String {
        switch self {
        case .co2: return "CO₂"
        case .pm25: return "PM2.5"
        case .pm10: return "PM10"
        case .tvoc: return "TVOC"
        case .temperature: return "温度"
        case .humidity: return "湿度"
        case .formaldehyde: return "甲醛"
        }
    }

    var shortChartLabel: String {
        switch self {
        case .co2: return "CO₂"
        case .pm25: return "PM2.5"
        case .pm10: return "PM10"
        case .tvoc: return "TVOC"
        case .temperature: return "温度"
        case .humidity: return "湿度"
        case .formaldehyde: return "甲醛"
        }
    }

    var defaultUnit: String {
        switch self {
        case .co2: return "ppm"
        case .pm25: return "µg/m³"
        case .pm10: return "µg/m³"
        case .tvoc: return "ppb"
        case .temperature: return "°C"
        case .humidity: return "%"
        case .formaldehyde: return "mg/m³"
        }
    }

    func formatValue(_ value: Double) -> String {
        switch self {
        case .co2, .pm25, .pm10, .tvoc:
            return String(Int(value.rounded()))
        case .temperature, .humidity:
            return String(format: "%.1f", value)
        case .formaldehyde:
            return String(format: "%.3f", value)
        }
    }

    func formatForStatusBar(_ value: Double) -> String {
        switch self {
        case .co2:
            return "CO₂ \(Int(value.rounded()))"
        case .pm25:
            return "PM \(Int(value.rounded()))"
        case .pm10:
            return "PM10 \(Int(value.rounded()))"
        case .tvoc:
            return "TVOC \(Int(value.rounded()))"
        case .temperature:
            return String(format: "%.1f°C", value)
        case .humidity:
            return "\(Int(value.rounded()))%"
        case .formaldehyde:
            return String(format: "HCHO %.2f", value)
        }
    }

    func formatCompactNumber(_ value: Double) -> String {
        switch self {
        case .co2, .pm25, .pm10, .tvoc:
            return String(Int(value.rounded()))
        case .temperature:
            return String(format: "%.1f", value)
        case .humidity:
            return String(Int(value.rounded()))
        case .formaldehyde:
            return String(format: "%.2f", value)
        }
    }

    var dualBarPrefix: String {
        switch self {
        case .co2: return "CO₂ "
        case .pm25: return "PM "
        case .pm10: return "PM10 "
        case .tvoc: return "TVOC "
        case .temperature: return ""
        case .humidity: return ""
        case .formaldehyde: return "HCHO "
        }
    }

    var dualBarSuffix: String {
        switch self {
        case .temperature: return "°C"
        case .humidity: return "%"
        default: return ""
        }
    }
}

enum SensorSlot: Int, CaseIterable {
    case primary = 0
    case secondary = 1
}

enum DualStatusBarMode: String, CaseIterable, Codable {
    case both = "both"
    case average = "average"
    case primaryOnly = "primaryOnly"

    var displayName: String {
        switch self {
        case .both: return "双机并列（如 CO₂ 642/815）"
        case .average: return "双机均值（如 均 CO₂ 728）"
        case .primaryOnly: return "仅显示传感器 1"
        }
    }
}

struct SensorReading: Equatable {
    let key: MetricKey
    let value: Double?
    let valid: Bool
    let received: Bool
    let unit: String
    let ageMs: Int?

    /// 只有当 valid 为 true、received 不为 false 且存在有限数值时才视为可用
    var isUsable: Bool {
        guard valid, received, let v = value, v.isFinite else { return false }
        return true
    }
}

struct AirQualitySnapshot: Equatable {
    let timestamp: Date
    let endpointPath: String
    let deviceHost: String
    let deviceName: String?
    let hardwareModel: String?
    let firmwareVersion: String?
    let rssi: Int?
    let co2WarmupRemaining: Int?
    let formaldehydePresent: Bool?
    let readings: [MetricKey: SensorReading]
    let rawJSON: String

    func usableValue(for key: MetricKey) -> Double? {
        guard let reading = readings[key], reading.isUsable else { return nil }
        return reading.value
    }

    func reading(for key: MetricKey) -> SensorReading? {
        readings[key]
    }
}

enum AirMonitorState: Equatable {
    case loading
    case connected(AirQualitySnapshot)
    case unmatched(endpoint: String, rawJSON: String, timestamp: Date)
    case authRequired(statusCode: Int, endpoint: String, timestamp: Date)
    case offline(reason: String, lastSnapshot: AirQualitySnapshot?, timestamp: Date)

    var latestRawJSON: String? {
        switch self {
        case .connected(let snap):
            return snap.rawJSON
        case .unmatched(_, let raw, _):
            return raw
        case .offline(_, let last, _):
            return last?.rawJSON
        case .loading, .authRequired:
            return nil
        }
    }

    var latestSnapshot: AirQualitySnapshot? {
        switch self {
        case .connected(let snap):
            return snap
        case .offline(_, let last, _):
            return last
        default:
            return nil
        }
    }
}

struct HistorySample {
    let timestamp: Date
    let values: [MetricKey: Double]
}

/// 纯内存环形缓冲区（默认保留最近 1 小时数据，不写磁盘）
final class HistoryRingBuffer {
    private let maxDuration: TimeInterval
    private let maxCapacity: Int
    private var samples: [HistorySample] = []

    init(maxDuration: TimeInterval = 3600, maxCapacity: Int = 720) {
        self.maxDuration = maxDuration
        self.maxCapacity = maxCapacity
    }

    func append(from snapshot: AirQualitySnapshot) {
        var dict: [MetricKey: Double] = [:]
        for key in MetricKey.allCases {
            if let value = snapshot.usableValue(for: key) {
                dict[key] = value
            }
        }
        guard !dict.isEmpty else { return }

        samples.append(HistorySample(timestamp: snapshot.timestamp, values: dict))
        prune(referenceDate: snapshot.timestamp)
    }

    func prune(referenceDate: Date = Date()) {
        let cutoff = referenceDate.addingTimeInterval(-maxDuration)
        if let firstValidIdx = samples.firstIndex(where: { $0.timestamp >= cutoff }) {
            if firstValidIdx > 0 {
                samples.removeFirst(firstValidIdx)
            }
        } else {
            samples.removeAll()
        }
        if samples.count > maxCapacity {
            samples.removeFirst(samples.count - maxCapacity)
        }
    }

    func points(for key: MetricKey) -> [(Date, Double)] {
        samples.compactMap { sample in
            guard let v = sample.values[key] else { return nil }
            return (sample.timestamp, v)
        }
    }

    var count: Int { samples.count }

    func clear() {
        samples.removeAll()
    }
}

struct AppSettings: Equatable {
    static let defaultHost = "192.168.1.100"
    static let defaultPrimaryLabel = "传感器 1"
    static let defaultSecondaryLabel = "传感器 2"
    static let defaultPollInterval: TimeInterval = 10
    static let minPollInterval: TimeInterval = 5
    static let maxPollInterval: TimeInterval = 300
    static let defaultCO2AlertThreshold = 1200

    var deviceHost: String
    var primaryLabel: String
    var dualSensorEnabled: Bool
    var secondaryHost: String
    var secondaryLabel: String
    var dualStatusBarMode: DualStatusBarMode
    var pollInterval: TimeInterval
    var statusBarMetrics: [MetricKey]
    var co2AlertEnabled: Bool
    var co2AlertThreshold: Int

    private enum Keys {
        static let deviceHost = "airmenubar.deviceHost"
        static let primaryLabel = "airmenubar.primaryLabel"
        static let dualSensorEnabled = "airmenubar.dualSensorEnabled"
        static let secondaryHost = "airmenubar.secondaryHost"
        static let secondaryLabel = "airmenubar.secondaryLabel"
        static let dualStatusBarMode = "airmenubar.dualStatusBarMode"
        static let pollInterval = "airmenubar.pollInterval"
        static let statusBarMetrics = "airmenubar.statusBarMetrics"
        static let co2AlertEnabled = "airmenubar.co2AlertEnabled"
        static let co2AlertThreshold = "airmenubar.co2AlertThreshold"
    }

    /// 清洗用户输入的 IP / Host（去掉 http://、https://、尾部路径与空白）
    static func cleanHost(_ raw: String, fallback: String = defaultHost) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return fallback }

        if let range = s.range(of: "://") {
            s = String(s[range.upperBound...])
        }
        if let slashIdx = s.firstIndex(of: "/") {
            s = String(s[..<slashIdx])
        }
        if let queryIdx = s.firstIndex(of: "?") {
            s = String(s[..<queryIdx])
        }
        if let hashIdx = s.firstIndex(of: "#") {
            s = String(s[..<hashIdx])
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? fallback : s
    }

    static func cleanOptionalHost(_ raw: String) -> String {
        cleanHost(raw, fallback: "")
    }

    static func cleanLabel(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    static func clampPollInterval(_ value: TimeInterval) -> TimeInterval {
        min(max(value, minPollInterval), maxPollInterval)
    }

    static func clampCO2Threshold(_ value: Int) -> Int {
        min(max(value, 600), 5000)
    }

    var isDualActive: Bool {
        dualSensorEnabled && !AppSettings.cleanOptionalHost(secondaryHost).isEmpty
    }

    func host(for slot: SensorSlot) -> String {
        switch slot {
        case .primary: return AppSettings.cleanHost(deviceHost)
        case .secondary: return AppSettings.cleanOptionalHost(secondaryHost)
        }
    }

    func label(for slot: SensorSlot) -> String {
        switch slot {
        case .primary: return AppSettings.cleanLabel(primaryLabel, fallback: AppSettings.defaultPrimaryLabel)
        case .secondary: return AppSettings.cleanLabel(secondaryLabel, fallback: AppSettings.defaultSecondaryLabel)
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        let host = cleanHost(defaults.string(forKey: Keys.deviceHost) ?? defaultHost)
        let primaryLbl = cleanLabel(defaults.string(forKey: Keys.primaryLabel) ?? "", fallback: defaultPrimaryLabel)
        let dualEnabled = defaults.bool(forKey: Keys.dualSensorEnabled)
        let secHost = cleanOptionalHost(defaults.string(forKey: Keys.secondaryHost) ?? "")
        let secLbl = cleanLabel(defaults.string(forKey: Keys.secondaryLabel) ?? "", fallback: defaultSecondaryLabel)
        let dualMode = DualStatusBarMode(rawValue: defaults.string(forKey: Keys.dualStatusBarMode) ?? "") ?? .both

        let rawInterval = defaults.object(forKey: Keys.pollInterval) as? Double ?? defaultPollInterval
        let interval = clampPollInterval(rawInterval)

        var metrics = MetricKey.defaultStatusBar
        if let stored = defaults.stringArray(forKey: Keys.statusBarMetrics) {
            let decoded = stored.compactMap { MetricKey(rawValue: $0) }
            if !decoded.isEmpty {
                metrics = decoded
            }
        }

        let alertEnabled = defaults.bool(forKey: Keys.co2AlertEnabled)
        let rawThreshold = defaults.object(forKey: Keys.co2AlertThreshold) as? Int ?? defaultCO2AlertThreshold
        let threshold = clampCO2Threshold(rawThreshold)

        return AppSettings(
            deviceHost: host,
            primaryLabel: primaryLbl,
            dualSensorEnabled: dualEnabled,
            secondaryHost: secHost,
            secondaryLabel: secLbl,
            dualStatusBarMode: dualMode,
            pollInterval: interval,
            statusBarMetrics: metrics,
            co2AlertEnabled: alertEnabled,
            co2AlertThreshold: threshold
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(AppSettings.cleanHost(deviceHost), forKey: Keys.deviceHost)
        defaults.set(AppSettings.cleanLabel(primaryLabel, fallback: AppSettings.defaultPrimaryLabel), forKey: Keys.primaryLabel)
        defaults.set(dualSensorEnabled, forKey: Keys.dualSensorEnabled)
        defaults.set(AppSettings.cleanOptionalHost(secondaryHost), forKey: Keys.secondaryHost)
        defaults.set(AppSettings.cleanLabel(secondaryLabel, fallback: AppSettings.defaultSecondaryLabel), forKey: Keys.secondaryLabel)
        defaults.set(dualStatusBarMode.rawValue, forKey: Keys.dualStatusBarMode)
        defaults.set(AppSettings.clampPollInterval(pollInterval), forKey: Keys.pollInterval)
        let validMetrics = statusBarMetrics.isEmpty ? MetricKey.defaultStatusBar : statusBarMetrics
        defaults.set(validMetrics.map { $0.rawValue }, forKey: Keys.statusBarMetrics)
        defaults.set(co2AlertEnabled, forKey: Keys.co2AlertEnabled)
        defaults.set(AppSettings.clampCO2Threshold(co2AlertThreshold), forKey: Keys.co2AlertThreshold)
    }
}
