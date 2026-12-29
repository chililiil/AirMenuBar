import AppKit

@MainActor
final class VentilationView: ComparisonPage {
    private let controller: MonitorController
    private let session: VentilationSession
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let deviceLabel = NSTextField(labelWithString: "")
    private var preferredSlot: SensorSlot = .primary
    private let record = NSButton(title: "开始记录", target: nil, action: nil)
    private let cancel = NSButton(title: "取消记录", target: nil, action: nil)

    init(controller: MonitorController, session: VentilationSession) {
        self.controller = controller
        self.session = session
        super.init(frame: .zero)
        picker.widthAnchor.constraint(equalToConstant: 174).isActive = true
        picker.setAccessibilityLabel("通风记录设备")
        picker.target = self
        picker.action = #selector(changeDevice)
        deviceLabel.lineBreakMode = .byTruncatingTail
        deviceLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 174).isActive = true
        deviceLabel.font = .systemFont(ofSize: 13, weight: .medium)
        deviceLabel.textColor = .secondaryLabelColor
        cancel.target = self
        cancel.action = #selector(reset)
        record.target = self
        record.action = #selector(toggle)
        addAction(picker)
        addAction(deviceLabel)
        addAction(cancel)
        addAction(record)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    private var slot: SensorSlot {
        controller.settings.isDualActive ? preferredSlot : .primary
    }

    @objc private func changeDevice() {
        preferredSlot = picker.indexOfSelectedItem == 1 ? .secondary : .primary
        refresh()
    }

    @objc private func toggle() {
        switch session.state {
        case .idle: session.start(controller: controller, slot: slot)
        case .running: session.finish(controller: controller)
        case .finished, .interrupted: session.reset()
        }
        refresh()
    }

    @objc private func reset() {
        session.reset()
        refresh()
    }

    private func setDevices(_ start: VentilationSession.Start? = nil) {
        let names: [String]
        let index: Int
        if let start {
            preferredSlot = start.slot
            names = ["\(start.slot.rawValue + 1) · \(start.name)"]
            index = 0
        } else {
            let settings = controller.settings
            if !settings.isDualActive { preferredSlot = .primary }
            names = (settings.isDualActive ? SensorSlot.allCases : [.primary]).map {
                "\($0.rawValue + 1) · \(settings.label(for: $0))"
            }
            index = slot.rawValue
        }
        if names != picker.itemTitles {
            picker.removeAllItems()
            picker.addItems(withTitles: names)
        }
        picker.selectItem(at: index)
        picker.toolTip = names[index]
        picker.isEnabled = names.count > 1
        picker.isHidden = !picker.isEnabled
        deviceLabel.stringValue = names[index]
        deviceLabel.toolTip = names[index]
        deviceLabel.isHidden = picker.isEnabled
    }

    func refresh() {
        let now = Date()
        session.update(controller: controller, at: now)
        cancel.isHidden = true
        record.isEnabled = true
        let gap = session.hadGap ? "中途连接曾中断。" : ""
        switch session.state {
        case .idle:
            setDevices()
            let current = ComparisonSample(controller, slot: slot, now: now)
            let ready = !current.values.isEmpty
            record.title = "开始记录"
            record.isEnabled = ready
            let caption = ready
                ? "请在通风前点击“开始记录”，通风结束后手动结束。"
                : "\(current.status) · 请等待至少一项有效读数。"
            setHeading("通风前后对比", caption: caption,
                       note: "只保留本次记录。关闭分析窗口后可继续记录，退出应用后记录会清除。\n每项指标独立比较，两端均有有效读数时才显示变化量。")
            compare(current, nil, names: ("当前读数", "结束时"), mode: .ventilation(startedAt: now))
        case .running(let start):
            setDevices(start)
            cancel.isHidden = false
            let current = ComparisonSample(controller, slot: start.slot, now: now)
            let ready = start.canCompare(with: current)
            record.title = "结束记录"
            record.isEnabled = ready
            let elapsed = Self.duration(now.timeIntervalSince(start.date))
            let action = ready ? "结束时使用各指标最新的有效读数。" :
                "\(current.status) · 等待与开始时相同指标的新读数后才能结束。"
            setHeading("记录中 · \(elapsed)",
                       caption: "开始于 \(Self.timestamp(start.date))    /    更新于 \(Self.timestamp(now))",
                       note: "\(gap)\(action)\n时长随设备轮询更新。采样间隔按设备上报的读数年龄估算，缺少时使用接收时间。")
            compare(start.sample, current, names: ("开始时", "最新读数"), mode: .ventilation(startedAt: start.date))
        case .finished(let start, let end, let sample):
            setDevices(start)
            let elapsed = Self.duration(end.timeIntervalSince(start.date))
            record.title = "清除记录"
            setHeading("已完成 · \(elapsed)",
                       caption: "\(Self.timestamp(start.date))    →    \(Self.timestamp(end))",
                       note: "\(gap)变化量为结束值减去开始值，其他环境变化也可能影响结果。\n采样间隔可能与手动记录时长不同。退出应用后记录会清除。")
            compare(start.sample, sample, names: ("开始时", "结束时"), mode: .ventilation(startedAt: start.date))
        case .interrupted(let start, let reason):
            setDevices(start)
            record.title = "清除记录"
            setHeading("记录已中断", caption: "\(reason)，请清除后重新记录。",
                       note: "只显示开始时的有效读数。本次不计算变化量。")
            compare(start.sample, nil, names: ("开始时", "结束时"), mode: .ventilation(startedAt: start.date))
        }
    }
}
