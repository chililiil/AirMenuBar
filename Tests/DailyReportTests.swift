import AppKit

@MainActor
private func withDailyFixture(_ run: @MainActor (HistoryArchive, AppSettings, UserDefaults) throws -> Void) {
    let domain = "AirMenuBar.report-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    let root = FileManager.default.temporaryDirectory.appending(path: domain, directoryHint: .isDirectory)
    defer {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: root)
    }
    var settings = AppSettings.load(from: defaults)
    settings.deviceHost = "desk.invalid"
    settings.dualSensorEnabled = true
    settings.secondaryHost = "window.invalid"
    let archive = HistoryArchive(fileURL: root.appending(path: "history-v1.bin"), defaults: defaults)
    do { try run(archive, settings, defaults) }
    catch { check(false, "日报测试出错 \(error)") }
}

@MainActor
func testDailyReport() {
    withDailyFixture { archive, settings, _ in
        let iso = ISO8601DateFormatter()
        func date(_ stamp: String) -> Date { iso.date(from: stamp)! }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = date("2026-12-27T00:00:00Z")
        func at(_ minute: Int) -> Date { start.addingTimeInterval(Double(minute) * 60) }
        @MainActor func record(_ time: Date, _ json: String, _ slot: SensorSlot = .primary) {
            let snap = sampleSnapshot(json, date: time, host: settings.host(for: slot))
            archive.record(HistorySample(snapshot: snap)!, host: snap.deviceHost, slot: slot)
        }
        @MainActor func query(_ now: Date) -> HistoryQuery { archive.query(range: .month, settings: settings, now: now) }
        @MainActor func report(_ now: Date, day: Date = start, threshold: Int = 1200, slot: SensorSlot = .primary) throws -> DailyReport {
            try DailyReport(query: query(now), day: day, slot: slot, threshold: threshold, calendar: calendar)
        }

        let empty = try report(at(1))
        check(!empty.hasData && empty.coverage == nil && empty.highCO2Minutes == nil, "午夜首段尚未结束时各时长不可估算")
        check(!FileManager.default.fileExists(atPath: archive.fileURL.path), "查询空日报不创建数据文件")

        let host = settings.deviceHost
        archive.recordPoll(nil, at: at(1), host: host, slot: .primary)
        archive.rotateIfNeeded(at: at(60))
        check(archive.writeCount == 0 && !FileManager.default.fileExists(atPath: archive.fileURL.path),
              "整小时没有有效采样时不为计数创建历史文件")
        archive.recordPoll(nil, at: at(61), host: host, slot: .primary)
        record(at(62), #"{"co2":1200,"temperature":21}"#)
        archive.recordPoll(nil, at: at(64), host: host, slot: .primary)
        archive.recordPoll(nil, at: at(66), host: host, slot: .primary)
        record(at(68), #"{"temperature":23}"#)
        record(at(63), #"{"co2":600}"#, .secondary)
        let inProgress = try report(at(69))
        check(inProgress.attempts == 3 && inProgress.validPolls == 1 && inProgress.samplingRate == 1.0 / 3,
              "一条响应的多个有效指标只算一次，当前未完成时段不计入采样率")
        archive.rotateIfNeeded(at: at(120))
        let persisted = try report(at(120))
        let other = try report(at(120), slot: .secondary)
        check(persisted.samplingRate == 0.4 && persisted.covered == 2 && other.samplingRate == 1,
              "写盘恢复按设备分开计算有效采样率，且与时段覆盖率区分")
        check(archive.writeCount == 1, "轮询次数附在原小时页内，没有额外写入")
        try archive.clear()

        let number = Int(start.timeIntervalSince1970) / 3600
        var legacy = HistoryHour(number: number)
        let snapshot = sampleSnapshot(#"{"co2":801}"#, date: at(1))
        _ = legacy.add(HistorySample(snapshot: snapshot)!, device: HistoryBucket.deviceID(host))
        let oldQuery = HistoryQuery(fileURL: archive.fileURL, pending: HistoryHour.decode(legacy.encoded(), number: number),
                                    devices: [HistoryBucket.deviceID(host): .primary], range: .day, now: at(10))
        let oldReport = try DailyReport(query: oldQuery, day: start, slot: .primary, threshold: 1200, calendar: calendar)
        check(oldReport[.co2].total.mean == 801 && oldReport.samplingRate == nil, "旧版页可正常读取，不推测请求总数")
        archive.recordPoll(nil, at: at(10), host: host, slot: .primary)
        record(at(11), #"{"co2":700}"#, .secondary)
        let failedOnly = try report(at(15))
        check(!failedOnly.hasData && failedOnly.samplingRate == 0 && failedOnly.attempts == 1 &&
              failedOnly.highCO2Minutes == nil, "双机中一台只有失败计数时有效率为零，不虚构其 CO₂ 时长")
        try archive.clear()

        record(at(5 - 1440), #"{"co2":1800}"#)
        record(at(240 - 1440), #"{"co2":900,"pm25":14}"#)
        record(at(300 - 1440), #"{"co2":600}"#)
        record(at(415 - 1440), #"{"co2":1000,"pm25":20}"#)
        record(at(-120), #"{"co2":1200,"pm25":2,"temperature":-2}"#)
        record(at(-90), #"{"co2":800,"pm25":4}"#)
        record(at(-5), #"{"co2":2000}"#)
        record(at(5), #"{"co2":1400,"pm25":0}"#)
        record(at(6), #"{"co2":1000}"#)
        record(at(15), #"{"co2":1500,"pm25":5}"#)
        record(at(240), #"{"co2":1000,"pm25":2}"#)
        record(at(300), #"{"co2":800,"pm25":4}"#)
        record(at(359), #"{"co2":1200,"pm25":8}"#)
        let beforeSix = try report(at(359))
        check(!beforeSix.nightComplete && beforeSix[.co2].nightChange == nil, "晨间比较窗口未结束时不显示整夜变化")
        record(at(361), #"{"temperature":-5.2}"#)
        record(at(370), #"{"co2":750}"#, .secondary)
        record(at(416), #"{"co2":1800,"pm25":9}"#)
        let writes = archive.writeCount
        let today = try report(at(417))
        check(today.completed == 83 && today.covered == 6 && today.missingMinutes == 385, "覆盖率按已结束的五分钟时段计算，未到的时间不算缺测")
        check(today.coverage == 6.0 / 83 && today[.co2].covered == 5 && today[.temperature].covered == 1,
              "设备与各指标独立统计覆盖时段")
        let co2 = today[.co2].total
        check(co2.count == 7 && co2.low == 800 && co2.high == 1800 && abs(co2.mean - 8700.0 / 7) < 0.001,
              "样本总数加权，不丢失当前未保存的读数和极值")
        check(today[.pm25].total.low == 0 && today[.temperature].total.low == -5.2, "零和负数不能被排除")
        check(today.highCO2Minutes == 15 && today[.humidity].total.count == 0, "CO₂ 按每段均值达阈估时，空指标无统计")
        let stricter = try report(at(417), threshold: 1300)
        check(stricter.highCO2Minutes == 5, "按当前阈值重算，不使用历史告警次数")
        check(today[.co2].pairedChanges.count == 3 && today[.co2].previousDayChange == -100, "前后两日只比较相同且完整的时段")
        check(today[.pm25].previousDayChange == -12 && today[.temperature].previousDayChange == nil, "每项指标按其有效时段独立配对")
        check(today[.co2].nightChange == 0 && today[.pm25].nightChange == 3 && today[.temperature].nightChange == nil,
              "夜间变化比较前晚和今晨的均值，缺任一端留空")
        let secondary = try report(at(417), slot: .secondary)
        check(secondary[.co2].total.mean == 750 && secondary.covered == 1 && secondary.highCO2Minutes == 0, "双机日报互不混用")
        let previous = try report(at(417), day: at(-5))
        check(previous.completed == 288 && previous[.co2].total.count == 7 && previous[.co2].total.high == 2000,
              "历史日期边界明确，昨日只统计至本地午夜前")
        let future = try report(at(417), day: at(1440))
        check(future.completed == 0 && !future.hasData, "不统计未来日期")
        let old = try report(at(30 * 1440 - 1))
        check(old.hasData && old[.co2].previousDayChange == nil && old[.co2].nightChange == nil,
              "月窗口外的前日和夜间数据不参与计算")
        let partial = try report(at(30 * 1440 + 34))
        check(partial.availableFrom == at(35) && partial.completed == 281 && partial.covered == 5,
              "滚动保留的部分日期从最早可见时段起算")
        let expired = try report(at(31 * 1440))
        check(expired.completed == 0 && !expired.hasData, "保留期外的日期不计缺测")
        check(archive.writeCount == writes && archive.dirty, "查询不写盘，也不提前提交当前小时")

        try archive.clear()
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let spring = try report(date("2026-03-09T08:00:00Z"), day: date("2026-03-08T08:00:00Z"))
        check(spring.completed == 276 && spring.missingMinutes == 23 * 60, "夏令时开始的自然日只有 23 小时")
        record(date("2026-10-31T08:00:00Z"), #"{"co2":900}"#)
        record(date("2026-11-01T08:00:00Z"), #"{"co2":1200}"#)
        record(date("2026-11-01T09:00:00Z"), #"{"co2":1600}"#)
        let fall = try report(date("2026-11-02T09:00:00Z"), day: date("2026-11-01T08:00:00Z"))
        check(fall.completed == 300 && fall.covered == 2 && fall.highCO2Minutes == 10, "夏令时结束的两次 01 时均计入实际时长")
        check(fall[.co2].pairedChanges.count == 1 && fall[.co2].previousDayChange == 500, "重复的本地时刻只与前日配对一次")
        try archive.clear()
        calendar.timeZone = TimeZone(identifier: "Asia/Kathmandu")!
        record(date("2026-12-26T18:14:59Z"), #"{"pm25":12}"#)
        record(date("2026-12-26T18:15:00Z"), #"{"pm25":8}"#)
        let quarter = try report(date("2026-12-26T18:20:00Z"), day: date("2026-12-26T18:18:00Z"))
        check(quarter.completed == 1 && quarter.covered == 1 && quarter[.pm25].total.mean == 8 && quarter.highCO2Minutes == nil,
              "非整数时区也按本地午夜统计，缺少 CO₂ 不能显示零分钟")
    }
}

@MainActor
func testDailyReportInterface() {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    withDailyFixture { archive, settings, defaults in
        settings.save(to: defaults)
        let monitor = MonitorController(primaryClient: MonitorClientStub(), secondaryClient: MonitorClientStub(),
                                        defaults: defaults, notifications: nil, workspace: NotificationCenter(), archive: archive)
        let view = DailyReportView(controller: monitor, archive: archive)
        defer { view.deactivate() }
        @MainActor func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap { descendants($0) } }
        let controls = descendants(view)
        let labels = controls.compactMap { $0 as? NSTextField }
        guard let dates = controls.compactMap({ $0 as? NSPopUpButton }).first,
              let devices = controls.compactMap({ $0 as? NSSegmentedControl }).first else {
            check(false, "缺少日报设备或日期选项")
            return
        }
        view.refresh(force: true)
        check(processUntil { view.report?.hasData == false } && labels.contains { $0.stringValue.contains("没有有效记录") },
              "空日报提示缺少有效记录")
        check(dates.numberOfItems == 30 && dates.titleOfSelectedItem?.contains("今天") == true, "可选择 30 个本地日期并默认今天")
        for slot in SensorSlot.allCases {
            let data = slot == .primary ? #"{"co2":850}"# :
                #"{"co2":912,"pm25":13,"pm10":39,"temperature":25.5,"humidity":95,"tvoc":273,"hcho":{"value":0.043,"valid":true}}"#
            let snap = sampleSnapshot(data, host: settings.host(for: slot))
            archive.record(HistorySample(snapshot: snap)!, host: snap.deviceHost, slot: slot)
        }
        view.refresh(force: false)
        check(processUntil { view.report?[.co2].total.mean == 850 } && labels.contains { $0.stringValue == "850" },
              "首个有效样本可立即触发日报")
        devices.selectedSegment = 1
        _ = devices.sendAction(devices.action, to: devices.target)
        check(processUntil { view.report?[.co2].total.mean == 912 } && labels.contains { $0.stringValue == "912" },
              "切换设备立即更新")
        dates.selectItem(at: 1)
        _ = dates.sendAction(dates.action, to: dates.target)
        check(processUntil { view.report?.hasData == false }, "选择昨日不能沿用今天的数据")
        dates.selectItem(at: 15)
        _ = dates.sendAction(dates.action, to: dates.target)
        dates.selectItem(at: 0)
        _ = dates.sendAction(dates.action, to: dates.target)
        check(processUntil { view.report?[.co2].total.mean == 912 }, "快速切换日报以最后一次选择为准")
        for (appearance, size) in [(NSAppearance.Name.aqua, NSSize(width: 680, height: 430)),
                                   (.darkAqua, NSSize(width: 800, height: 515))] {
            view.appearance = NSAppearance(named: appearance)
            view.setFrameSize(size)
            view.layoutSubtreeIfNeeded()
            check(!view.hasAmbiguousLayout && view.fittingSize.height <= size.height &&
                  labels.filter { !$0.isHiddenOrHasHiddenAncestor }.allSatisfy { $0.frame.height >= 12 },
                  "日报布局可容纳所有行 \(appearance)")
            guard let table = controls.compactMap({ $0 as? ComparisonTableSurface }).first else {
                check(false, "日报缺少数据表格")
                return
            }
            let fields = descendants(table).compactMap { $0 as? NSTextField }
            check(fields.count == 56 && table.bounds.width >= size.width - 1 && table.bounds.height >= size.height - 230 &&
                  fields.allSatisfy { $0.frame.width >= $0.intrinsicContentSize.width && table.bounds.contains($0.frame) },
                  "日报表格充分利用空间，每一格文本均可完整显示 \(appearance)")
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                check(false, "日报无法离屏绘制")
                return
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            check(rep.pixelsWide > 0 && rep.pixelsHigh > 0, "日报浅色和深色绘制")
        }
        check(archive.writeCount == 0, "查看和切换日报不应写盘")
        view.refresh(force: true)
        view.deactivate()
        drainMonitorCallbacks()
        check(view.report == nil, "离开日报页时取消未完成的统计")
        archive.setEnabled(false)
        view.refresh(force: false)
        check(processUntil { labels.contains { $0.stringValue.contains("保存已关闭") } }, "停用归档显示提示")
        try archive.clear()
        view.refresh(force: true)
        check(processUntil { view.report?.hasData == false } && !labels.contains { $0.stringValue == "912" },
              "清除后不再展示缓存日报")
        archive.setEnabled(true)
        let yesterday = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-3600)
        let snap = sampleSnapshot(#"{"co2":600}"#, date: yesterday, host: settings.deviceHost)
        archive.record(HistorySample(snapshot: snap)!, host: settings.deviceHost, slot: .primary)
        archive.recordPoll(nil, at: yesterday, host: settings.secondaryHost, slot: .secondary)
        dates.selectItem(at: 1)
        devices.selectedSegment = 1
        _ = dates.sendAction(dates.action, to: dates.target)
        check(processUntil { view.report?.attempts == 1 } &&
              labels.contains { $0.stringValue.contains("均未得到有效读数") } &&
              labels.filter { $0.stringValue == "0.0%" }.count == 2, "失败有计数时，日报显示 0% 覆盖和 0% 有效采样")
    }
}
