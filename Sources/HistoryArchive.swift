import CryptoKit
import Foundation

// v1 的列顺序属于文件格式，不能跟随界面的排序变化。
extension MetricKey {
    static let stored: [MetricKey] = [.co2, .pm25, .pm10, .tvoc, .temperature, .humidity, .formaldehyde]
}

struct HistoryStats: Equatable, Sendable {
    private(set) var count = 0
    private(set) var mean = 0.0
    private(set) var low = 0.0
    private(set) var high = 0.0

    mutating func add(_ value: Double) {
        merge(HistoryStats(count: 1, mean: value, low: value, high: value))
    }

    mutating func merge(_ other: HistoryStats) {
        guard other.count > 0 else { return }
        guard count > 0 else { self = other; return }
        let total = count + other.count
        mean += (other.mean - mean) * Double(other.count) / Double(total)
        count = total
        low = min(low, other.low)
        high = max(high, other.high)
    }
}

struct HistoryBucket: Sendable {
    let device: Data
    var first: Int
    var last: Int
    var columns = Array(repeating: HistoryStats(), count: MetricKey.stored.count)
    var start: Int { first / 300 * 300 }

    static func deviceID(_ host: String) -> Data {
        // 只用于分隔规范化后的设备地址。地址变动会开始一组新历史。
        Data(SHA256.hash(data: Data(host.utf8)).prefix(16))
    }
}

/// 每个实际完成的请求链只计一次。失败的轮询不产生测量点，也不单独触发持久化。
struct PollCount: Sendable {
    let device: Data
    let start: Int
    var attempts = 0
    var valid = 0
}

// 整页替换一个小时。头 16 字节，最多 34 个 118 字节的分桶，末尾 16 字节校验。
// 每列 UInt16 有效样本数和三个 Float32（均值、最小值、最大值），全为小端序。
struct HistoryHour: Sendable {
    static let byteCount = 4096
    static let capacity = 30 * 24 + 1 // 两端都可能是不完整的小时
    static let byteLimit = capacity * byteCount
    static let maxRows = 34
    let number: Int
    var buckets: [HistoryBucket] = []
    private(set) var polls: [PollCount] = []

    mutating func countPoll(device: Data, second: Int, valid: Bool) {
        let start = second / 300 * 300
        if let index = polls.lastIndex(where: { $0.start == start && $0.device == device }) {
            guard polls[index].attempts < Int(UInt16.max) else { return }
            polls[index].attempts += 1
            if valid { polls[index].valid += 1 }
        } else if polls.count < Self.maxRows {
            polls.append(PollCount(device: device, start: start, attempts: 1, valid: valid ? 1 : 0))
        }
    }

    static func offset(_ number: Int) -> UInt64 {
        UInt64(number % capacity * byteCount)
    }

