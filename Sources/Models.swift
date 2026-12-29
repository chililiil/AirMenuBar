import Darwin
import Foundation

enum AppIdentity {
    static let bundleIdentifier = "local.airmenubar.app"
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? "AirMenuBar"
}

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

    // 图表、菜单栏和告警共用下列单位，不把 °F、mg/m³ 等直接当成 °C、ppm。
    func accepts(unit: String) -> Bool {
        if unit == defaultUnit { return true }
        let normalized = unit.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "μ", with: "µ")
            .replacingOccurrences(of: "³", with: "3")
        switch self {
        case .co2: return normalized == "ppm"
        case .pm25, .pm10: return ["µg/m3", "ug/m3"].contains(normalized)
        case .tvoc: return normalized == "ppb"
        case .temperature: return ["°c", "℃", "c"].contains(normalized)
        case .humidity: return ["%", "%rh"].contains(normalized)
        case .formaldehyde: return normalized == "mg/m3"
        }
    }

    func formatValue(_ value: Double) -> String {
        guard SensorReading.isRepresentable(value) else { return "--" }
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
        guard SensorReading.isRepresentable(value) else { return "--" }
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
        guard SensorReading.isRepresentable(value) else { return "--" }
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
        case .average: return "双机均值（如 均 CO₂ 729）"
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
    var maxAgeMs: Int? = nil
    var expired = false
    var invalidTiming = false

    // 超过 Double 可连续精确表示的整数范围时丢弃，也为均值、坐标轴留出运算余量。
    static func isRepresentable(_ value: Double) -> Bool {
        value.isFinite && abs(value) < 0x1p53
    }

    var isUsable: Bool {
        guard valid, received, !expired, !invalidTiming, let v = value, Self.isRepresentable(v) else { return false }
        return key.accepts(unit: unit)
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
    var readings: [MetricKey: SensorReading]
    let rawJSON: String

    func usableValue(for key: MetricKey) -> Double? {
        if key == .co2, (co2WarmupRemaining ?? 0) > 0 { return nil }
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

    var liveSnapshot: AirQualitySnapshot? {
        if case .connected(let snapshot) = self { return snapshot }
        return nil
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

struct HistorySample: Sendable {
    let timestamp: Date
    // 固定长度避免每次采样为字典分配内存。NaN 仅表示缺测，不参与计算。
    let values: SIMD8<Double>

    init?(snapshot: AirQualitySnapshot) {
        var values = SIMD8<Double>(repeating: .nan)
        var any = false
        for (index, key) in MetricKey.stored.enumerated() {
            if let value = snapshot.usableValue(for: key) {
                values[index] = value
                any = true
            }
        }
        guard any else { return nil }
        timestamp = snapshot.timestamp
        self.values = values
    }
}

/// 纯内存环形缓冲区（默认保留最近 1 小时数据，不写磁盘）
final class HistoryRingBuffer {
    private let maxDuration: TimeInterval
    private let maxCapacity: Int
    private var samples: [HistorySample] = []
    private var head = 0
    private var length = 0

    init(maxDuration: TimeInterval = 3600, maxCapacity: Int = 720) {
        self.maxDuration = maxDuration
        self.maxCapacity = max(0, maxCapacity)
    }

    @discardableResult
    func append(from snapshot: AirQualitySnapshot) -> HistorySample? {
        guard let sample = HistorySample(snapshot: snapshot) else { return nil }
        guard maxCapacity > 0 else { return sample }
        prune(referenceDate: snapshot.timestamp)
        // 首次填充后就地覆盖最旧的点，不为每次轮询移动整段样本。
        if length == maxCapacity {
            head = (head + 1) % maxCapacity
            length -= 1
        }
        let tail = (head + length) % maxCapacity
        if tail == samples.count { samples.append(sample) }
        else { samples[tail] = sample }
        length += 1
        return sample
    }

    func prune(referenceDate: Date = Date()) {
        let cutoff = referenceDate.addingTimeInterval(-maxDuration)
        // 系统时钟回拨时，丢弃时间轴上处于未来的点。
        while length > 0 && samples[(head + length - 1) % maxCapacity].timestamp > referenceDate {
            length -= 1
        }
        while length > 0 && samples[head].timestamp < cutoff {
            head = (head + 1) % maxCapacity
            length -= 1
        }
        if length == 0 { head = 0 }
    }

    func contains(_ key: MetricKey, referenceDate: Date = Date()) -> Bool {
        prune(referenceDate: referenceDate)
        guard let index = MetricKey.stored.firstIndex(of: key) else { return false }
        return (0..<length).contains { samples[(head + $0) % maxCapacity].values[index].isFinite }
    }

    func points(for key: MetricKey, referenceDate: Date = Date()) -> [(Date, Double)] {
        prune(referenceDate: referenceDate)
        guard let index = MetricKey.stored.firstIndex(of: key) else { return [] }
        return (0..<length).compactMap { offset in
            let sample = samples[(head + offset) % maxCapacity]
            let value = sample.values[index]
            return value.isFinite ? (sample.timestamp, value) : nil
        }
    }

    var count: Int {
        prune()
        return length
    }

    func clear() {
        samples.removeAll()
        head = 0
        length = 0
    }
}

struct AppSettings: Equatable {
    // 未配置前仅显示设置提示，不向示例地址轮询。
    static let defaultHost = ""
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
    var smartAlerts = SmartAlertSettings()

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

    /// 支持粘贴设备 HTTP 页面。只解析地址和端口，拒绝凭据及静默降级 HTTPS。
    static func validatedHost(_ raw: String) -> String? {
        var input = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if input.hasPrefix("http://") { input.removeFirst(7) }
        let authority = String(input.prefix { !"/?#".contains($0) })
        guard !authority.isEmpty, !authority.hasSuffix(":"),
              authority.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-:[]".contains($0)) }),
              let parts = URLComponents(string: "http://\(authority)"),
              var host = parts.host, !host.isEmpty else { return nil }

        if host.hasPrefix("[") && host.hasSuffix("]") {
            var address = in6_addr()
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1,
                  inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            host = "[" + String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) + "]"
        } else {
            if host.hasSuffix(".") { host.removeLast() }
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard host.count <= 253, labels.allSatisfy({
                (1...63).contains($0.count) && $0.first != "-" && $0.last != "-"
            }) else { return nil }
            if host.allSatisfy({ $0.isNumber || $0 == "." }) {
                var address = in_addr()
                guard labels.allSatisfy({ $0.count == 1 || $0.first != "0" }),
                      inet_pton(AF_INET, host, &address) == 1 else { return nil }
            }
        }
        // URLComponents 对超出 Int 的端口会返回 nil，不能误当作未指定端口。
        guard let port = parts.port else {
            return authority.contains(":") && !authority.hasSuffix("]") ? nil : host
        }
        guard (1...65535).contains(port) else { return nil }
        return port == 80 ? host : "\(host):\(port)"
    }

    static func cleanHost(_ raw: String) -> String {
        validatedHost(raw) ?? defaultHost
    }

    static func cleanLabel(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    static func clampPollInterval(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return defaultPollInterval }
        return min(max(value, minPollInterval), maxPollInterval)
    }

    static func clampCO2Threshold(_ value: Int) -> Int {
        min(max(value, 600), 5000)
    }

    var isDualActive: Bool {
        guard dualSensorEnabled, let primary = Self.validatedHost(deviceHost),
              let secondary = Self.validatedHost(secondaryHost) else { return false }
        return primary != secondary
    }

    func host(for slot: SensorSlot) -> String {
        switch slot {
        case .primary: return AppSettings.cleanHost(deviceHost)
        case .secondary: return AppSettings.cleanHost(secondaryHost)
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
        let secHost = cleanHost(defaults.string(forKey: Keys.secondaryHost) ?? "")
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
            dualSensorEnabled: dualEnabled && !host.isEmpty && !secHost.isEmpty && host != secHost,
            secondaryHost: secHost,
            secondaryLabel: secLbl,
            dualStatusBarMode: dualMode,
            pollInterval: interval,
            statusBarMetrics: metrics,
            co2AlertEnabled: alertEnabled,
            co2AlertThreshold: threshold,
            smartAlerts: SmartAlertSettings.load(from: defaults)
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(AppSettings.cleanHost(deviceHost), forKey: Keys.deviceHost)
        defaults.set(AppSettings.cleanLabel(primaryLabel, fallback: AppSettings.defaultPrimaryLabel), forKey: Keys.primaryLabel)
        defaults.set(isDualActive, forKey: Keys.dualSensorEnabled)
        defaults.set(AppSettings.cleanHost(secondaryHost), forKey: Keys.secondaryHost)
        defaults.set(AppSettings.cleanLabel(secondaryLabel, fallback: AppSettings.defaultSecondaryLabel), forKey: Keys.secondaryLabel)
        defaults.set(dualStatusBarMode.rawValue, forKey: Keys.dualStatusBarMode)
        defaults.set(AppSettings.clampPollInterval(pollInterval), forKey: Keys.pollInterval)
        let validMetrics = statusBarMetrics.isEmpty ? MetricKey.defaultStatusBar : statusBarMetrics
        defaults.set(validMetrics.map { $0.rawValue }, forKey: Keys.statusBarMetrics)
        defaults.set(co2AlertEnabled, forKey: Keys.co2AlertEnabled)
        defaults.set(AppSettings.clampCO2Threshold(co2AlertThreshold), forKey: Keys.co2AlertThreshold)
        smartAlerts.save(to: defaults)
    }
}
