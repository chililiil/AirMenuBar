import Foundation

enum ReadingFreshness: Equatable, Sendable {
    case fresh, warmingUp, expired, notReceived, invalid, wrongUnit, missing

    var label: String {
        switch self {
        case .fresh: "正常"
        case .warmingUp: "预热中"
        case .expired: "已过期"
        case .notReceived: "未收到"
        case .invalid: "无效"
        case .wrongUnit: "单位不符"
        case .missing: "缺测"
        }
    }
}

extension AirQualitySnapshot {
    // 设备读数年龄与本机收到响应后的时间分别计算，避免反复收到同一条旧数据时将它当成新样本。
    // 未上报年龄上限的固件使用两个轮询周期再加 5 秒，最低 30 秒。
    private func lifetime(of reading: SensorReading, pollInterval: TimeInterval) -> TimeInterval {
        let connectionLimit = max(30, 2 * AppSettings.clampPollInterval(pollInterval) + 5)
        let deviceLimit = reading.maxAgeMs.map { Double($0) / 1000 } ?? connectionLimit
        return min(connectionLimit, deviceLimit - Double(reading.ageMs ?? 0) / 1000)
    }

    func freshness(for key: MetricKey, at now: Date, pollInterval: TimeInterval) -> ReadingFreshness {
        let warmingUp = key == .co2 && (co2WarmupRemaining ?? 0) > 0
        guard let reading = readings[key] else { return warmingUp ? .warmingUp : .missing }
        let elapsed = now.timeIntervalSince(timestamp)
        if reading.expired || !elapsed.isFinite || elapsed < -1 ||
            elapsed > lifetime(of: reading, pollInterval: pollInterval) { return .expired }
        if warmingUp { return .warmingUp }
        if !reading.received { return .notReceived }
        if !key.accepts(unit: reading.unit) { return .wrongUnit }
        return reading.isUsable ? .fresh : .invalid
    }

    func freshValue(for key: MetricKey, at now: Date, pollInterval: TimeInterval) -> Double? {
        guard freshness(for: key, at: now, pollInterval: pollInterval) == .fresh else { return nil }
        return readings[key]?.value
    }

    // 入库时冻结过期判定。历史图保留当时有效的值，当前界面每次根据时钟重新判断。
    func checkedForMonitoring(at now: Date, pollInterval: TimeInterval) -> Self {
        var result = self
        for (key, reading) in readings where !reading.expired {
            if freshness(for: key, at: now, pollInterval: pollInterval) == .expired {
                result.readings[key]?.expired = true
            }
        }
        return result
    }

    func nextExpiry(after now: Date, pollInterval: TimeInterval) -> Date? {
        var earliest: Date?
        for (key, reading) in readings {
            let state = freshness(for: key, at: now, pollInterval: pollInterval)
            guard state == .fresh || state == .warmingUp else { continue }
            let date = timestamp.addingTimeInterval(lifetime(of: reading, pollInterval: pollInterval))
            if date >= now, date < (earliest ?? .distantFuture) { earliest = date }
        }
        return earliest
    }
}
