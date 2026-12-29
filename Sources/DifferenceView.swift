import AppKit

/// 分析页使用相同的表头与七项指标行。
@MainActor
class ComparisonTableSurface: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.withAlphaComponent(0.74).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        let rows = MetricKey.allCases.count + 1
        let height = bounds.height / CGFloat(rows)
        NSColor.separatorColor.withAlphaComponent(0.65).setFill()
        for i in 1..<rows {
            NSRect(x: 14, y: (height * CGFloat(i)).rounded(), width: max(0, bounds.width - 28),
                   height: i == 1 ? 1 : 0.5).fill()
        }
    }
}

/// 双机与通风共用相同的指标顺序、精度、单位和缺测显示。
@MainActor
private final class ComparisonTable: ComparisonTableSurface {
    private let fields: [[NSTextField]] = (0...MetricKey.allCases.count).map { _ in
        (0..<5).map { _ in NSTextField(labelWithString: "") }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for (row, values) in fields.enumerated() {
            for (column, field) in values.enumerated() {
                field.lineBreakMode = .byTruncatingTail
                field.alignment = column == 0 ? .left : .right
                field.font = .monospacedDigitSystemFont(ofSize: row == 0 || column == 4 ? 12 : 13,
                                                        weight: row == 0 || column == 3 ? .semibold : .regular)
                addSubview(field)
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let height = bounds.height / CGFloat(fields.count)
        let width = (bounds.width - 16) / 5
        for (row, values) in fields.enumerated() {
            for (column, field) in values.enumerated() {
                let y = (CGFloat(row) + 0.5) * height - 9
                field.frame = NSRect(x: 14 + width * CGFloat(column), y: y.rounded(),
                                     width: max(0, width - 12), height: 18)
            }
        }
    }

    func render(_ first: ComparisonSample?, _ second: ComparisonSample?,
                names: (String, String), mode: ComparisonMode) {
        func set(_ row: Int, _ column: Int, _ text: String, color: NSColor = .labelColor) {
            let field = fields[row][column]
            field.stringValue = text
            field.textColor = color
            field.toolTip = text
        }
        let dual: Bool
        if case .devices = mode { dual = true } else { dual = false }
        let headers = ["指标", names.0, names.1, dual ? "差值（1 − 2）" : "变化量", dual ? "采样时差" : "采样间隔"]
        for (column, name) in headers.enumerated() {
            set(0, column, name, color: .secondaryLabelColor)
        }
        for (index, key) in MetricKey.allCases.enumerated() {
            let row = index + 1
            set(row, 0, "\(key.displayName)  \(key.defaultUnit)")
            for (i, sample) in [first, second].enumerated() {
                if let value = sample?.values[key] {
                    set(row, i + 1, key.formatValue(value.number))
                } else {
                    set(row, i + 1, sample?.reasons[key] ?? sample?.status ?? "—", color: .secondaryLabelColor)
                }
            }
            let result: ComparisonResult
            if let first, let second { result = mode.compare(first, second, key: key) }
            else { result = .missing }
            switch result {
            case .missing:
                set(row, 3, "—", color: .secondaryLabelColor)
                set(row, 4, "—", color: .secondaryLabelColor)
            case .waiting:
                set(row, 2, "无新读数", color: .secondaryLabelColor)
                set(row, 3, "—", color: .secondaryLabelColor)
                set(row, 4, "—", color: .secondaryLabelColor)
            case .delta(let value, let seconds):
                set(row, 3, ComparisonResult.signed(value, for: key))
                set(row, 4, Self.gapText(seconds), color: .secondaryLabelColor)
            case .outOfSync(let seconds):
                set(row, 3, "不同步", color: .systemOrange)
                let text = Self.gapText(seconds)
                if case .devices(let limit) = mode, text == Self.gapText(limit) {
                    set(row, 4, "> " + text, color: .systemOrange)
                } else {
                    set(row, 4, text, color: .systemOrange)
                }
            }
            for (i, sample) in [first, second].enumerated() {
                if let reading = sample?.values[key], result != .waiting || i == 0 {
                    let source = reading.usesReceiptTime ? "接收时间" : "估计采样时间"
                    let time = ComparisonPage.timestamp(reading.sampledAt)
                    let number = key.formatValue(reading.number)
                    fields[row][i + 1].toolTip = "\(number) \(key.defaultUnit) · \(source) \(time)"
                }
            }
        }
    }

    static func gapText(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return String(format: "%.1f 秒", seconds) }
        return ComparisonPage.duration(seconds)
    }
}

@MainActor
class ComparisonPage: NSView {
    private let heading = NSTextField(labelWithString: "")
    private let caption = NSTextField(labelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    private let table = ComparisonTable(frame: .zero)
    private let toolbar = NSStackView()

    static func timestamp(_ stamp: Date) -> String {
        formatter.string(from: stamp)
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    static func duration(_ interval: TimeInterval) -> String {
        guard let seconds = Int(exactly: interval.rounded(.down)), seconds >= 0 else { return "—" }
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3600 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds / 3600) 小时 \(seconds / 60 % 60) 分"
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        caption.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        caption.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.maximumNumberOfLines = 2
        for label in [heading, caption, note] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        toolbar.alignment = .centerY
        toolbar.spacing = 8
        toolbar.addArrangedSubview(heading)
        toolbar.addArrangedSubview(NSView())
        for item in [toolbar, caption, table, note] {
            item.translatesAutoresizingMaskIntoConstraints = false
            addSubview(item)
            item.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            item.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 32),
            caption.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 4),
            table.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 12),
            table.heightAnchor.constraint(greaterThanOrEqualToConstant: 232),
            note.topAnchor.constraint(equalTo: table.bottomAnchor, constant: 10),
            note.heightAnchor.constraint(equalToConstant: 36),
            note.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func addAction(_ control: NSControl) {
        toolbar.addArrangedSubview(control)
    }

