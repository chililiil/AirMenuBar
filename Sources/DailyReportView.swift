import AppKit

@MainActor
private final class DailyMetricTable: ComparisonTableSurface {
    private static let titles = ["指标", "均值", "最低", "最高", "较前日", "夜间变化", "有效时段"]
    let rows = (0...MetricKey.stored.count).map { _ in (0..<7).map { _ in NSTextField(labelWithString: "—") } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for (row, fields) in rows.enumerated() {
            for (column, field) in fields.enumerated() {
                field.lineBreakMode = .byTruncatingTail
                field.alignment = column == 0 ? .left : .right
                field.font = .monospacedDigitSystemFont(ofSize: row == 0 ? 12 : 13,
                    weight: row == 0 || column == 1 ? .semibold : .regular)
                if row == 0 {
                    field.textColor = .secondaryLabelColor
                    field.stringValue = Self.titles[column]
                } else if column == 0 {
                    let metric = MetricKey.stored[row - 1]
                    field.stringValue = "\(metric.displayName)  \(metric.defaultUnit)"
                }
                addSubview(field)
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let height = bounds.height / CGFloat(rows.count)
        // 固定单位和覆盖列，其余按窗口宽度分配，给包括“个百分点”的变化量留足空间。
        let available = max(0, bounds.width - 28 - 6 * 6 - 108 - 78)
        let width = available / 6
        let widths: [CGFloat] = [108, width, width, width, width * 1.5, width * 1.5, 78]
        for (index, fields) in rows.enumerated() {
            let y = (CGFloat(index) + 0.5) * height - 9
            var x = CGFloat(14)
            for (field, size) in zip(fields, widths) {
                field.frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.rounded(), height: 18)
                x += size + 6
            }
        }
    }
}

@MainActor
final class DailyReportView: NSView {
    private let controller: MonitorController
    private let archive: HistoryArchive
    private let datePicker = NSPopUpButton()
    private let todayButton = NSButton(title: "今天", target: nil, action: nil)
    private let devices = NSSegmentedControl(labels: ["设备 1", "设备 2"], trackingMode: .selectOne, target: nil, action: nil)
    private let headings = ["时段覆盖率", "有效采样率", "无数据时长 · 估算", "CO₂ 达阈时长 · 估算"].map { NSTextField(labelWithString: $0) }
    private let values = (0..<4).map { _ in NSTextField(labelWithString: "—") }
    private let status = NSTextField(labelWithString: "")
    private let table = DailyMetricTable(frame: .zero)
    private var dates: [Date] = []
    private var lastSettings: AppSettings?
    private var lastZone: TimeZone?
    private var lastBucket = -1
    private var lastRows = 0
    private var lastEnabled = false
    private var lastWarning: String?
    private var reader: Task<DailyReport, Error>?
    private(set) var report: DailyReport?

    init(controller: MonitorController, archive: HistoryArchive) {
        self.controller = controller
        self.archive = archive
        super.init(frame: NSRect(x: 0, y: 0, width: 730, height: 470))
        buildLayout()
    }

    required init?(coder: NSCoder) { nil }

    func deactivate() {
        reader?.cancel()
        reader = nil
        lastSettings = nil
    }

