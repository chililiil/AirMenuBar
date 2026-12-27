import AppKit

/// 自适应深浅色背景视图，避免 CALayer 颜色脱离 effectiveAppearance 导致深色模式错位
final class AdaptiveSurfaceView: NSView {
    var darkColor: NSColor = NSColor(white: 0.10, alpha: 0.36)
    var lightColor: NSColor = NSColor(white: 1.0, alpha: 0.32)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    override func layout() {
        super.layout()
        applyColor()
    }

    func applyColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = (isDark ? self.darkColor : self.lightColor).cgColor
        }
    }
}

/// 带鼠标悬浮高光和手型光标的液态玻璃圆形图标按钮
final class HoverGlassIconButton: NSView {
    private let glassView = NSGlassEffectView()
    private let highlightLayer = CALayer()
    private let button = NSButton()
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(symbol: String, fallbackTitle: String, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 28),
            heightAnchor.constraint(equalToConstant: 28)
        ])

        glassView.style = .regular
        glassView.cornerRadius = 14
        if #available(macOS 27.0, *) {
            glassView.effectIsInteractive = true
        }
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)
        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        let content = NSView()
        content.wantsLayer = true
        content.layer?.cornerRadius = 14
        content.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView = content

        highlightLayer.cornerRadius = 14
        content.layer?.addSublayer(highlightLayer)

        button.isBordered = false
        button.bezelStyle = .regularSquare
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: fallbackTitle) {
            button.image = img
            button.imageScaling = .scaleProportionallyDown
            button.contentTintColor = .labelColor
        } else {
            button.title = fallbackTitle
        }
        button.target = target
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: content.topAnchor),
            button.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            button.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        updateHighlight()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        highlightLayer.frame = bounds
        updateHighlight()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingArea { removeTrackingArea(old) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.set()
        updateHighlight()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
        updateHighlight()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHighlight()
    }

    private func updateHighlight() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if self.isHovered {
                self.highlightLayer.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.18)
                    : NSColor.black.withAlphaComponent(0.10)
                ).cgColor
                self.highlightLayer.borderWidth = 1.0
                self.highlightLayer.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.35)
                    : NSColor.black.withAlphaComponent(0.18)
                ).cgColor
            } else {
                self.highlightLayer.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.06)
                    : NSColor.white.withAlphaComponent(0.42)
                ).cgColor
                self.highlightLayer.borderWidth = 0.6
                self.highlightLayer.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.10)
                ).cgColor
            }
        }
    }
}

/// 带悬浮高光的底部圆角胶囊按钮（适配深浅色模式）
final class HoverPillButton: NSButton {
    private let isDestructive: Bool
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(title: String, isDestructive: Bool = false, target: AnyObject?, action: Selector) {
        self.isDestructive = isDestructive
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        self.isBordered = false
        self.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        self.wantsLayer = true
        self.layer?.cornerRadius = 7
        self.translatesAutoresizingMaskIntoConstraints = false
        self.contentTintColor = .labelColor
        self.setContentHuggingPriority(.required, for: .horizontal)
        updateStyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 18, height: 24)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingArea { removeTrackingArea(old) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.set()
        updateStyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
        updateStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    override func layout() {
        super.layout()
        updateStyle()
    }

    private func updateStyle() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if self.isHovered {
                if self.isDestructive {
                    self.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(isDark ? 0.30 : 0.16).cgColor
                    self.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.55).cgColor
                    self.contentTintColor = .systemRed
                } else {
                    self.layer?.backgroundColor = (isDark
                        ? NSColor.white.withAlphaComponent(0.20)
                        : NSColor.black.withAlphaComponent(0.12)
                    ).cgColor
                    self.layer?.borderColor = (isDark
                        ? NSColor.white.withAlphaComponent(0.32)
                        : NSColor.black.withAlphaComponent(0.20)
                    ).cgColor
                    self.contentTintColor = .labelColor
                }
                self.layer?.borderWidth = 1.0
            } else {
                self.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.10)
                    : NSColor.black.withAlphaComponent(0.06)
                ).cgColor
                self.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.10)
                ).cgColor
                self.layer?.borderWidth = 0.7
                self.contentTintColor = .labelColor
            }
        }
    }
}

