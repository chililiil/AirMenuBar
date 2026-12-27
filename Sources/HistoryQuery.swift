import Foundation

enum HistoryRange: Int, CaseIterable, Sendable {
    case day = 1, week = 7, month = 30

    var title: String { self == .day ? "24 小时" : "\(rawValue) 天" }
    var bucketCount: Int { rawValue * 288 }

    /// 只为屏幕聚合，导出始终保留 5 分钟粒度。
    var step: Int {
        switch self {
        case .day: return 300
        case .week: return 1800
        case .month: return 7200
        }
    }

    var stepTitle: String {
        switch self {
        case .day: return "5 分钟"
        case .week: return "30 分钟"
        case .month: return "2 小时"
        }
    }
}

struct HistorySeries: Sendable {
    let total: HistoryStats
    let points: [(Date, Double)]
    let coverage: Int
}

/// 固定大小的屏幕数据。30 天视图每台设备每列最多 360 个点。
struct HistoryReport: Sendable {
    let range: HistoryRange
    let start: Int
    private let groups: Int
    private var samples: [HistoryStats]
    private var coverage: [Int]
    private(set) var rowCount = 0

    init(range: HistoryRange, start: Int) {
        self.range = range
        self.start = start
        groups = range.bucketCount * 300 / range.step
        let columns = MetricKey.stored.count * SensorSlot.allCases.count
        samples = Array(repeating: HistoryStats(), count: columns * groups)
        coverage = Array(repeating: 0, count: columns)
    }

    mutating func append(_ row: HistoryBucket, slot: SensorSlot) {
        let group = (row.start - start) / range.step
        guard (0..<groups).contains(group) else { return }
        rowCount += 1
        for i in row.columns.indices where row.columns[i].count > 0 {
            let column = slot.rawValue * MetricKey.stored.count + i
            samples[column * groups + group].merge(row.columns[i])
            coverage[column] += 1
        }
    }

    func series(for metric: MetricKey, slot: SensorSlot) -> HistorySeries {
        guard let index = MetricKey.stored.firstIndex(of: metric) else {
            return HistorySeries(total: HistoryStats(), points: [], coverage: 0)
        }
        let column = slot.rawValue * MetricKey.stored.count + index
        var total = HistoryStats()
        var points: [(Date, Double)] = []
        for i in 0..<groups {
            let stats = samples[column * groups + i]
            guard stats.count > 0 else { continue }
            total.merge(stats)
            let timestamp = Date(timeIntervalSince1970: Double(start + i * range.step))
            points.append((timestamp, stats.mean))
        }
        return HistorySeries(total: total, points: points, coverage: coverage[column])
    }
}

extension HistoryArchive {
    func query(range: HistoryRange, settings: AppSettings, now: Date = Date()) -> HistoryQuery {
        var devices: [Data: SensorSlot] = [:]
        for slot in SensorSlot.allCases where slot == .primary || settings.isDualActive {
            let host = settings.host(for: slot)
            if !host.isEmpty { devices[HistoryBucket.deviceID(host)] = slot }
        }
        return HistoryQuery(fileURL: fileURL, pending: current, devices: devices, range: range, now: now)
    }
}

struct HistoryQuery: Sendable {
    let fileURL: URL
    let pending: HistoryHour?
    let devices: [Data: SensorSlot]
    let range: HistoryRange
    let now: Date

    private var end: Int { max(0, Int(now.timeIntervalSince1970)) }
    var start: Int { (end / 300 + 1 - range.bucketCount) * 300 }

    // 每次只读一页。若本小时已有未提交内容，整页使用查询开始时的内存快照，避免重复统计。
    func visit(during interval: Range<Int>? = nil, polls: ((PollCount, SensorSlot) -> Void)? = nil,
               _ receive: (HistoryBucket, SensorSlot) throws -> Void) throws {
        // 日报只需读所选自然日和前一日，且不能突破滚动保留窗口。
        let lower = max(start, interval?.lowerBound ?? start)
        let upper = min(end + 1, interval?.upperBound ?? (end + 1))
        guard !devices.isEmpty, lower < upper, upper > 0 else { return }
        let file = try HistoryHour.openFile(fileURL)
        defer { try? file?.close() }
        if file == nil && pending == nil { return }
        for number in max(0, lower / 3600)...((upper - 1) / 3600) {
            try Task.checkCancellation()
            try autoreleasepool {
                let hour: HistoryHour?
                if pending?.number == number {
                    hour = pending
                } else {
                    hour = try file.flatMap { try HistoryHour.read(number, from: $0) }
                }
                guard let hour else { return }
                if let polls, !hour.buckets.isEmpty {
                    for count in hour.polls where count.start >= lower && count.start + 300 <= upper {
                        if let slot = devices[count.device] { polls(count, slot) }
                    }
                }
                for row in hour.buckets.sorted(by: { $0.first < $1.first }) {
                    guard row.start >= lower, row.last < upper, let slot = devices[row.device] else { continue }
                    try receive(row, slot)
                }
            }
        }
    }

    func report() throws -> HistoryReport {
        var report = HistoryReport(range: range, start: start)
        try visit { report.append($0, slot: $1) }
        return report
    }

    /// CSV 的设备列为当前的 1 / 2 号槽位，不写主机地址或用户自填名称。
    func exportCSV(to url: URL) throws -> Int {
        guard url.isFileURL, url.pathExtension.lowercased() == "csv" else { throw CocoaError(.fileWriteInvalidFileName) }
        let temporary = url.deletingLastPathComponent().appending(path: ".airmenubar-\(UUID().uuidString).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { unlink(temporary.path) }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let columns = ["co2_ppm", "pm25_ug_m3", "pm10_ug_m3", "tvoc_ppb", "temperature_c", "humidity_pct", "hcho_mg_m3"]
        let header = ["bucket_start_utc", "sensor", "first_sample_utc", "last_sample_utc"] +
            columns.flatMap { key in ["mean", "min", "max", "count"].map { "\(key)_\($0)" } }
        var buffer = Data((header.joined(separator: ",") + "\r\n").utf8)
        var rows = 0
        func date(_ second: Int) -> String {
            formatter.string(from: Date(timeIntervalSince1970: Double(second)))
        }
        func number(_ value: Double) -> String {
            // 传感器精度内保留六位小数，固定小数点，去掉尾随零。
            let rounded = (value * 1_000_000).rounded() / 1_000_000
            if let integer = Int(exactly: rounded) { return String(integer) }
            return String(rounded)
        }
        try visit { row, slot in
            var fields = [date(row.start), String(slot.rawValue + 1), date(row.first), date(row.last)]
            for stat in row.columns {
                if stat.count > 0 {
                    fields += [number(stat.mean), number(stat.low), number(stat.high), String(stat.count)]
                } else {
                    fields += ["", "", "", "0"]
                }
            }
            buffer.append(contentsOf: (fields.joined(separator: ",") + "\r\n").utf8)
            rows += 1
            if buffer.count >= 64 * 1024 {
                try file.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        guard rows > 0 else { return 0 }
        if !buffer.isEmpty { try file.write(contentsOf: buffer) }
        try file.close()
        try Task.checkCancellation()
        if rename(temporary.path, url.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return rows
    }
}