    func refresh(force: Bool) {
        let settings = controller.settings
        let now = Date()
        let calendar = Calendar.current
        let currentDay = calendar.startOfDay(for: now)
        let bucket = Int(now.timeIntervalSince1970) / 300
        let rows = archive.current?.buckets.count ?? 0
        let changedDay = dates.first != currentDay || calendar.timeZone != lastZone
        let changedSettings = settings != lastSettings
        let viewingToday = datePicker.indexOfSelectedItem == 0
        // 最早一天的前日对照也会随滚动保留窗口移动。
        let atRetentionEdge = datePicker.indexOfSelectedItem == dates.count - 1
        let hasFirstReading = rows != lastRows && report?.hasData != true
        guard force || changedDay || changedSettings || lastEnabled != archive.enabled ||
                lastWarning != archive.warning || (viewingToday && hasFirstReading) ||
                ((viewingToday || atRetentionEdge) && lastBucket != bucket)
        else { return }

        reader?.cancel()
        reader = nil
        if changedDay { populateDates(calendar: calendar, today: currentDay) }
        if changedSettings {
            devices.isHidden = !settings.isDualActive
            if devices.isHidden { devices.selectedSegment = 0 }
            for slot in SensorSlot.allCases {
                let name = settings.label(for: slot)
                devices.setLabel(String(name.prefix(7)) + (name.count > 7 ? "…" : ""), forSegment: slot.rawValue)
                devices.setToolTip(name, forSegment: slot.rawValue)
            }
        }
        lastSettings = settings
        lastZone = calendar.timeZone
        lastBucket = bucket
        lastRows = rows
        lastEnabled = archive.enabled
        lastWarning = archive.warning

        let index = datePicker.indexOfSelectedItem
        todayButton.isEnabled = index > 0
        guard dates.indices.contains(index) else { return }
        let day = dates[index]
        let slot = devices.selectedSegment == 1 ? SensorSlot.secondary : .primary
        let threshold = settings.co2AlertThreshold
        headings[3].stringValue = "CO₂ ≥ \(threshold) ppm · 估算"
        guard !settings.host(for: slot).isEmpty else {
            display(nil, message: "请先在设置中填写检测仪地址")
            return
        }
        let query = archive.query(range: .month, settings: settings, now: now)
        if force || changedDay || changedSettings || report == nil { display(nil, message: "正在读取本地历史…") }
        let work = Task.detached(priority: .utility) {
            try DailyReport(query: query, day: day, slot: slot, threshold: threshold, calendar: calendar)
        }
        reader = work
        Task { [weak self] in
            let result = await work.result
            guard let self, !work.isCancelled else { return }
            self.reader = nil
            switch result {
            case .success(let report):
                self.display(report, message: self.summary(report))
            case .failure(let error):
                self.display(nil, message: "无法读取历史 · \(error.localizedDescription)")
            }
        }
    }

    private func populateDates(calendar: Calendar, today: Date) {
        let index = datePicker.indexOfSelectedItem
        let selected = index > 0 && dates.indices.contains(index) ? dates[index] : nil
        dates = (0..<HistoryRange.month.rawValue).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd  EEE"
        datePicker.removeAllItems()
        for (i, date) in dates.enumerated() {
            let caption = i == 0 ? "今天 · " : (i == 1 ? "昨天 · " : "")
            datePicker.addItem(withTitle: caption + formatter.string(from: date))
        }
        datePicker.selectItem(at: selected.flatMap { dates.firstIndex(of: $0) } ?? 0)
    }

    @objc private func chooseToday() {
        datePicker.selectItem(at: 0)
        refresh(force: true)
    }

    @objc private func reload() { refresh(force: true) }

    private func buildLayout() {
        let main = NSStackView()
        main.orientation = .vertical
        main.distribution = .fill
        main.alignment = .leading
        main.spacing = 10
        main.translatesAutoresizingMaskIntoConstraints = false
        addSubview(main)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.trailingAnchor.constraint(equalTo: trailingAnchor),
            main.topAnchor.constraint(equalTo: topAnchor),
            main.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        func add(_ item: NSView) {
            main.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: main.widthAnchor).isActive = true
        }
        datePicker.setAccessibilityLabel("日报日期")
        datePicker.widthAnchor.constraint(equalToConstant: 210).isActive = true
        datePicker.target = self
        datePicker.action = #selector(reload)
        todayButton.target = self
        todayButton.action = #selector(chooseToday)
        devices.setAccessibilityLabel("日报设备")
        devices.target = self
        devices.action = #selector(reload)
        devices.selectedSegment = 0
        let reload = NSButton(title: "刷新", target: self, action: #selector(reload))
        reload.toolTip = "重新统计本地记录，不主动请求设备"
        let toolbar = NSStackView(views: [datePicker, todayButton, NSView(), devices, reload])
        toolbar.alignment = .centerY
        add(toolbar)

        let summary = NSStackView()
        summary.distribution = .fillEqually
        for (heading, value) in zip(headings, values) {
            heading.font = .systemFont(ofSize: 12)
            heading.textColor = .secondaryLabelColor
            value.font = .monospacedDigitSystemFont(ofSize: 21, weight: .medium)
            let item = NSStackView(views: [heading, value])
            item.orientation = .vertical
            item.alignment = .leading
            item.spacing = 3
            summary.addArrangedSubview(item)
        }
        add(summary)

        table.heightAnchor.constraint(greaterThanOrEqualToConstant: 176).isActive = true
        table.setContentHuggingPriority(.defaultLow, for: .vertical)
        add(table)

        let coverage = NSTextField(labelWithString: "每 5 分钟有一次有效采样即算覆盖。缺测和 CO₂ 达阈时长按已结束时段及其均值估算。")
        let sampling = NSTextField(labelWithString: "采样率只统计有轮询计数的完整时段。旧版记录、整小时无有效数据的时段可能没有计数。")
        let changes = NSTextField(labelWithString: "较前日只比较两天都有读数的相同时段。夜间变化取当日 05–06 时均值减去前日 22–23 时均值。")
        let notes = NSStackView(views: [status, coverage, sampling, changes])
        notes.orientation = .vertical
        notes.alignment = .leading
        notes.spacing = 4
        for text in [status, coverage, sampling, changes] {
            text.font = .systemFont(ofSize: text === status ? 12 : 11.5)
            text.textColor = text === status ? .labelColor : .secondaryLabelColor
            text.lineBreakMode = .byTruncatingTail
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            text.widthAnchor.constraint(equalTo: notes.widthAnchor).isActive = true
        }
        add(notes)
    }

