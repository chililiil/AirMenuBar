import Foundation

/// 直接从本地历史生成，不另外保存报表。每个 5 分钟段中至少有一次有效采样即为有数据。
struct DailyReport: Sendable {
    struct Column: Sendable {
        var total = HistoryStats()
        var covered = 0
        // 计入前一日 22–23 时与所选日 05–06 时内的有效样本。
        var evening = HistoryStats()
        var morning = HistoryStats()
        var pairedChanges = HistoryStats()

        var nightChange: Double? {
            evening.count > 0 && morning.count > 0 ? morning.mean - evening.mean : nil
        }
        var previousDayChange: Double? {
            pairedChanges.count > 0 ? pairedChanges.mean : nil
        }
    }

    let interval: DateInterval
    let availableFrom: Date
    let through: Date
    let threshold: Int
    let completed: Int
    let nightComplete: Bool
    private(set) var columns = Array(repeating: Column(), count: MetricKey.stored.count)
    private(set) var covered = 0
    private(set) var highCO2 = 0
    private(set) var attempts = 0
    private(set) var validPolls = 0
    var samplingRate: Double? { attempts > 0 ? Double(validPolls) / Double(attempts) : nil }
    var hasData: Bool { columns.contains { $0.total.count > 0 } }
    var missingMinutes: Int { (completed - covered) * 5 }
    var coverage: Double? { completed > 0 ? Double(covered) / Double(completed) : nil }
    var highCO2Minutes: Int? { self[.co2].covered > 0 ? highCO2 * 5 : nil }

    subscript(_ key: MetricKey) -> Column {
        guard let index = MetricKey.stored.firstIndex(of: key) else { return Column() }
        return columns[index]
    }

    // 同一钟点在夏令时结束时可能出现两次。先按本地钟点取平均，再与前日配对一次。
    // 每个指标独立配对，避免不同时段或不同轮询间隔造成的样本量偏差。
    private struct ClockMean {
        var count = 0
        var mean = 0.0
        mutating func add(_ value: Double) {
            count += 1
            mean += (value - mean) / Double(count)
        }
    }

    init(query: HistoryQuery, day: Date, slot: SensorSlot, threshold: Int, calendar: Calendar = .current) throws {
        try Task.checkCancellation()
        guard let span = calendar.dateInterval(of: .day, for: day),
              let previous = calendar.dateInterval(of: .day, for: span.start.addingTimeInterval(-1)) else {
            throw CocoaError(.formatting)
        }
        interval = span
        availableFrom = max(span.start, Date(timeIntervalSince1970: Double(query.start)))
        through = min(query.now, span.end)
        self.threshold = threshold

        let dayStart = Int(span.start.timeIntervalSince1970)
        let doneThrough = Int(through.timeIntervalSince1970) / 300 * 300
        // 当日当前段参加样本统计，但不把正在采集的 5 分钟当作完整时长。
        completed = max(0, (doneThrough - max(dayStart, query.start)) / 300)
        nightComplete = query.now >= span.end || (query.now >= span.start && calendar.component(.hour, from: query.now) >= 6)
        guard through >= availableFrom, query.devices.values.contains(slot) else { return }

        let count = MetricKey.stored.count
        var before = Array(repeating: ClockMean(), count: 288 * count)
        var today = Array(repeating: ClockMean(), count: 288 * count)
        let window = Int(previous.start.timeIntervalSince1970)..<Int(span.end.timeIntervalSince1970)
        var totalAttempts = 0
        var validAttempts = 0
        try query.visit(during: window, polls: { count, sensor in
            guard sensor == slot, count.start >= dayStart, count.start < doneThrough else { return }
            totalAttempts += count.attempts
            validAttempts += count.valid
        }) { row, sensor in
            guard sensor == slot else { return }
            let isSelected = row.start >= dayStart
            let isComplete = row.start < doneThrough
            let local = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: Double(row.start)))
            guard let hour = local.hour, let minute = local.minute else { return }
            let base = (hour * 12 + minute / 5) * count
            var hasSample = false
            for index in MetricKey.stored.indices where row.columns[index].count > 0 {
                let stats = row.columns[index]
                if !isSelected {
                    before[base + index].add(stats.mean)
                    if hour == 22 { columns[index].evening.merge(stats) }
                    continue
                }
                columns[index].total.merge(stats)
                guard isComplete else { continue }
                hasSample = true
                columns[index].covered += 1
                today[base + index].add(stats.mean)
                if nightComplete && hour == 5 { columns[index].morning.merge(stats) }
                if MetricKey.stored[index] == .co2 && stats.mean >= Double(threshold) { highCO2 += 1 }
            }
            if hasSample { covered += 1 }
        }
        attempts = totalAttempts
        validPolls = validAttempts
        for index in today.indices where before[index].count > 0 && today[index].count > 0 {
            columns[index % count].pairedChanges.add(today[index].mean - before[index].mean)
        }
    }
}