    // 读写使用同一套约束，防止意外打开目录、链接或管道，并限制本版本可接管的文件大小。
    static func openFile(_ url: URL, writing: Bool = false) throws -> FileHandle? {
        let access = writing ? O_WRONLY | O_CREAT : O_RDONLY
        let fd = open(url.path, access | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            if !writing, errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_nlink == 1, info.st_size <= byteLimit else {
            close(fd)
            throw CocoaError(.fileReadCorruptFile)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    mutating func add(_ sample: HistorySample, device: Data) -> Bool {
        let second = Int(sample.timestamp.timeIntervalSince1970)
        guard second >= 0, second / 3600 == number else { return false }
        let start = second / 300 * 300
        let index: Int
        if let existing = buckets.lastIndex(where: { $0.start == start && $0.device == device }) {
            index = existing
        } else {
            // 正常双机至多 24 条，另外 10 条留给同一时间段内更换设备。
            guard buckets.count < Self.maxRows else { return false }
            index = buckets.count
            buckets.append(HistoryBucket(device: device, first: second, last: second))
        }
        buckets[index].first = min(buckets[index].first, second)
        buckets[index].last = max(buckets[index].last, second)
        for i in MetricKey.stored.indices where sample.values[i].isFinite {
            if buckets[index].columns[i].count < Int(UInt16.max) {
                buckets[index].columns[i].add(sample.values[i])
            }
        }
        return true
    }

    func encoded() -> Data {
        var data = Data(capacity: Self.byteCount)
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "AMB1".utf8)
        put(Int64(number))
        put(UInt32(buckets.count))
        for bucket in buckets {
            data.append(bucket.device)
            put(UInt16(bucket.first % 3600))
            put(UInt16(bucket.last % 3600))
            for column in bucket.columns {
                put(UInt16(column.count))
                put(Float(column.mean).bitPattern)
                put(Float(column.low).bitPattern)
                put(Float(column.high).bitPattern)
            }
        }
        // 可选的计数表放在 v1 的零填充区。旧版页没有该表，不能从读数推测轮询次数。
        // 两台设备整小时最多 24 行。极端频繁换机且空间不足时优先保存原有测量数据。
        if !polls.isEmpty, data.count + 4 + polls.count * 21 <= Self.byteCount - 16 {
            data.append(contentsOf: "PC1".utf8)
            put(UInt8(polls.count))
            for row in polls {
                data.append(row.device)
                put(UInt8((row.start % 3600) / 300))
                put(UInt16(row.attempts))
                put(UInt16(row.valid))
            }
        }
        data.count = Self.byteCount - 16
        let digest = SHA256.hash(data: data)
        data.append(contentsOf: digest.prefix(16))
        return data
    }

    static func decode(_ data: Data, number: Int) -> HistoryHour? {
        guard data.count == byteCount, data.prefix(4).elementsEqual("AMB1".utf8),
              SHA256.hash(data: data.prefix(byteCount - 16)).prefix(16).elementsEqual(data.suffix(16)) else { return nil }
        return data.withUnsafeBytes { raw in
            var cursor = 4
            func read<T: FixedWidthInteger>(_ type: T.Type) -> T {
                defer { cursor += MemoryLayout<T>.size }
                return T(littleEndian: raw.loadUnaligned(fromByteOffset: cursor, as: T.self))
            }
            guard read(Int64.self) == number else { return nil }
            let count = Int(read(UInt32.self))
            guard count <= maxRows else { return nil }
            var hour = HistoryHour(number: number)
            hour.buckets.reserveCapacity(count)
            for _ in 0..<count {
                let device = Data(raw[cursor..<(cursor + 16)])
                cursor += 16
                let first = Int(read(UInt16.self))
                let last = Int(read(UInt16.self))
                guard first <= last, last < 3600, first / 300 == last / 300 else { return nil }
                var bucket = HistoryBucket(device: device, first: number * 3600 + first, last: number * 3600 + last)
                for i in MetricKey.stored.indices {
                    let n = Int(read(UInt16.self))
                    let mean = Double(Float(bitPattern: read(UInt32.self)))
                    let low = Double(Float(bitPattern: read(UInt32.self)))
                    let high = Double(Float(bitPattern: read(UInt32.self)))
                    guard low.isFinite, high.isFinite, low <= mean, mean <= high,
                          abs(low) <= 0x1p53, abs(high) <= 0x1p53 else { return nil }
                    bucket.columns[i] = HistoryStats(count: n, mean: mean, low: low, high: high)
                }
                hour.buckets.append(bucket)
            }
            if raw[cursor..<(cursor + 3)].elementsEqual("PC1".utf8) {
                cursor += 3
                let records = Int(read(UInt8.self))
                guard records <= maxRows, cursor + records * 21 <= byteCount - 16 else { return nil }
                hour.polls.reserveCapacity(records)
                for _ in 0..<records {
                    let device = Data(raw[cursor..<(cursor + 16)])
                    cursor += 16
                    let offset = Int(read(UInt8.self))
                    let attempts = Int(read(UInt16.self))
                    let valid = Int(read(UInt16.self))
                    guard offset < 12, attempts > 0, valid <= attempts else { return nil }
                    hour.polls.append(PollCount(device: device, start: number * 3600 + offset * 300, attempts: attempts, valid: valid))
                }
            }
            return hour
        }
    }

    static func read(_ number: Int, from file: FileHandle) throws -> HistoryHour? {
        try file.seek(toOffset: offset(number))
        guard let data = try file.read(upToCount: byteCount) else { return nil }
        return decode(data, number: number)
    }
}

/// 只在主线程更新当前小时。历史查询和导出使用只读快照，绝不为查询提前写盘。
@MainActor
final class HistoryArchive {
    static let preference = "airmenubar.history.enabled"
    let fileURL: URL
    private let defaults: UserDefaults
    private var identities: [SensorSlot: (host: String, token: Data)] = [:]
    private(set) var enabled: Bool
    private(set) var current: HistoryHour?
    private(set) var dirty = false
    private(set) var writeCount = 0
    private(set) var warning: String?
    private var retryAfter = Date.distantPast

    init(fileURL: URL, defaults: UserDefaults) {
        self.fileURL = fileURL
        self.defaults = defaults
        self.enabled = defaults.object(forKey: Self.preference) as? Bool ?? true
    }

    static func local() -> HistoryArchive {
        let parent = URL.applicationSupportDirectory.appending(path: AppIdentity.bundleIdentifier, directoryHint: .isDirectory)
        return HistoryArchive(fileURL: parent.appending(path: "history-v1.bin"), defaults: .standard)
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        if !value { flush() }
        enabled = value
        defaults.set(value, forKey: Self.preference)
    }

    func record(_ sample: HistorySample, host: String, slot: SensorSlot) {
        recordPoll(sample, at: sample.timestamp, host: host, slot: slot)
    }

    func recordPoll(_ sample: HistorySample?, at date: Date, host: String, slot: SensorSlot) {
        guard enabled, !host.isEmpty, date >= retryAfter,
              let seconds = Int(exactly: date.timeIntervalSince1970.rounded(.down)),
              seconds >= 0 else { return }
        let number = seconds / 3600
        if current?.number != number {
            rotateIfNeeded(at: date)
            guard current == nil else { return }
            do {
                if let file = try HistoryHour.openFile(fileURL) {
                    defer { try? file.close() }
                    current = try HistoryHour.read(number, from: file)
                }
                if current == nil { current = HistoryHour(number: number) }
                warning = nil
            } catch {
                retryAfter = date.addingTimeInterval(300)
                warning = "读取历史失败，5 分钟后重试。\(error.localizedDescription)"
                return
            }
        }
        if identities[slot]?.host != host {
            identities[slot] = (host, HistoryBucket.deviceID(host))
        }
        guard let token = identities[slot]?.token else { return }
        current?.countPoll(device: token, second: seconds, valid: sample != nil)
        guard let sample else { return }
        guard current?.add(sample, device: token) == true else {
            warning = "本小时切换设备次数过多，部分历史未记录。"
            return
        }
        dirty = true
    }

    // 由现有轮询触发，离线跨小时也能保存之前的有效值。空小时不写入。
    func rotateIfNeeded(at date: Date) {
        guard enabled, let number = current?.number, date >= retryAfter,
              let seconds = Int(exactly: date.timeIntervalSince1970.rounded(.down)),
              seconds / 3600 != number else { return }
        flush(now: date)
        if !dirty { current = nil }
    }

    func flush(now: Date = Date()) {
        guard enabled, dirty, let current else { return }
        do {
            let folder = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // O_CREAT 不会截断已有历史。整点双机共用一次固定位置的写入。
            guard let file = try HistoryHour.openFile(fileURL, writing: true) else { throw POSIXError(.EIO) }
            try file.seek(toOffset: HistoryHour.offset(current.number))
            try file.write(contentsOf: current.encoded())
            try file.close()
            dirty = false
            writeCount += 1
            retryAfter = .distantPast
            warning = nil
        } catch {
            retryAfter = now.addingTimeInterval(300)
            warning = "历史保存失败，暂缓新记录。\(error.localizedDescription)"
        }
    }

    func clear() throws {
        // 只删除这个文件。若同名路径被意外替换成目录，不递归操作其内容。
        if unlink(fileURL.path) != 0, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        current = nil
        dirty = false
        retryAfter = .distantPast
        warning = nil
    }
}