final class MetricCardView: NSView {
    let metric: MetricKey
    private let glassView = NSGlassEffectView()
    private let scrimView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "--")
    private let unitLabel = NSTextField(labelWithString: "")
    private var isSelectedForChart = false
    private var isHovered = false
    private var currentAlertAccent: NSColor?
    private var trackingArea: NSTrackingArea?
    var onClick: ((MetricKey) -> Void)?

    init(metric: MetricKey) {
        self.metric = metric
        super.init(frame: .zero)
        setupUI()
        updateVisualHierarchy()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        glassView.style = .regular
        glassView.cornerRadius = 12
        if #available(macOS 27.0, *) {
            glassView.effectIsInteractive = true
        }
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        scrimView.wantsLayer = true
        scrimView.layer?.cornerRadius = 12
        scrimView.layer?.borderWidth = 1.0
        scrimView.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView = scrimView

        titleLabel.stringValue = metric.displayName
        titleLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .bold)
        valueLabel.textColor = .labelColor
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        unitLabel.stringValue = metric.defaultUnit
        unitLabel.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        unitLabel.textColor = .secondaryLabelColor
        unitLabel.translatesAutoresizingMaskIntoConstraints = false

        scrimView.addSubview(titleLabel)
        scrimView.addSubview(valueLabel)
        scrimView.addSubview(unitLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: scrimView.topAnchor, constant: 7),
            titleLabel.leadingAnchor.constraint(equalTo: scrimView.leadingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrimView.trailingAnchor, constant: -6),

            valueLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            valueLabel.leadingAnchor.constraint(equalTo: scrimView.leadingAnchor, constant: 10),
            valueLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrimView.trailingAnchor, constant: -6),

            unitLabel.topAnchor.constraint(equalTo: valueLabel.bottomAnchor, constant: 1),
            unitLabel.leadingAnchor.constraint(equalTo: scrimView.leadingAnchor, constant: 10),
            unitLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrimView.trailingAnchor, constant: -6),
            unitLabel.bottomAnchor.constraint(equalTo: scrimView.bottomAnchor, constant: -6)
        ])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingArea { removeTrackingArea(old) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.set()
        updateVisualHierarchy()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
        updateVisualHierarchy()
    }

    func setSelected(_ selected: Bool) {
        isSelectedForChart = selected
        updateVisualHierarchy()
    }

    func update(reading: SensorReading?, isStaleOffline: Bool, condition: ReadingFreshness = .missing) {
        currentAlertAccent = nil
        if condition == .fresh, let reading, reading.isUsable, let val = reading.value {
            valueLabel.stringValue = metric.formatValue(val)
            unitLabel.stringValue = reading.unit
            if isStaleOffline {
                valueLabel.textColor = .secondaryLabelColor
            } else {
                let color = valueColor(for: val)
                valueLabel.textColor = color
                if color == .systemRed {
                    currentAlertAccent = .systemRed
                } else if color == .systemOrange {
                    currentAlertAccent = .systemOrange
                }
            }
        } else if condition != .missing {
            valueLabel.stringValue = "--"
            valueLabel.textColor = .tertiaryLabelColor
            unitLabel.stringValue = condition.label
        } else {
            valueLabel.stringValue = "--"
            valueLabel.textColor = .tertiaryLabelColor
            unitLabel.stringValue = metric.defaultUnit
        }
        updateVisualHierarchy()
    }

    private func valueColor(for value: Double) -> NSColor {
        switch metric {
        case .co2:
            if value >= 1500 { return .systemRed }
            if value >= 1000 { return .systemOrange }
            return .labelColor
        case .pm25, .pm10:
            if value >= 75 { return .systemRed }
            if value >= 35 { return .systemOrange }
            return .labelColor
        case .tvoc:
            if value >= 500 { return .systemOrange }
            return .labelColor
        default:
            return .labelColor
        }
    }

    private func updateVisualHierarchy() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let baseFill: NSColor
            if isDark {
                baseFill = self.isHovered
                    ? NSColor(white: 0.21, alpha: 0.78)
                    : NSColor(white: 0.13, alpha: 0.68)
            } else {
                baseFill = self.isHovered
                    ? NSColor(white: 1.0, alpha: 0.88)
                    : NSColor(white: 1.0, alpha: 0.72)
            }
            self.scrimView.layer?.backgroundColor = baseFill.cgColor

            if let accent = self.currentAlertAccent {
                self.glassView.tintColor = accent.withAlphaComponent(isDark ? 0.20 : 0.14)
                let borderAlpha: CGFloat = self.isSelectedForChart ? 0.90 : (self.isHovered ? 0.72 : 0.48)
                self.scrimView.layer?.borderColor = accent.withAlphaComponent(borderAlpha).cgColor
                self.scrimView.layer?.borderWidth = (self.isSelectedForChart || self.isHovered) ? 1.5 : 1.0
            } else if self.isSelectedForChart {
                self.glassView.tintColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.18 : 0.12)
                self.scrimView.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(self.isHovered ? 0.95 : 0.78).cgColor
                self.scrimView.layer?.borderWidth = 1.5
            } else if self.isHovered {
                self.glassView.tintColor = nil
                self.scrimView.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.34)
                    : NSColor.black.withAlphaComponent(0.22)
                ).cgColor
                self.scrimView.layer?.borderWidth = 1.1
            } else {
                self.glassView.tintColor = nil
                self.scrimView.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.10)
                ).cgColor
                self.scrimView.layer?.borderWidth = 0.8
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualHierarchy()
    }

    override func layout() {
        super.layout()
        updateVisualHierarchy()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(metric)
    }
}

