import Darwin
import Foundation

// 当前测试进程的物理内存占用指标，包含 Swift 运行时和分配器。与磁盘物理写入量无关。
private func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    precondition(result == KERN_SUCCESS)
    return info.phys_footprint
}

@MainActor
func benchmarkHistory() {
    let domain = "AirMenuBar.benchmark.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    let root = FileManager.default.temporaryDirectory.appending(path: domain, directoryHint: .isDirectory)
    defer {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: domain)
    }
    let file = root.appending(path: "history-v1.bin")
    let archive = HistoryArchive(fileURL: file, defaults: defaults)
    var settings = AppSettings.load(from: defaults)
    settings.deviceHost = "a.invalid"
    settings.secondaryHost = "b.invalid"
    settings.dualSensorEnabled = true
    let hosts = [settings.deviceHost, settings.secondaryHost]
    let rings = [HistoryRingBuffer(), HistoryRingBuffer()]
    let readings = sampleSnapshot(#"{"co2":750,"pm25":5,"pm10":9,"tvoc":143,"temperature":22.5,"humidity":65,"hcho":{"value":0.046,"valid":true}}"#).readings
    let base = 1_700_000_000 / 3600 * 3600
    let days = 31
    let seconds = days * 86400
    let now = Date(timeIntervalSince1970: Double(base + seconds - 1))
    let startMemory = footprint()
    var dayOneMemory: UInt64 = 0
    for hour in 0..<(24 * days) {
        autoreleasepool {
            for offset in stride(from: 0, to: 3600, by: 5) {
                let timestamp = Date(timeIntervalSince1970: Double(base + hour * 3600 + offset))
                archive.rotateIfNeeded(at: timestamp)
                for slot in SensorSlot.allCases {
                    let host = hosts[slot.rawValue]
                    let snapshot = AirQualitySnapshot(timestamp: timestamp, endpointPath: "fixture", deviceHost: host,
                        deviceName: nil, hardwareModel: nil, firmwareVersion: nil, rssi: nil, co2WarmupRemaining: nil,
                        formaldehydePresent: true, readings: readings, rawJSON: "")
                    let sample = rings[slot.rawValue].append(from: snapshot)!
                    archive.record(sample, host: host, slot: slot)
                }
            }
        }
        if hour == 23 { dayOneMemory = footprint() }
    }
    archive.flush(now: now)
    let finalMemory = footprint()
    let perDay = archive.writeCount / days
    print("双机采样 \(seconds / 5 * 2) 次，历史写入 \(archive.writeCount) 次（平均 \(perDay) 次/天，\(perDay * HistoryHour.byteCount) 字节/天）")
    check(archive.writeCount == 24 * days && !archive.dirty && archive.warning == nil, "持续运行每小时只写一页")
    for ring in rings {
        check(ring.points(for: .temperature, referenceDate: now).count == 720, "每台设备仅保留最近 720 个原始样本")
    }
    do {
        let attributes = try file.resourceValues(forKeys: [.fileSizeKey, .fileAllocatedSizeKey])
        print("历史文件逻辑大小 \(attributes.fileSize ?? -1) 字节，文件系统报告分配 \(attributes.fileAllocatedSize ?? -1) 字节")
        check(attributes.fileSize == 721 * 4096, "超过 30 天循环复用空间")
        let query = archive.query(range: .month, settings: settings, now: now)
        let report = try query.report()
        let reportMemory = footprint()
        check(report.rowCount == 2 * 30 * 288, "30 天双机历史完整且无重复")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let writes = archive.writeCount
        for daysAgo in 1...28 {
            let day = now.addingTimeInterval(Double(-daysAgo * 86400))
            let daily = try DailyReport(query: query, day: day, slot: daysAgo.isMultiple(of: 2) ? .primary : .secondary,
                                        threshold: 1200, calendar: calendar)
            check(daily.completed == 288 && daily.covered == 288 && daily.attempts == 17280 &&
                  daily.samplingRate == 1 && daily.highCO2Minutes == 0, "完整日报读取 \(daysAgo) 天前的双机按日计数")
        }
        check(archive.writeCount == writes, "连续浏览四周日报不会触发保存")
        for slot in SensorSlot.allCases {
            for metric in MetricKey.stored {
                let series = report.series(for: metric, slot: slot)
                check(series.total.count == 30 * 86400 / 5 && series.coverage == 8640 && series.points.count == 360,
                      "双机月报统计完整 \(slot) \(metric)")
            }
        }
        let csv = root.appending(path: "history.csv")
        let exported = try query.exportCSV(to: csv)
        let exportMemory = footprint()
        check(exported == report.rowCount, "完整月报 CSV 行数一致")
        check(archive.writeCount == 24 * days, "查看与导出未触发额外保存")
        let csvSize = try csv.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
        print("可选 CSV \(exported) 行，\(csvSize) 字节")
        print("测试进程 phys_footprint 字节，每样本步长 \(MemoryLayout<HistorySample>.stride) 字节")
        print("开始 \(startMemory)，第 1 天 \(dayOneMemory)，第 31 天 \(finalMemory)，读月报后 \(reportMemory)，导出后 \(exportMemory)")
    } catch {
        check(false, "历史负载测试出错 \(error)")
    }
}
