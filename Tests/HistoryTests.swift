import Foundation

@MainActor
func testHistory() {
    let liveURL = HistoryArchive.local().fileURL
    check(liveURL.deletingLastPathComponent().lastPathComponent == "local.airmenubar.app" &&
          liveURL.lastPathComponent == "history-v1.bin", "正式应用历史只使用正式版目录")
    let domain = "AirMenuBar.history-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: domain, directoryHint: .isDirectory)
    defer {
        try? manager.removeItem(at: root)
        defaults.removePersistentDomain(forName: domain)
    }
    var settings = AppSettings.load(from: defaults)
    settings.deviceHost = "one.invalid"
    settings.secondaryHost = "two.invalid"
    settings.dualSensorEnabled = true
    let file = root.appending(path: "history-v1.bin")
    let csv = root.appending(path: "readings.csv")
    let base = 1_700_000_000 / 3600 * 3600
    func date(_ offset: Int) -> Date { Date(timeIntervalSince1970: Double(base + offset)) }
    func sample(_ offset: Int, _ json: String) -> HistorySample {
        HistorySample(snapshot: sampleSnapshot(json, date: date(offset)))!
    }
    let first = sample(10, #"{"co2":600,"pm25":0,"temperature":-2.5,"hcho":{"valid":true,"value":0.046}}"#)
    let second = sample(15, #"{"co2":900,"pm25":3,"temperature":{"value":40,"unit":"°F"}}"#)
    let other = sample(20, #"{"co2":1110,"pm25":10}"#)
    let zero = sample(300, #"{"co2":0}"#)
    let a = settings.deviceHost, b = settings.secondaryHost
    var archive = HistoryArchive(fileURL: file, defaults: defaults)
    func query(_ seconds: Int, _ range: HistoryRange = .day) -> HistoryQuery {
        archive.query(range: range, settings: settings, now: date(seconds))
    }
    func load(_ offset: Int, _ range: HistoryRange = .day) throws -> HistoryReport {
        try query(offset, range).report()
    }
    do {
        check(HistorySample(snapshot: sampleSnapshot(#"{"sensors":{"co2":{"value":321,"valid":false}}}"#)) == nil,
              "空样本不进入内存或持久化历史")
        let empty = try load(0)
        check(archive.enabled && empty.rowCount == 0 && !manager.fileExists(atPath: root.path), "查看空历史不创建文件夹")
        archive.record(first, host: a, slot: .primary)
        archive.record(second, host: a, slot: .primary)
        archive.record(other, host: b, slot: .secondary)
        archive.record(zero, host: a, slot: .primary)
        archive.rotateIfNeeded(at: date(3599))
        check(archive.dirty && archive.writeCount == 0 && !manager.fileExists(atPath: root.path), "每次采样只更新内存")
        let pending = try load(400)
        let primary = pending.series(for: .co2, slot: .primary)
        check(pending.rowCount == 3 && primary.coverage == 2 && primary.total.count == 3, "五分钟双机分桶")
        check(primary.points.map(\.1) == [750, 0] && primary.total.mean == 500, "按有效样本数加权，零值有效")
        check(primary.total.low == 0 && primary.total.high == 900, "最低和最高值来自原始读数")
        check(pending.series(for: .temperature, slot: .primary).total.mean == -2.5, "负温度有效且不混入华氏读数")
        check(pending.series(for: .temperature, slot: .primary).total.count == 1, "无效单位逐列剔除")
        check(pending.series(for: .co2, slot: .secondary).total.mean == 1110, "两台设备独立汇总")
        check(pending.series(for: .pm10, slot: .secondary).coverage == 0, "缺失值不占覆盖时段")
        let month = try load(400, .month)
        check(month.series(for: .co2, slot: .primary).total == primary.total, "30 天合并不改变统计结果")
        let earlier = try load(299)
        check(earlier.rowCount == 2, "系统时钟回拨后不向过去展示未来时段")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let rows = try query(400).exportCSV(to: csv)
        let text = try String(contentsOf: csv, encoding: .utf8)
        let lines = text.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        check(rows == 3 && lines.count == 4 && !text.contains("invalid"), "导出包括尚未写入的五分钟数据，不含地址")
        check(lines.allSatisfy { $0.components(separatedBy: ",").count == 32 }, "CSV 每行列数与标题一致")
        check(lines[1].contains("Z,1,") && lines[1].contains(",750,600,900,2,1.5,0,3,2,") &&
              lines[1].contains(",,,0,") && lines[2].contains("Z,2,"), "UTC 时间、设备、均值、极值、计数与缺测格式")
        check(archive.writeCount == 0 && !manager.fileExists(atPath: file.path), "查看和导出不会触发历史写入")
        let oldRows = try query(-3600).exportCSV(to: csv)
        let unchanged = try String(contentsOf: csv, encoding: .utf8)
        check(oldRows == 0 && unchanged == text, "无数据不覆盖目标 CSV")
        do {
            _ = try query(400).exportCSV(to: file)
            check(false, "拒绝覆盖二进制历史")
        } catch { check(!manager.fileExists(atPath: file.path), "只允许 CSV 后缀") }

        archive.rotateIfNeeded(at: date(3600))
        archive.rotateIfNeeded(at: date(7200))
        archive.flush()
        check(archive.writeCount == 1 && !archive.dirty && archive.current == nil, "整点只写一次，空小时和重复退出不写")
        let saved = try Data(contentsOf: file)
        let offset = Int(HistoryHour.offset(base / 3600))
        check(saved.count == offset + 4096 && saved.count <= HistoryHour.byteLimit, "定位写入固定长度的一页")
        check(saved.range(of: Data(a.utf8)) == nil, "历史不包含明文设备地址")
        let permissions = try manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        check(permissions?.intValue == 0o600, "新历史仅当前用户可读写")
        var page = saved.subdata(in: offset..<(offset + 4096))
        check(HistoryHour.decode(page, number: base / 3600 + HistoryHour.capacity) == nil, "循环复用位置不会读到过期页")
        check(HistoryHour.decode(Data(page.prefix(3000)), number: base / 3600) == nil, "拒绝截断页")
        page[128] ^= 1
        check(HistoryHour.decode(page, number: base / 3600) == nil, "拒绝校验失败的页")

        archive = HistoryArchive(fileURL: file, defaults: defaults)
        let restored = try load(400)
        check(restored.series(for: .co2, slot: .primary).total == primary.total, "重启后从文件恢复")
        check(abs(restored.series(for: .formaldehyde, slot: .primary).total.mean - 0.046) < 0.000001,
              "甲醛保留传感器精度")
        archive.record(sample(40, #"{"co2":300}"#), host: a, slot: .primary)
        let merged = try load(400)
        check(merged.rowCount == 3 && merged.series(for: .co2, slot: .primary).total.count == 4,
              "同一小时内重启可续写，内存页不与磁盘重复统计")
        settings.deviceHost = "third.invalid"
        let changed = try load(400)
        check(changed.series(for: .co2, slot: .primary).points.isEmpty, "更换设备不会继承前者读数")
        settings.deviceHost = "http://TWO.INVALID:80/"
        settings.secondaryHost = a
        let swapped = try load(400)
        check(swapped.series(for: .co2, slot: .primary).total.mean == 1110 &&
              swapped.series(for: .co2, slot: .secondary).total.count == 4, "重排槽位按规范化地址跟随设备")
        settings.deviceHost = a
        settings.secondaryHost = b
        settings.dualSensorEnabled = false
        let single = try load(400)
        check(single.rowCount == 2, "隐藏未启用的设备")
        archive.setEnabled(false)
        archive.setEnabled(false)
        check(archive.writeCount == 1 && !archive.dirty, "关闭时仅补写一次")
        archive = HistoryArchive(fileURL: file, defaults: defaults)
        archive.record(first, host: a, slot: .primary)
        archive.rotateIfNeeded(at: date(7200))
        archive.flush()
        let disabled = try load(400)
        check(!archive.enabled && archive.writeCount == 0 && disabled.rowCount == 2, "仅内存模式在重启后保留，不改旧历史")
        let elapsed = try load(30 * 86400 + 300, .month)
        check(elapsed.rowCount == 0, "停用后也不显示过期数据")
        try archive.clear()
        archive.record(first, host: a, slot: .primary)
        archive.flush()
        check(!manager.fileExists(atPath: file.path) && manager.fileExists(atPath: csv.path), "仅内存模式清除后不再创建文件，导出保留")
        archive.setEnabled(true)
        archive.record(first, host: a, slot: .primary)
        try archive.clear()
        archive.flush()
        check(!archive.dirty && archive.current == nil && !manager.fileExists(atPath: file.path), "清除未提交页后退出不复活")
        try manager.createSymbolicLink(at: file, withDestinationURL: csv)
        archive.record(first, host: a, slot: .primary)
        check(archive.warning != nil && archive.current == nil, "不顺着符号链接读取其它文件")
        try archive.clear()
        let savedCSV = try String(contentsOf: csv, encoding: .utf8)
        check(savedCSV == text, "清除符号链接保留它指向的文件")
        archive.record(first, host: a, slot: .primary)
        try manager.linkItem(at: csv, to: file)
        archive.flush(now: date(10))
        let linkedCSV = try String(contentsOf: csv, encoding: .utf8)
        check(archive.warning != nil && linkedCSV == text, "拒绝向硬链接指向的文件写入")
        try archive.clear()
        archive.record(first, host: a, slot: .primary)
        try manager.createDirectory(at: file, withIntermediateDirectories: true)
        archive.rotateIfNeeded(at: date(3600))
        check(archive.warning != nil && archive.dirty && archive.writeCount == 0, "无法保存时有提示且保留待写页")
        do {
            try archive.clear()
            check(false, "清除不能递归删除同名目录")
        } catch { check(manager.fileExists(atPath: file.path), "目录保护生效") }
        try manager.removeItem(at: file)
        archive.rotateIfNeeded(at: date(3650))
        check(archive.writeCount == 0, "失败后避免逐轮重试")
        archive.rotateIfNeeded(at: date(3900))
        check(archive.writeCount == 1 && archive.warning == nil && !archive.dirty, "恢复后成功保存并撤销告警")
        archive.record(sample(3900, #"{"co2":530}"#), host: a, slot: .primary)
        archive.flush()
        let handle = try FileHandle(forWritingTo: file)
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: page)
        try handle.close()
        archive = HistoryArchive(fileURL: file, defaults: defaults)
        let recovered = try load(7200)
        check(recovered.rowCount == 1 && recovered.series(for: .co2, slot: .primary).total.mean == 530,
              "单小时坏页不影响下一小时")
        try archive.clear()

        for i in 0...HistoryHour.maxRows {
            archive.record(first, host: "host\(i).invalid", slot: .primary)
        }
        check(archive.warning != nil && archive.current?.buckets.count == 34, "极端频繁换机不能破坏固定页长")
        let full = archive.current!.encoded()
        check(full.count == HistoryHour.byteCount && HistoryHour.decode(full, number: base / 3600)?.buckets.count == 34,
              "满页仍可解码")
        try archive.clear()

        settings.save(to: defaults)
        let client = MonitorClientStub()
        var clock = date(30)
        let monitor = MonitorController(primaryClient: client, secondaryClient: MonitorClientStub(), defaults: defaults,
                                        notifications: nil, workspace: NotificationCenter(), archive: archive, now: { clock })
        monitor.start()
        client.respond(.snapshot(sampleSnapshot(#"{"co2":610}"#, date: clock, host: a)))
        drainMonitorCallbacks()
        check(archive.dirty && !manager.fileExists(atPath: file.path), "监测回调复用原始有效样本")
        clock = date(3800)
        monitor.refreshNow()
        client.respond(.failure(reason: "模拟断线"))
        drainMonitorCallbacks()
        let offline = try load(4000)
        check(!archive.dirty && archive.writeCount == 1 && offline.rowCount == 1, "离线跨整点也补存最后记录，不延用旧值")
    } catch {
        check(false, "历史记录测试出错 \(error)")
    }
}