final class PopoverViewController: NSViewController {
    private let controller: MonitorController

    var onOpenSettings: (() -> Void)?
    var onOpenHistory: ((MetricKey, SensorSlot) -> Void)?
    var onOpenAnalysis: (() -> Void)?
    var onQuit: (() -> Void)?

    private var activeSlot: SensorSlot = .primary

    private let statusDot = NSView()
    private let titleLabel = NSTextField(labelWithString: AppIdentity.displayName)
    private let subtitleLabel = NSTextField(labelWithString: "等待数据…")

    // 双传感器切换与对比栏（仅双传感器模式启用时显示）
    private let dualSectionStack = NSStackView()
    private let sensorSegmented = NSSegmentedControl()
    private let dualSummaryLabel = NSTextField(labelWithString: "")

    private var metricCards: [MetricKey: MetricCardView] = [:]
    private let hchoGlassView = NSGlassEffectView()
    private let hchoScrim = AdaptiveSurfaceView()
    private let hchoLabel = NSTextField(labelWithString: "")
    private var hchoHeightConstraint: NSLayoutConstraint?

    private let chartSegmented = NSSegmentedControl()
    private var chartMetrics: [MetricKey] = MetricKey.primarySix
    private var selectedChartMetric: MetricKey = .co2
    private let chartView = TrendChartView()
    private let chartCaptionLabel = NSTextField(labelWithString: "近 1 小时趋势")

    private let metaLabel = NSTextField(labelWithString: "")
    private let alertBannerLabel = NSTextField(wrappingLabelWithString: "")
    private let copyFeedbackLabel = NSTextField(labelWithString: "")

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    init(controller: MonitorController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let glassContainer = NSGlassEffectContainerView(frame: NSRect(x: 0, y: 0, width: 372, height: 446))
        glassContainer.spacing = 4
        glassContainer.translatesAutoresizingMaskIntoConstraints = false

        let contentRoot = AdaptiveSurfaceView()
        contentRoot.darkColor = NSColor(white: 0.08, alpha: 0.28)
        contentRoot.lightColor = NSColor(white: 1.0, alpha: 0.28)
        contentRoot.translatesAutoresizingMaskIntoConstraints = false
        glassContainer.contentView = contentRoot

        self.view = glassContainer
        buildLayout(in: contentRoot)
        renderAll()
    }

