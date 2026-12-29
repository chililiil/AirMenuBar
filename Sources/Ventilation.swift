import Foundation

/// 留下比较所需的读数和时间，不持有原始报文、历史缓冲区或设备连接。
struct ComparisonSample {
    struct Value {
        let number: Double
        let sampledAt: Date
        let usesReceiptTime: Bool
    }

    private(set) var values: [MetricKey: Value] = [:]
    private(set) var reasons: [MetricKey: String] = [:]
    var receivedAt: Date?
    var status: String

    init(state: AirMonitorState, host: String, now: Date, interval: TimeInterval) {
        guard !host.isEmpty else { status = "未配置"; return }
        switch state {
        case .loading: status = "连接中"
        case .authRequired: status = "需鉴权"
        case .offline: status = "离线"
        case .unmatched: status = "未匹配"
        case .connected(let snapshot):
            guard snapshot.deviceHost == host else { status = "设备已变更"; return }
            receivedAt = snapshot.timestamp
            for key in MetricKey.allCases {
                if let value = snapshot.freshValue(for: key, at: now, pollInterval: interval) {
                    let age = snapshot.reading(for: key)?.ageMs
                    let date = snapshot.timestamp.addingTimeInterval(-Double(age ?? 0) / 1000)
                    values[key] = Value(number: value, sampledAt: date, usesReceiptTime: age == nil)
                } else {
                    reasons[key] = snapshot.freshness(for: key, at: now, pollInterval: interval).label
                }
            }
            status = values.isEmpty ? "暂无有效读数" : "在线"
        }
    }

    @MainActor
    init(_ controller: MonitorController, slot: SensorSlot, now: Date) {
        self.init(state: controller.state(for: slot), host: controller.settings.host(for: slot),
                  now: now, interval: controller.settings.pollInterval)
    }
}

/// 双机固定为 1 号减 2 号。通风固定为结束减开始，并且终点必须来自开始操作后的采样。
enum ComparisonMode {
    case devices(tolerance: TimeInterval)
    case ventilation(startedAt: Date)

    static func devices(interval: TimeInterval) -> Self {
        .devices(tolerance: min(30, AppSettings.clampPollInterval(interval) / 2))
    }

    func compare(_ first: ComparisonSample, _ second: ComparisonSample, key: MetricKey) -> ComparisonResult {
        guard let a = first.values[key], let b = second.values[key] else { return .missing }
        let difference: Double
        let gap = b.sampledAt.timeIntervalSince(a.sampledAt)
        switch self {
        case .devices(let tolerance):
            guard abs(gap) <= tolerance else { return .outOfSync(gap: abs(gap)) }
            difference = a.number - b.number
        case .ventilation(let startedAt):
            guard b.sampledAt > startedAt, gap > 0 else { return .waiting }
            difference = b.number - a.number
        }
        guard SensorReading.isRepresentable(difference) else { return .missing }
        return .delta(difference, gap: abs(gap))
    }
}

enum ComparisonResult: Equatable {
    case delta(Double, gap: TimeInterval)
    case outOfSync(gap: TimeInterval)
    case waiting
    case missing

    var hasDelta: Bool {
        if case .delta = self { return true }
        return false
    }

    static func signed(_ value: Double, for key: MetricKey) -> String {
        guard SensorReading.isRepresentable(value) else { return "—" }
        let text = key.formatValue(abs(value))
        let sign = text == key.formatValue(0) ? "" : (value > 0 ? "+" : "−")
        return sign + text + (key == .humidity ? " 个百分点" : "")
    }
}

@MainActor
final class VentilationSession {
    struct Start {
        let slot: SensorSlot
        let host: String
        let name: String
        let date: Date
        let sample: ComparisonSample

        func canCompare(with current: ComparisonSample) -> Bool {
            let mode = ComparisonMode.ventilation(startedAt: date)
            return MetricKey.allCases.contains { mode.compare(sample, current, key: $0).hasDelta }
        }
    }

    enum State {
        case idle
        case running(Start)
        case finished(Start, Date, ComparisonSample)
        case interrupted(Start, String)
    }

    private(set) var state: State = .idle
    private(set) var hadGap = false
    private var lastUpdate: Date = .distantPast

    @discardableResult
    func start(controller: MonitorController, slot: SensorSlot, at now: Date = Date()) -> Bool {
        guard case .idle = state, slot == .primary || controller.settings.isDualActive else { return false }
        let sample = ComparisonSample(controller, slot: slot, now: now)
        guard !sample.values.isEmpty else { return false }
        lastUpdate = now
        state = .running(Start(slot: slot, host: controller.settings.host(for: slot),
                               name: controller.settings.label(for: slot), date: now, sample: sample))
        return true
    }

    // 由现有状态变化回调触发。记录中关闭窗口也要识别设备切换，以免 A → B → A 混入旧数据。
    func update(controller: MonitorController, at now: Date = Date()) {
        guard case .running(let start) = state else { return }
        guard now >= lastUpdate else {
            state = .interrupted(start, "系统时间回退，无法确认记录时长")
            return
        }
        lastUpdate = now
        guard (start.slot == .primary || controller.settings.isDualActive),
              controller.settings.host(for: start.slot) == start.host else {
            state = .interrupted(start, "原设备已停用或地址已变更")
            return
        }
        guard let snapshot = controller.state(for: start.slot).liveSnapshot else {
            hadGap = true
            return
        }
        if snapshot.deviceHost != start.host {
            state = .interrupted(start, "读数来自其他设备")
        }
    }

    @discardableResult
    func finish(controller: MonitorController, at now: Date = Date()) -> Bool {
        update(controller: controller, at: now)
        guard case .running(let start) = state else { return false }
        let end = ComparisonSample(controller, slot: start.slot, now: now)
        guard start.canCompare(with: end) else { return false }
        state = .finished(start, now, end)
        return true
    }

    func reset() {
        state = .idle
        hadGap = false
    }
}
