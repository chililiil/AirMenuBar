import AppKit

extension SettingsForm {
    static func alertThreshold(_ raw: String, metric: MetricKey) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if metric == .co2 { return threshold(text).map(Double.init) }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !text.isEmpty, parts.count == 1 || (metric == .formaldehyde && parts.count == 2 && (1...3).contains(parts[1].count)),
              text.allSatisfy({ $0.isNumber || $0 == "." }), let value = Double(text),
              AlertRule.thresholdRange(for: metric).contains(value) else { return nil }
        return value
    }

    static func alertMinutes(_ raw: String, offline: Bool = false) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.allSatisfy(\.isNumber), let minutes = Int(text), ((offline ? 1 : 0)...60).contains(minutes) else { return nil }
        return minutes
    }
}

@MainActor
final class AlertSettingsView: NSStackView {
    private struct RuleControls {
        let metric: MetricKey
        let toggle: NSButton
        let threshold: NSTextField
        let duration: NSTextField
    }

    private var controls: [RuleControls] = []
    private let offline = NSButton(checkboxWithTitle: "设备离线", target: nil, action: nil)
    private let offlineDuration = NSTextField()
    let notificationStatus = NSTextField(wrappingLabelWithString: "")
    var testNotification: (() -> Void)?
    var onEdit: (() -> Void)?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 13
        func label(_ text: String, heading: Bool = false) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: heading ? 13 : 11.5, weight: heading ? .semibold : .regular)
            field.textColor = heading ? .labelColor : .secondaryLabelColor
            return field
        }
        func sized(_ view: NSView, _ width: CGFloat) -> NSView {
            view.widthAnchor.constraint(equalToConstant: width).isActive = true
            return view
        }
        func row(_ views: [NSView]) {
            let line = NSStackView(views: views)
            line.alignment = .centerY
            line.spacing = 8
            addArrangedSubview(line)
        }
        func number(_ field: NSTextField, _ description: String) -> NSTextField {
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.alignment = .right
            field.setAccessibilityLabel(description)
            field.identifier = .init(description)
            return field
        }
        func divider() {
            let box = NSBox()
            box.boxType = .separator
            addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        addArrangedSubview(label("持续达到阈值时通知", heading: true))
        addArrangedSubview(label("每台设备独立判断。持续时间可设为 0–60 分钟，0 表示立即提醒。"))
        row([sized(label("提醒指标"), 106), sized(label("阈值"), 80), sized(label("单位"), 70), label("持续时间")])
        for metric in AlertRule.metrics {
            let toggle = NSButton(checkboxWithTitle: metric.displayName, target: self, action: #selector(enabledChanged))
            toggle.identifier = .init("alert.\(metric.rawValue)")
            let threshold = number(NSTextField(), "\(metric.displayName) 阈值")
            let duration = number(NSTextField(), "\(metric.displayName) 持续时间")
            threshold.toolTip = Self.thresholdHint(metric)
            duration.toolTip = "0–60 分钟，0 表示立即提醒"
            controls.append(RuleControls(metric: metric, toggle: toggle, threshold: threshold, duration: duration))
            row([sized(toggle, 106), sized(threshold, 80), sized(label(metric.defaultUnit), 70),
                 sized(duration, 63), label("分钟")])
        }
        addArrangedSubview(label("CO₂ 阈值也用于日报，关闭通知时仍可编辑。"))
        divider()
        offline.target = self
        offline.action = #selector(enabledChanged)
        row([sized(offline, 106), label("持续"), sized(number(offlineDuration, "设备离线持续时间"), 63),
             label("分钟后提醒（1–60），重连后清除")])
        divider()
        addArrangedSubview(label("同一设备的同项提醒至少间隔 20 分钟。"))
        addArrangedSubview(label("CO₂ 需回落至阈值以下 100 ppm，其他指标需回落至阈值的 90%。"))
        let test = NSButton(title: "测试通知", target: self, action: #selector(sendTest))
        test.controlSize = .small
        notificationStatus.font = .systemFont(ofSize: 11)
        notificationStatus.textColor = .secondaryLabelColor
        notificationStatus.preferredMaxLayoutWidth = 320
        row([test, notificationStatus])
    }

    required init?(coder: NSCoder) { nil }

    private static func thresholdHint(_ metric: MetricKey) -> String {
        let range = AlertRule.thresholdRange(for: metric)
        let lower = metric.formatValue(range.lowerBound)
        let upper = metric.formatValue(range.upperBound)
        return "\(metric.displayName) 请输入 \(lower)–\(upper)" + (metric == .formaldehyde ? "，最多 3 位小数" : " 的整数")
    }

    @objc private func sendTest() { testNotification?() }

    @objc private func enabledChanged() {
        for row in controls {
            row.threshold.isEnabled = row.toggle.state == .on || row.metric == .co2
            row.duration.isEnabled = row.toggle.state == .on
        }
        offlineDuration.isEnabled = offline.state == .on
        onEdit?()
    }

    func load(_ settings: AppSettings) {
        for row in controls {
            let rule = settings.alertRule(for: row.metric)
            row.toggle.state = rule.enabled ? .on : .off
            row.threshold.stringValue = row.metric.formatValue(rule.threshold)
            row.duration.stringValue = String(rule.durationMinutes)
        }
        offline.state = settings.smartAlerts.offlineEnabled ? .on : .off
        offlineDuration.stringValue = String(settings.smartAlerts.offlineMinutes)
        enabledChanged()
    }

    // 关闭某项提醒时，忽略该项不可编辑的无效输入，允许用户直接停用。
    func validate(into settings: inout AppSettings) -> (String, NSTextField)? {
        var draft = settings
        for row in controls {
            var rule = draft.alertRule(for: row.metric)
            rule.enabled = row.toggle.state == .on
            if let threshold = SettingsForm.alertThreshold(row.threshold.stringValue, metric: row.metric) {
                rule.threshold = threshold
            } else if row.threshold.isEnabled { return (Self.thresholdHint(row.metric), row.threshold) }
            if let minutes = SettingsForm.alertMinutes(row.duration.stringValue) {
                rule.durationMinutes = minutes
            } else if rule.enabled { return ("持续时间应为 0–60 的整数。", row.duration) }
            draft.setAlertRule(rule, for: row.metric)
        }
        draft.smartAlerts.offlineEnabled = offline.state == .on
        if let minutes = SettingsForm.alertMinutes(offlineDuration.stringValue, offline: true) {
            draft.smartAlerts.offlineMinutes = minutes
        } else if draft.smartAlerts.offlineEnabled { return ("离线时间应为 1–60 的整数。", offlineDuration) }
        settings = draft
        return nil
    }
}