    private func buildLayout(in container: NSView) {
        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 10
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            mainStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            mainStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            mainStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            container.widthAnchor.constraint(equalToConstant: 372)
        ])

        // 1. Header
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4.5
        statusDot.layer?.backgroundColor = NSColor.systemGray.cgColor
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 9),
            statusDot.heightAnchor.constraint(equalToConstant: 9)
        ])

        titleLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 1

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let refreshIconBtn = HoverGlassIconButton(symbol: "arrow.clockwise", fallbackTitle: "刷新", target: self, action: #selector(handleRefresh))
        refreshIconBtn.toolTip = "立即刷新"
        let settingsIconBtn = HoverGlassIconButton(symbol: "gearshape", fallbackTitle: "设置", target: self, action: #selector(handleOpenSettings))
        settingsIconBtn.toolTip = "打开设置"

        headerRow.addArrangedSubview(statusDot)
        headerRow.addArrangedSubview(titleStack)
        headerRow.addArrangedSubview(spacer)
        headerRow.addArrangedSubview(refreshIconBtn)
        headerRow.addArrangedSubview(settingsIconBtn)

        mainStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 1.5 双传感器切换栏（默认隐藏，开启双传感器模式时展示）
        dualSectionStack.orientation = .vertical
        dualSectionStack.alignment = .leading
        dualSectionStack.spacing = 4
        dualSectionStack.translatesAutoresizingMaskIntoConstraints = false

        sensorSegmented.segmentCount = 2
        sensorSegmented.selectedSegment = 0
        sensorSegmented.controlSize = .small
        sensorSegmented.segmentStyle = .rounded
        sensorSegmented.target = self
        sensorSegmented.action = #selector(handleSensorSlotChanged)
        sensorSegmented.translatesAutoresizingMaskIntoConstraints = false

        dualSummaryLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        dualSummaryLabel.textColor = .secondaryLabelColor
        dualSummaryLabel.lineBreakMode = .byTruncatingTail

        dualSectionStack.addArrangedSubview(sensorSegmented)
        dualSectionStack.addArrangedSubview(dualSummaryLabel)
        sensorSegmented.widthAnchor.constraint(equalTo: dualSectionStack.widthAnchor).isActive = true
        dualSummaryLabel.widthAnchor.constraint(equalTo: dualSectionStack.widthAnchor).isActive = true
        dualSectionStack.isHidden = true

        mainStack.addArrangedSubview(dualSectionStack)
        dualSectionStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 2. 顶部 6 项核心实时数值卡片
        let gridStack = NSStackView()
        gridStack.orientation = .vertical
        gridStack.spacing = 8
        gridStack.translatesAutoresizingMaskIntoConstraints = false

        let topRowKeys: [MetricKey] = [.co2, .pm25, .pm10]
        let bottomRowKeys: [MetricKey] = [.tvoc, .temperature, .humidity]

        for rowKeys in [topRowKeys, bottomRowKeys] {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false

            for key in rowKeys {
                let card = MetricCardView(metric: key)
                card.translatesAutoresizingMaskIntoConstraints = false
                card.heightAnchor.constraint(equalToConstant: 66).isActive = true
                card.onClick = { [weak self] clickedMetric in
                    self?.selectChartMetric(clickedMetric)
                }
                metricCards[key] = card
                row.addArrangedSubview(card)
            }
            gridStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: gridStack.widthAnchor).isActive = true
        }

        mainStack.addArrangedSubview(gridStack)
        gridStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 3. 可选甲醛（HCHO）横条
        hchoGlassView.style = .regular
        hchoGlassView.cornerRadius = 10
        hchoGlassView.translatesAutoresizingMaskIntoConstraints = false
        hchoGlassView.isHidden = true

        hchoScrim.darkColor = NSColor(white: 0.13, alpha: 0.68)
        hchoScrim.lightColor = NSColor(white: 1.0, alpha: 0.72)
        hchoScrim.layer?.cornerRadius = 10
        hchoScrim.translatesAutoresizingMaskIntoConstraints = false
        hchoGlassView.contentView = hchoScrim

        hchoLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        hchoLabel.textColor = .labelColor
        hchoLabel.translatesAutoresizingMaskIntoConstraints = false
        hchoScrim.addSubview(hchoLabel)
        NSLayoutConstraint.activate([
            hchoLabel.leadingAnchor.constraint(equalTo: hchoScrim.leadingAnchor, constant: 12),
            hchoLabel.trailingAnchor.constraint(equalTo: hchoScrim.trailingAnchor, constant: -12),
            hchoLabel.centerYAnchor.constraint(equalTo: hchoScrim.centerYAnchor)
        ])
        hchoHeightConstraint = hchoGlassView.heightAnchor.constraint(equalToConstant: 0)
        hchoHeightConstraint?.isActive = true

        mainStack.addArrangedSubview(hchoGlassView)
        hchoGlassView.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 4. 趋势图区域
        chartCaptionLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        chartCaptionLabel.textColor = .secondaryLabelColor
        chartCaptionLabel.lineBreakMode = .byTruncatingTail
        chartCaptionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let history = NSButton(title: "历史记录…", target: self, action: #selector(handleHistory))
        history.controlSize = .small
        history.bezelStyle = .inline
        history.toolTip = "查看最近 24 小时、7 天或 30 天，导出 CSV 和管理本地记录"
        history.setContentCompressionResistancePriority(.required, for: .horizontal)
        let analysis = NSButton(title: "分析…", target: self, action: #selector(handleAnalysis))
        analysis.controlSize = .small
        analysis.bezelStyle = .inline
        analysis.toolTip = "每日报告、通风分析和双机差值"
        analysis.setContentCompressionResistancePriority(.required, for: .horizontal)
        let chartHeader = NSStackView(views: [chartCaptionLabel, NSView(), history, analysis])
        chartHeader.alignment = .centerY
        chartHeader.spacing = 5
        mainStack.addArrangedSubview(chartHeader)
        chartHeader.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        configureSegmentedControl(metrics: MetricKey.primarySix)
        chartSegmented.controlSize = .small
        chartSegmented.segmentStyle = .rounded
        chartSegmented.target = self
        chartSegmented.action = #selector(handleSegmentChanged)
        chartSegmented.translatesAutoresizingMaskIntoConstraints = false
        mainStack.addArrangedSubview(chartSegmented)
        chartSegmented.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        let chartGlass = NSGlassEffectView()
        chartGlass.style = .regular
        chartGlass.cornerRadius = 12
        chartGlass.translatesAutoresizingMaskIntoConstraints = false
        chartView.translatesAutoresizingMaskIntoConstraints = false
        chartGlass.contentView = chartView
        chartGlass.heightAnchor.constraint(equalToConstant: 120).isActive = true
        mainStack.addArrangedSubview(chartGlass)
        chartGlass.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 5. 异常/状态提示
        alertBannerLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        alertBannerLabel.textColor = .systemOrange
        alertBannerLabel.isHidden = true
        mainStack.addArrangedSubview(alertBannerLabel)
        alertBannerLabel.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 6. 元信息
        metaLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.maximumNumberOfLines = 2
        metaLabel.lineBreakMode = .byTruncatingMiddle
        mainStack.addArrangedSubview(metaLabel)
        metaLabel.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 7. 分割线 + 底部操作栏（全部带悬浮高光）
        let divider = NSBox()
        divider.boxType = .separator
        mainStack.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        let footerRow = NSStackView()
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 6

        let copyBtn = HoverPillButton(title: "复制 JSON", target: self, action: #selector(handleCopyJSON))
        let webBtn = HoverPillButton(title: "打开 WebUI", target: self, action: #selector(handleOpenWebUI))
        let quitBtn = HoverPillButton(title: "退出", isDestructive: true, target: self, action: #selector(handleQuit))

        copyFeedbackLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        copyFeedbackLabel.textColor = .systemGreen
        copyFeedbackLabel.stringValue = ""

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        footerRow.addArrangedSubview(copyBtn)
        footerRow.addArrangedSubview(webBtn)
        footerRow.addArrangedSubview(copyFeedbackLabel)
        footerRow.addArrangedSubview(footerSpacer)
        footerRow.addArrangedSubview(quitBtn)

        mainStack.addArrangedSubview(footerRow)
        footerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        updateCardSelectionHighlights()
    }

    private func configureSegmentedControl(metrics: [MetricKey]) {
        chartMetrics = metrics
        chartSegmented.segmentCount = metrics.count
        for (idx, key) in metrics.enumerated() {
            chartSegmented.setLabel(key.shortChartLabel, forSegment: idx)
        }
        if let selectedIdx = metrics.firstIndex(of: selectedChartMetric) {
            chartSegmented.selectedSegment = selectedIdx
        } else {
            selectedChartMetric = .co2
            chartSegmented.selectedSegment = 0
        }
        updateCardSelectionHighlights()
    }

    private func selectChartMetric(_ metric: MetricKey) {
        selectedChartMetric = metric
        if let idx = chartMetrics.firstIndex(of: metric) {
            chartSegmented.selectedSegment = idx
        }
        updateCardSelectionHighlights()
        updateChart()
    }

    private func updateCardSelectionHighlights() {
        for (key, card) in metricCards {
            card.setSelected(key == selectedChartMetric)
        }
    }

    func renderAll() {
        guard isViewLoaded else { return }

        let settings = controller.settings
        let now = Date()
        if !settings.isDualActive {
            activeSlot = .primary
            dualSectionStack.isHidden = true
        } else {
            dualSectionStack.isHidden = false
            sensorSegmented.setLabel(segmentTitle(for: .primary, now: now), forSegment: 0)
            sensorSegmented.setLabel(segmentTitle(for: .secondary, now: now), forSegment: 1)
            sensorSegmented.selectedSegment = activeSlot.rawValue
            dualSummaryLabel.stringValue = buildDualComparisonLine(now: now)
        }

        let state = controller.state(for: activeSlot)
        let host = settings.host(for: activeSlot)
        let slotPrefix = settings.isDualActive ? "\(settings.label(for: activeSlot)) · " : ""

        switch state {
        case .loading:
            statusDot.layer?.backgroundColor = NSColor.systemGray.cgColor
            titleLabel.stringValue = "\(slotPrefix)\(AppIdentity.displayName)"
            subtitleLabel.stringValue = host.isEmpty ? "请在设置中填写检测仪地址" : "正在连接 \(host)…"
            alertBannerLabel.isHidden = true
            for key in MetricKey.primarySix {
                metricCards[key]?.update(reading: nil, isStaleOffline: false)
            }
            updateFormaldehydeBanner(snapshot: nil)
            metaLabel.stringValue = host.isEmpty ? "尚未配置设备" : "设备地址：\(host) · 等待首次响应"

        case .connected(let snap):
            let name = settings.isDualActive ? settings.label(for: activeSlot) : (snap.deviceName ?? "空气检测仪")
            titleLabel.stringValue = AppIdentity.menuPrefix + [name, snap.hardwareModel].compactMap { $0 }.joined(separator: " · ")
            var subParts: [String] = []
            let conditions = MetricKey.allCases.map {
                snap.freshness(for: $0, at: now, pollInterval: settings.pollInterval)
            }
            let live = conditions.contains(.fresh)
            statusDot.layer?.backgroundColor = (live ? NSColor.systemGreen : NSColor.systemOrange).cgColor
            if conditions.contains(.expired) { subParts.append(live ? "部分过期" : "读数已过期") }
            if let warmup = snap.co2WarmupRemaining, conditions.contains(.warmingUp) {
                subParts.append("CO₂ 预热中（上报剩余 \(warmup) 秒）")
            }
            if !live && subParts.isEmpty { subParts.append("在线，暂无有效读数") }
            if let ver = snap.firmwareVersion, !ver.isEmpty {
                subParts.append(ver.lowercased().hasPrefix("v") ? ver : "v\(ver)")
            }
            if let rssi = snap.rssi { subParts.append("Wi-Fi \(rssi) dBm") }
            subtitleLabel.stringValue = subParts.isEmpty ? "在线" : subParts.joined(separator: " · ")

            alertBannerLabel.isHidden = true
            for key in MetricKey.primarySix {
                metricCards[key]?.update(reading: snap.reading(for: key), isStaleOffline: false,
                                         condition: snap.freshness(for: key, at: now, pollInterval: settings.pollInterval))
            }
            updateFormaldehydeBanner(snapshot: snap, now: now)

            let timeStr = Self.timeFormatter.string(from: snap.timestamp)
            metaLabel.stringValue = "更新于 \(timeStr) · 地址：\(snap.deviceHost)\n接口：\(snap.endpointPath)"

        case .unmatched(let endpoint, let body, let ts):
            statusDot.layer?.backgroundColor = NSColor.systemYellow.cgColor
            titleLabel.stringValue = "\(slotPrefix)\(AppIdentity.displayName)"
            subtitleLabel.stringValue = "未获得可识别的传感器数据"
            alertBannerLabel.stringValue = body.isEmpty ? "设备已响应，请检查接口或固件版本。" : "设备返回错误或格式不匹配，可点“复制 JSON”查看响应。"
            alertBannerLabel.isHidden = false
            for key in MetricKey.primarySix {
                metricCards[key]?.update(reading: nil, isStaleOffline: false)
            }
            updateFormaldehydeBanner(snapshot: nil)
            let timeStr = Self.timeFormatter.string(from: ts)
            metaLabel.stringValue = "时间：\(timeStr) · 地址：\(host)\n接口：\(endpoint)"

        case .authRequired(let statusCode, let endpoint, let ts):
            statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            titleLabel.stringValue = "\(slotPrefix)\(AppIdentity.displayName)"
            subtitleLabel.stringValue = "设备接口需要鉴权（HTTP \(statusCode)）"
            alertBannerLabel.stringValue = "接口返回 HTTP \(statusCode)，当前版本未配置鉴权凭据，请在设备 WebUI 检查访问设置。"
            alertBannerLabel.isHidden = false
            for key in MetricKey.primarySix {
                metricCards[key]?.update(reading: nil, isStaleOffline: false)
            }
            updateFormaldehydeBanner(snapshot: nil)
            let timeStr = Self.timeFormatter.string(from: ts)
            metaLabel.stringValue = "时间：\(timeStr) · 地址：\(host)\n接口：\(endpoint)"

        case .offline(let reason, let lastSnap, let ts):
            statusDot.layer?.backgroundColor = NSColor.systemRed.cgColor
            titleLabel.stringValue = "\(AppIdentity.menuPrefix)\(slotPrefix)离线"
            subtitleLabel.stringValue = reason
            alertBannerLabel.stringValue = lastSnap == nil ? "连接中断，将自动重试。" : "灰色读数为上次成功采样，当前设备离线。"
            alertBannerLabel.isHidden = false

            for key in MetricKey.primarySix {
                let lastStatus = lastSnap.map { $0.freshness(for: key, at: $0.timestamp, pollInterval: settings.pollInterval) }
                metricCards[key]?.update(reading: lastSnap?.reading(for: key), isStaleOffline: true, condition: lastStatus ?? .missing)
            }
            updateFormaldehydeBanner(snapshot: nil)

            let timeStr = Self.timeFormatter.string(from: ts)
            if let last = lastSnap {
                let lastStr = Self.timeFormatter.string(from: last.timestamp)
                metaLabel.stringValue = "最近尝试 \(timeStr)（上次成功 \(lastStr)）\n地址：\(host) · 接口：\(last.endpointPath)"
            } else {
                metaLabel.stringValue = "最近尝试 \(timeStr) · 地址：\(host)"
            }
        }

        titleLabel.toolTip = titleLabel.stringValue
        subtitleLabel.toolTip = subtitleLabel.stringValue
        metaLabel.toolTip = metaLabel.stringValue
        updateChart()
    }

    private func segmentTitle(for slot: SensorSlot, now: Date) -> String {
        let label = controller.settings.label(for: slot)
        switch controller.state(for: slot) {
        case .connected(let snap):
            if let co2 = snap.freshValue(for: .co2, at: now, pollInterval: controller.settings.pollInterval) {
                return "\(label) · \(MetricKey.co2.formatValue(co2))"
            }
            let condition = snap.freshness(for: .co2, at: now, pollInterval: controller.settings.pollInterval)
            if condition == .warmingUp || condition == .expired { return "\(label) · \(condition.label)" }
            return "\(label) · 在线"
        case .offline:
            return "\(label) · 离线"
        case .loading:
            return "\(label) · 连接中"
        case .authRequired:
            return "\(label) · 需鉴权"
        case .unmatched:
            return "\(label) · ?"
        }
    }

    private func buildDualComparisonLine(now: Date) -> String {
        let s = controller.settings
        let pSnap = controller.primaryState.liveSnapshot
        let sSnap = controller.secondaryState.liveSnapshot

        func brief(_ label: String, _ snap: AirQualitySnapshot?) -> String {
            guard let snap = snap else { return "\(label) --" }
            let co2 = snap.freshValue(for: .co2, at: now, pollInterval: s.pollInterval).map { "CO₂ \(MetricKey.co2.formatValue($0))" } ?? "CO₂ --"
            let temp = snap.freshValue(for: .temperature, at: now, pollInterval: s.pollInterval).map { String(format: "%.1f°C", $0) } ?? "--°C"
            return "\(label) \(co2) · \(temp)"
        }
        return "\(brief(s.label(for: .primary), pSnap))  |  \(brief(s.label(for: .secondary), sSnap))"
    }

    private func updateFormaldehydeBanner(snapshot: AirQualitySnapshot?, now: Date = Date()) {
        if let snap = snapshot,
           let reading = snap.reading(for: .formaldehyde),
           let val = snap.freshValue(for: .formaldehyde, at: now, pollInterval: controller.settings.pollInterval) {
            hchoLabel.stringValue = "甲醛（HCHO）  \(MetricKey.formaldehyde.formatValue(val)) \(reading.unit)"
            hchoGlassView.isHidden = false
            hchoHeightConstraint?.constant = 30

        } else if let snap = snapshot, snap.formaldehydePresent == true ||
                    snap.freshness(for: .formaldehyde, at: now, pollInterval: controller.settings.pollInterval) == .expired {
            let condition = snap.freshness(for: .formaldehyde, at: now, pollInterval: controller.settings.pollInterval)
            hchoLabel.stringValue = "甲醛（HCHO）  \(condition.label)"
            hchoGlassView.isHidden = false
            hchoHeightConstraint?.constant = 30
        } else {
            hchoGlassView.isHidden = true
            hchoHeightConstraint?.constant = 0
        }
        // 双机中仅一台装有甲醛模块时，切换设备仍可查看这一小时内的有效样本。
        let hasHCHO = controller.primaryHistory.contains(.formaldehyde) ||
            (controller.settings.isDualActive && controller.secondaryHistory.contains(.formaldehyde))
        let desired = hasHCHO ? MetricKey.primarySix + [.formaldehyde] : MetricKey.primarySix
        if chartMetrics != desired { configureSegmentedControl(metrics: desired) }
    }

    private func updateChart() {
        let unit = selectedChartMetric.defaultUnit
        let threshold = controller.settings.chartThreshold(for: selectedChartMetric)
        if controller.settings.isDualActive {
            let pPts = controller.primaryHistory.points(for: selectedChartMetric)
            let sPts = controller.secondaryHistory.points(for: selectedChartMetric)
            chartView.update(
                metric: selectedChartMetric,
                primaryPoints: pPts,
                secondaryPoints: sPts,
                primaryLegend: controller.settings.label(for: .primary),
                secondaryLegend: controller.settings.label(for: .secondary),
                highlightedSlot: activeSlot,
                threshold: threshold
            )
            chartCaptionLabel.stringValue = "\(selectedChartMetric.displayName)（\(unit)）· 近 1 小时（\(pPts.count)/\(sPts.count) 点）"
        } else {
            let pts = controller.primaryHistory.points(for: selectedChartMetric)
            chartView.update(metric: selectedChartMetric, primaryPoints: pts, threshold: threshold)
            chartCaptionLabel.stringValue = "\(selectedChartMetric.displayName)（\(unit)）· 近 1 小时趋势（\(pts.count) 点）"
        }
    }

    // MARK: - Actions

    @objc private func handleSensorSlotChanged() {
        activeSlot = (sensorSegmented.selectedSegment == 1) ? .secondary : .primary
        renderAll()
    }

    @objc private func handleSegmentChanged() {
        let idx = chartSegmented.selectedSegment
        guard idx >= 0, idx < chartMetrics.count else { return }
        selectedChartMetric = chartMetrics[idx]
        updateCardSelectionHighlights()
        updateChart()
    }

    @objc private func handleRefresh() {
        controller.refreshNow()
    }

    @objc private func handleHistory() {
        onOpenHistory?(selectedChartMetric, activeSlot)
    }

    @objc private func handleAnalysis() { onOpenAnalysis?() }

    @objc private func handleCopyJSON() {
        guard let raw = controller.state(for: activeSlot).latestRawJSON, !raw.isEmpty else {
            showCopyFeedback("暂无 JSON")
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(raw, forType: .string)
        showCopyFeedback("已复制")
    }

    private func showCopyFeedback(_ text: String) {
        copyFeedbackLabel.stringValue = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            if self?.copyFeedbackLabel.stringValue == text {
                self?.copyFeedbackLabel.stringValue = ""
            }
        }
    }

    @objc private func handleOpenWebUI() {
        let host = controller.settings.host(for: activeSlot)
        if !host.isEmpty, let url = URL(string: "http://\(host)") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func handleOpenSettings() {
        onOpenSettings?()
    }

    @objc private func handleQuit() {
        onQuit?()
    }
}