    private func summary(_ report: DailyReport) -> String {
        let prefix = lastEnabled ? "" : "历史保存已关闭 · "
        if let warning = lastWarning { return warning }
        guard report.hasData else {
            if report.attempts > 0 { return prefix + "本设备有 \(report.attempts) 次已记录轮询，均未得到有效读数。" }
            return prefix + "这一天没有有效记录。日报使用本地保存的历史和待保存的汇总。"
        }
        let period: String
        if report.availableFrom > report.interval.start {
            period = "保留范围从 " + report.availableFrom.formatted(date: .omitted, time: .shortened) + " 起"
        } else {
            period = report.through == report.interval.end ? "全天" : "截至 " + report.through.formatted(date: .omitted, time: .shortened)
        }
        return prefix + "\(period) · \(report.covered) / \(report.completed) 个完整时段有数据 · 均值按有效采样次数加权"
    }

    private func display(_ result: DailyReport?, message: String) {
        report = result
        status.stringValue = message
        status.toolTip = message
        status.textColor = lastWarning == nil ? .labelColor : .systemOrange
        // 另一台设备成功时，同页可能只有本设备的失败计数。区分 0% 与完全没有统计。
        let report = result.flatMap { $0.hasData || $0.attempts > 0 ? $0 : nil }
        let dash = "—"
        func duration(_ minutes: Int) -> String {
            if minutes < 60 { return "\(minutes) 分钟" }
            return "\(minutes / 60) 小时" + (minutes % 60 == 0 ? "" : " \(minutes % 60) 分")
        }
        values[0].stringValue = report?.coverage.map { String(format: "%.1f%%", $0 * 100) } ?? dash
        values[1].stringValue = report?.samplingRate.map { String(format: "%.1f%%", $0 * 100) } ?? dash
        values[1].toolTip = "至少一项有效的采样 \(report?.validPolls ?? 0) 次 / 有计数的已完成轮询 \(report?.attempts ?? 0) 次"
        values[2].stringValue = (report?.completed ?? 0) > 0 ? duration(report?.missingMinutes ?? 0) : dash
        values[3].stringValue = report?.highCO2Minutes.map(duration) ?? dash
        values[3].textColor = (report?.highCO2Minutes ?? 0) > 0 ? .systemOrange : .labelColor
        for (key, fields) in zip(MetricKey.stored, table.rows.dropFirst()) {
            let column = report?[key] ?? DailyReport.Column()
            let total = column.total
            for (field, value) in zip(fields[1...3], [total.mean, total.low, total.high]) {
                field.stringValue = total.count > 0 ? key.formatValue(value) : dash
                field.toolTip = "\(field.stringValue) \(key.defaultUnit) · \(total.count) 次有效采样"
            }
            fields[4].stringValue = column.previousDayChange.map { ComparisonResult.signed($0, for: key) } ?? dash
            fields[4].toolTip = "按前后两天都有数据的 \(column.pairedChanges.count) 个完整时段，计算均值差的平均值。"
            fields[5].stringValue = column.nightChange.map { ComparisonResult.signed($0, for: key) } ?? dash
            if column.nightChange != nil {
                fields[5].toolTip = "前日 22–23 时 \(key.formatValue(column.evening.mean)) → 当日 05–06 时 \(key.formatValue(column.morning.mean)) \(key.defaultUnit)"
            } else {
                fields[5].toolTip = report?.nightComplete == false ? "当日 06 时后可比较" : "缺少夜间起点或终点的有效记录"
            }
            fields[6].stringValue = (report?.completed ?? 0) > 0 ? "\(column.covered) / \(report?.completed ?? 0)" : dash
            fields[6].toolTip = "有有效样本的 5 分钟时段数 / 已结束时段数"
            for field in fields.dropFirst() { field.textColor = field.stringValue == dash ? .tertiaryLabelColor : .labelColor }
        }
    }
}