    func setHeading(_ title: String, caption summary: String, note explanation: String) {
        heading.stringValue = title
        caption.stringValue = summary
        note.stringValue = explanation
        for label in [heading, caption, note] { label.toolTip = label.stringValue }
    }

    func compare(_ first: ComparisonSample?, _ second: ComparisonSample?,
                 names: (String, String), mode: ComparisonMode) {
        table.render(first, second, names: names, mode: mode)
    }
}

@MainActor
final class DifferenceView: ComparisonPage {
    private let controller: MonitorController

    init(controller: MonitorController) {
        self.controller = controller
        super.init(frame: .zero)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    func refresh() {
        let settings = controller.settings
        let now = Date()
        let primary = ComparisonSample(controller, slot: .primary, now: now)
        let secondary = settings.isDualActive ? ComparisonSample(controller, slot: .secondary, now: now) : nil
        let mode = ComparisonMode.devices(interval: settings.pollInterval)
        let names = ("1 · \(settings.label(for: .primary))", "2 · \(settings.label(for: .secondary))")
        compare(primary, secondary, names: names, mode: mode)
        func receipt(_ sample: ComparisonSample) -> String {
            guard let date = sample.receivedAt else { return sample.status }
            return "\(sample.status) · \(Self.timestamp(date))"
        }
        if let secondary, case .devices(let limit) = mode {
            setHeading("双机实时差值",
                       caption: "1 号 \(receipt(primary))    /    2 号 \(receipt(secondary))",
                       note: "采样时差超过 \(ComparisonTable.gapText(limit)) 时不计算差值。未提供读数年龄时，用接收时间估算。\n设备精度和校准也会影响差值。请结合两台设备的摆放位置判断。")
        } else {
            setHeading("双机实时差值",
                       caption: "在设置中启用双传感器模式，并填写两台设备的不同地址。",
                       note: "启用后按 1 号读数减去 2 号读数计算差值。缺测、预热或过期的指标不参与比较。")
        }
    }
}
