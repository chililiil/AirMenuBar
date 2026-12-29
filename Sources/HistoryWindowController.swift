import AppKit
import UniformTypeIdentifiers

@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    var onClear: (() -> Void)?
    var onStorageChange: (() -> Void)?
    private let controller: MonitorController
    private let archive: HistoryArchive
    private let ranges = NSSegmentedControl(labels: HistoryRange.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let metrics = NSSegmentedControl(labels: MetricKey.stored.map(\.shortChartLabel), trackingMode: .selectOne, target: nil, action: nil)
    private let devices = NSSegmentedControl(labels: ["设备 1", "设备 2"], trackingMode: .selectOne, target: nil, action: nil)
    private let chart = TrendChartView()
    private let titles = ["平均值", "最低值", "最高值", "有效样本"].map { NSTextField(labelWithString: $0) }
    private let numbers = (0..<4).map { _ in NSTextField(labelWithString: "—") }
    private let detail = NSTextField(labelWithString: "")
    private let coverage = NSTextField(labelWithString: "")
    private let enabled = NSButton(checkboxWithTitle: "本地保存历史", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let clear = NSButton(title: "清除…", target: nil, action: nil)
    private let export = NSButton(title: "导出 CSV…", target: nil, action: nil)
    private var report: HistoryReport?
    private var reading: Task<HistoryReport, Error>?
    private var exporting: Task<Int, Error>?
    private var settings: AppSettings
    private var refreshed = Date.distantPast
    private var lastWarning: String?
    private var range: HistoryRange { HistoryRange.allCases[max(0, ranges.selectedSegment)] }
    private var metric: MetricKey { MetricKey.stored[max(0, metrics.selectedSegment)] }
    private var slot: SensorSlot { devices.selectedSegment == 1 ? .secondary : .primary }

    init(controller: MonitorController, archive: HistoryArchive) {
        self.controller = controller
        self.archive = archive
        settings = controller.settings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 690, height: 460),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 660, height: 400)
        window.title = "\(AppIdentity.displayName) · 历史记录"
        let surface = AdaptiveSurfaceView(frame: window.contentLayoutRect)
        surface.darkColor = .windowBackgroundColor
        surface.lightColor = .windowBackgroundColor
        surface.autoresizingMask = [.width, .height]
        window.contentView = surface
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        buildLayout()
        updateStorage()
    }

    required init?(coder: NSCoder) { nil }

    func showAndActivate(metric: MetricKey?, slot: SensorSlot?) {
        if let metric { metrics.selectedSegment = MetricKey.stored.firstIndex(of: metric) ?? 0 }
        if let slot { devices.selectedSegment = slot.rawValue }
        reload()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        reading?.cancel()
        exporting?.cancel()
        onClose?()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        refreshIfNeeded()
    }

    private func buildLayout() {
        guard let content = window?.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
        func add(_ view: NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        func row(_ items: [NSView]) -> NSStackView {
            let view = NSStackView(views: items)
            view.alignment = .centerY
            view.spacing = 10
            return view
        }
        for control in [ranges, metrics, devices] {
            control.selectedSegment = 0
            control.target = self
            control.action = control === ranges ? #selector(reload) : #selector(render)
            control.segmentDistribution = .fillEqually
        }
        ranges.setAccessibilityLabel("时间范围")
        metrics.setAccessibilityLabel("监测指标")
        devices.setAccessibilityLabel("统计设备")
        let refresh = NSButton(title: "刷新", target: self, action: #selector(reload))
        refresh.toolTip = "重新汇总本地数据，不请求设备"
        add(row([ranges, NSView(), devices, refresh]))
        add(metrics)

        let summary = row([])
        summary.distribution = .fillEqually
        for (title, number) in zip(titles, numbers) {
            title.textColor = .secondaryLabelColor
            title.font = .systemFont(ofSize: 12)
            number.font = .monospacedDigitSystemFont(ofSize: 22, weight: .medium)
            number.lineBreakMode = .byTruncatingTail
            number.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let item = NSStackView(views: [title, number])
            item.orientation = .vertical
            item.alignment = .leading
            item.spacing = 3
            summary.addArrangedSubview(item)
        }
        add(summary)

        chart.onInspect = { [weak self] date, first, second in self?.inspect(date, first, second) }
        chart.heightAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
        chart.setContentHuggingPriority(.defaultLow, for: .vertical)
        add(chart)
        for field in [detail, coverage, status] {
            field.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
            field.textColor = .secondaryLabelColor
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        add(row([detail, NSView(), coverage]))
        let separator = NSBox()
        separator.boxType = .separator
        add(separator)
        enabled.target = self
        enabled.action = #selector(toggleStorage)
        enabled.toolTip = "停用时保存最后一批汇总，之后只保留面板中最近一小时的内存曲线。"
        clear.target = self
        clear.action = #selector(confirmClear)
        export.target = self
        export.action = #selector(chooseExport)
        export.toolTip = "导出所选时间段所有启用设备的全部指标，按 5 分钟汇总，时间使用 UTC。"
        export.isEnabled = false
        add(row([enabled, status, NSView(), clear, export]))
    }

    private func name(_ slot: SensorSlot) -> String {
        let label = settings.label(for: slot)
        return String(label.prefix(8)) + (label.count > 8 ? "…" : "")
    }

    // 复用已有轮询回调；只在窗口打开时跨 5 分钟更新，切换指标和设备复用同一份汇总。
    func refreshIfNeeded() {
        guard window?.occlusionState.contains(.visible) == true else { return }
        if lastWarning != archive.warning { updateStorage() }
        if settings != controller.settings || Int(refreshed.timeIntervalSince1970) / 300 != Int(Date().timeIntervalSince1970) / 300
            || (report?.rowCount == 0 && archive.dirty && archive.enabled && archive.current?.buckets.contains(where: {
                $0.last >= Int(refreshed.timeIntervalSince1970)
            }) == true) {
            reload()
        }
    }

    @objc func reload() {
        reading?.cancel()
        settings = controller.settings
        devices.isHidden = !settings.isDualActive
        if devices.isHidden { devices.selectedSegment = 0 }
        for slot in SensorSlot.allCases {
            devices.setLabel(name(slot), forSegment: slot.rawValue)
            devices.setToolTip(settings.label(for: slot), forSegment: slot.rawValue)
        }
        refreshed = Date()
        let query = archive.query(range: range, settings: settings, now: refreshed)
        report = nil
        render()
        let worker = Task.detached(priority: .utility) { try query.report() }
        reading = worker
        Task { [weak self] in
            let result = await worker.result
            guard let self, !worker.isCancelled else { return }
            self.reading = nil
            switch result {
            case .success(let report):
                self.report = report
                self.render()
            case .failure(let error):
                self.detail.stringValue = "无法读取历史 · \(error.localizedDescription)"
                self.detail.toolTip = self.detail.stringValue
            }
        }
    }

    @objc private func render() {
        let primary = report?.series(for: metric, slot: .primary)
        let secondary = settings.isDualActive ? report?.series(for: metric, slot: .secondary) : nil
        let selected = slot == .primary ? primary : secondary
        let total = selected?.total ?? HistoryStats()
        titles[0].stringValue = "平均值 · \(metric.defaultUnit)"
        for (field, value) in zip(numbers, [total.mean, total.low, total.high]) {
            field.stringValue = total.count == 0 ? "—" : metric.formatValue(value)
            field.toolTip = field.stringValue
        }
        numbers[3].stringValue = String(total.count)
        coverage.stringValue = "有数据的 5 分钟时段  \(selected?.coverage ?? 0) / \(range.bucketCount)"
        coverage.toolTip = "只有该指标至少有一次有效采样，才会计入一个时段。"
        let dual = settings.isDualActive
        chart.update(metric: metric, primaryPoints: primary?.points ?? [], secondaryPoints: secondary?.points ?? [],
                     primaryLegend: dual ? name(.primary) : nil, secondaryLegend: dual ? name(.secondary) : nil,
                     highlightedSlot: slot, range: range, firstBucket: report?.start ?? 0,
                     threshold: settings.chartThreshold(for: metric))
        inspect(nil, nil, nil)
        export.isEnabled = exporting == nil && (report?.rowCount ?? 0) > 0
    }

    private func inspect(_ date: Date?, _ first: Double?, _ second: Double?) {
        if report == nil {
            detail.stringValue = "正在读取本地历史…"
        } else if settings.deviceHost.isEmpty {
            detail.stringValue = "请先在设置中填写检测仪地址"
        } else if let date {
            let end = min(date.addingTimeInterval(Double(range.step)), refreshed)
            var parts = [TrendChartView.historyFormatter.string(from: date) + "–" +
                         end.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))]
            for (slot, value) in [(SensorSlot.primary, first), (.secondary, second)] where slot == .primary || settings.isDualActive {
                let reading = value.map { metric.formatValue($0) + " " + metric.defaultUnit } ?? "—"
                parts.append("\(name(slot)) \(reading)")
            }
            detail.stringValue = parts.joined(separator: "  ·  ")
        } else {
            detail.stringValue = "每 \(range.stepTitle) 均值  ·  移动鼠标查看读数  ·  本地时间"
        }
        detail.toolTip = detail.stringValue
    }

    private func updateStorage() {
        enabled.state = archive.enabled ? .on : .off
        lastWarning = archive.warning
        status.textColor = lastWarning == nil ? .secondaryLabelColor : .systemOrange
        status.stringValue = lastWarning ?? (archive.enabled
            ? "近 30 天 · 按小时保存 · 上限 2.82 MiB" : "仅内存 · 保留已存历史")
        status.toolTip = status.stringValue
    }

    @objc private func toggleStorage() {
        archive.setEnabled(enabled.state == .on)
        updateStorage()
        reload()
        onStorageChange?()
    }

    @objc private func confirmClear() {
        guard let window, exporting == nil else { return }
        let alert = NSAlert()
        alert.messageText = "清除全部历史记录？"
        alert.informativeText = "会删除所有设备的本地历史、最近一小时的内存曲线和本次通风记录。已导出的 CSV 会保留。此操作无法撤销。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清除全部").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            do {
                try self.archive.clear()
                self.controller.primaryHistory.clear()
                self.controller.secondaryHistory.clear()
                self.updateStorage()
                self.reload()
                self.onClear?()
            } catch { self.showError(error) }
        }
    }

    @objc private func chooseExport() {
        guard let window, exporting == nil else { return }
        let query = archive.query(range: range, settings: settings)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "AirMenuBar-\(range.rawValue)d.csv"
        panel.message = "导出近 \(range.title) 当前设备的全部指标，每 5 分钟一条。时间使用 UTC。"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.writeCSV(query, url: url)
        }
    }

    private func writeCSV(_ query: HistoryQuery, url: URL) {
        clear.isEnabled = false
        export.isEnabled = false
        export.title = "导出中…"
        let worker = Task.detached(priority: .utility) { try query.exportCSV(to: url) }
        exporting = worker
        Task { [weak self] in
            let result = await worker.result
            guard let self, !worker.isCancelled else { return }
            self.exporting = nil
            self.clear.isEnabled = true
            self.export.title = "导出 CSV…"
            self.export.isEnabled = (self.report?.rowCount ?? 0) > 0
            switch result {
            case .success(let count): self.detail.stringValue = count == 0 ? "没有可导出的记录" : "已导出 \(count) 条记录"
            case .failure(let error): self.showError(error)
            }
        }
    }

    private func showError(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }
}
