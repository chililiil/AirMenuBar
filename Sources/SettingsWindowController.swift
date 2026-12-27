import AppKit

/// 尚未保存的设备地址。扫描结果只补空位，避免改动用户给设备分配的名称与位置。
struct SettingsForm {
    var primary: String
    var secondary: String
    let dual: Bool

    var primaryHost: String? { AppSettings.validatedHost(primary) }
    var secondaryHost: String? { AppSettings.validatedHost(secondary) }

    mutating func fillEmptyHosts(from addresses: [String]) {
        let candidates = addresses.compactMap(AppSettings.validatedHost)
        let reserved = dual ? secondaryHost : nil
        if primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let first = candidates.first(where: { $0 != reserved }) {
            primary = first
        }
        let selected = primaryHost
        if dual, secondary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let second = candidates.first(where: { $0 != selected }) {
            secondary = second
        }
    }

    mutating func select(_ address: String, for slot: SensorSlot) -> Bool {
        guard let host = AppSettings.validatedHost(address) else { return false }
        switch slot {
        case .primary:
            guard !dual || host != secondaryHost else { return false }
            primary = host
        case .secondary:
            guard dual, host != primaryHost else { return false }
            secondary = host
        }
        return true
    }

    static func pollInterval(_ text: String) -> TimeInterval? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.allSatisfy({ $0.isNumber || $0 == "." }),
              let seconds = TimeInterval(value), seconds.isFinite,
              (AppSettings.minPollInterval...AppSettings.maxPollInterval).contains(seconds) else { return nil }
        return seconds
    }

    static func intervalText(_ seconds: TimeInterval) -> String {
        if let whole = Int(exactly: seconds) { return String(whole) }
        return String(seconds)
    }

    static func threshold(_ text: String) -> Int? {
        guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              AppSettings.clampCO2Threshold(value) == value else { return nil }
        return value
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    var onOpenHistory: (() -> Void)?
    var onClose: (() -> Void)?

    @objc private func handleHistory() {
        onOpenHistory?()
    }

    private let controller: MonitorController

    private let primaryLabelField = NSTextField()
    private let hostField = NSTextField()

    private let dualToggle = NSButton(checkboxWithTitle: "开启双传感器模式（同时监测室内两处空气质量）", target: nil, action: nil)
    private let secondaryLabelField = NSTextField()
    private let secondaryHostField = NSTextField()
    private let dualBarModePopup = NSPopUpButton(frame: .zero, pullsDown: false)

    private let scanButton = NSButton(title: "自动扫描局域网设备", target: nil, action: nil)
    private let scanSpinner = NSProgressIndicator()
    private let scanStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let discoveredPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private var discoveredDevices: [DiscoveredSensorDevice] = []
    private var activeScanner: DeviceScanner?

    private let intervalField = NSTextField()
    private let intervalStepper = NSStepper()

    private var metricCheckboxes: [(MetricKey, NSButton)] = []
    private let barPreviewLabel = NSTextField(wrappingLabelWithString: "")

    private let pageSelector = NSSegmentedControl(labels: ["设备与显示", "智能提醒"], trackingMode: .selectOne, target: nil, action: nil)
    private let general = NSStackView()
    private let alerts = AlertSettingsView()
    private let login: LoginItemView
    private var notifStatusLabel: NSTextField { alerts.notificationStatus }
    private let validationLabel = NSTextField(labelWithString: "")
    private var notificationRequestID = UUID()

    init(controller: MonitorController, loginService: any LoginItemManaging = BetaLoginItem()) {
        self.controller = controller
        login = LoginItemView(service: loginService)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 472, height: 560),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "\(AppIdentity.displayName) 设置"
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
        buildUI()
        loadCurrentSettings()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showAndActivate() {
        if window?.isVisible != true {
            loadCurrentSettings()
            let requestID = UUID()
            notificationRequestID = requestID
            controller.refreshNotificationStatus { [weak self] status in
                guard self?.notificationRequestID == requestID else { return }
                self?.notifStatusLabel.stringValue = "通知状态：\(status)"
            }
            window?.center()
        }
        showWindow(nil)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        login.reload(keepingEdits: true)
    }

    @objc private func changePage() {
        showPage(pageSelector.selectedSegment)
    }

    private func showPage(_ index: Int) {
        pageSelector.selectedSegment = index
        general.isHidden = index != 0
        alerts.isHidden = index != 1
        validationLabel.stringValue = ""
    }

    func windowWillClose(_ notification: Notification) {
        stopScanIfRunning()
        notificationRequestID = UUID()
        clearScanResults()
        onClose?()
    }

    private func buildUI() {
        guard let window = self.window else { return }

        let glassRoot = NSGlassEffectView(frame: window.contentLayoutRect)
        glassRoot.style = .regular
        glassRoot.cornerRadius = 16
        glassRoot.autoresizingMask = [.width, .height]

        let innerContainer = AdaptiveSurfaceView()
        innerContainer.darkColor = NSColor(white: 0.11, alpha: 0.80)
        innerContainer.lightColor = NSColor(white: 0.97, alpha: 0.82)
        innerContainer.translatesAutoresizingMaskIntoConstraints = false
        glassRoot.contentView = innerContainer
        window.contentView = glassRoot

        let rootStack = general
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 9
        pageSelector.target = self
        pageSelector.action = #selector(changePage)
        pageSelector.segmentDistribution = .fillEqually
        pageSelector.setAccessibilityLabel("设置分类")
        alerts.testNotification = { [weak self] in self?.handleTestNotification() }
        alerts.onEdit = { [weak self] in self?.validationLabel.stringValue = "" }
        pageSelector.translatesAutoresizingMaskIntoConstraints = false
        innerContainer.addSubview(pageSelector)
        NSLayoutConstraint.activate([
            pageSelector.topAnchor.constraint(equalTo: innerContainer.topAnchor, constant: 37),
            pageSelector.centerXAnchor.constraint(equalTo: innerContainer.centerXAnchor),
            pageSelector.widthAnchor.constraint(equalToConstant: 260)
        ])
        for page in [general, alerts] {
            page.translatesAutoresizingMaskIntoConstraints = false
            innerContainer.addSubview(page)
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: pageSelector.bottomAnchor, constant: 16),
                page.leadingAnchor.constraint(equalTo: innerContainer.leadingAnchor, constant: 20),
                page.trailingAnchor.constraint(equalTo: innerContainer.trailingAnchor, constant: -20)
            ])
        }

        // 1. 传感器 1
        rootStack.addArrangedSubview(makeSectionLabel("设备连接（可粘贴局域网设备的 HTTP 地址）"))

        let primaryRow = NSStackView()
        primaryRow.orientation = .horizontal
        primaryRow.alignment = .centerY
        primaryRow.spacing = 6

        let pLbl = NSTextField(labelWithString: "传感器 1：")
        pLbl.font = NSFont.systemFont(ofSize: 12)
        pLbl.widthAnchor.constraint(equalToConstant: 64).isActive = true

        primaryLabelField.placeholderString = "名称（如窗边）"
        primaryLabelField.font = NSFont.systemFont(ofSize: 12)
        primaryLabelField.widthAnchor.constraint(equalToConstant: 96).isActive = true

        hostField.placeholderString = "IP，例如 192.168.1.100"
        hostField.delegate = self
        hostField.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)

        primaryRow.addArrangedSubview(pLbl)
        primaryRow.addArrangedSubview(primaryLabelField)
        primaryRow.addArrangedSubview(hostField)
        rootStack.addArrangedSubview(primaryRow)
        primaryRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // 双传感器模式开关与传感器 2
        dualToggle.target = self
        dualToggle.action = #selector(handleDualToggleChanged)
        rootStack.addArrangedSubview(dualToggle)

        let secondaryRow = NSStackView()
        secondaryRow.orientation = .horizontal
        secondaryRow.alignment = .centerY
        secondaryRow.spacing = 6

        let sLbl = NSTextField(labelWithString: "传感器 2：")
        sLbl.font = NSFont.systemFont(ofSize: 12)
        sLbl.widthAnchor.constraint(equalToConstant: 64).isActive = true

        secondaryLabelField.placeholderString = "名称（如书桌）"
        secondaryLabelField.font = NSFont.systemFont(ofSize: 12)
        secondaryLabelField.widthAnchor.constraint(equalToConstant: 96).isActive = true

        secondaryHostField.placeholderString = "第二台传感器 IP"
        secondaryHostField.delegate = self
        secondaryHostField.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)

        secondaryRow.addArrangedSubview(sLbl)
        secondaryRow.addArrangedSubview(secondaryLabelField)
        secondaryRow.addArrangedSubview(secondaryHostField)
        rootStack.addArrangedSubview(secondaryRow)
        secondaryRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        let dualModeRow = NSStackView()
        dualModeRow.orientation = .horizontal
        dualModeRow.alignment = .centerY
        dualModeRow.spacing = 8

        let dualModeLbl = NSTextField(labelWithString: "双机状态栏：")
        dualModeLbl.font = NSFont.systemFont(ofSize: 12)
        dualModeLbl.widthAnchor.constraint(equalToConstant: 76).isActive = true

        dualBarModePopup.controlSize = .small
        for mode in DualStatusBarMode.allCases {
            dualBarModePopup.addItem(withTitle: mode.displayName)
        }
        dualBarModePopup.target = self
        dualBarModePopup.action = #selector(handleDualModeChanged)

        dualModeRow.addArrangedSubview(dualModeLbl)
        dualModeRow.addArrangedSubview(dualBarModePopup)
        rootStack.addArrangedSubview(dualModeRow)
        dualModeRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // 局域网自动扫描行
        let scanRow = NSStackView()
        scanRow.orientation = .horizontal
        scanRow.alignment = .centerY
        scanRow.spacing = 8

        scanButton.bezelStyle = .rounded
        scanButton.controlSize = .small
        scanButton.target = self
        scanButton.action = #selector(handleToggleScan)

        scanSpinner.style = .spinning
        scanSpinner.controlSize = .small
        scanSpinner.isDisplayedWhenStopped = false

        let scanHint = NSTextField(labelWithString: "自动补全空白地址，也可从结果中手动选择")
        scanHint.font = NSFont.systemFont(ofSize: 10.5)
        scanHint.textColor = .secondaryLabelColor

        scanRow.addArrangedSubview(scanButton)
        scanRow.addArrangedSubview(scanSpinner)
        scanRow.addArrangedSubview(scanHint)
        rootStack.addArrangedSubview(scanRow)

        scanStatusLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        scanStatusLabel.textColor = .secondaryLabelColor
        scanStatusLabel.isHidden = true
        rootStack.addArrangedSubview(scanStatusLabel)
        scanStatusLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        discoveredPicker.controlSize = .small
        discoveredPicker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        discoveredPicker.target = self
        discoveredPicker.action = #selector(handlePickedDeviceChanged)
        discoveredPicker.isHidden = true
        rootStack.addArrangedSubview(discoveredPicker)
        discoveredPicker.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // 2. 轮询间隔
        let intervalRow = NSStackView()
        intervalRow.orientation = .horizontal
        intervalRow.alignment = .centerY
        intervalRow.spacing = 8

        let intervalLbl = NSTextField(labelWithString: "轮询间隔（秒）：")
        intervalLbl.font = NSFont.systemFont(ofSize: 12)
        intervalLbl.widthAnchor.constraint(equalToConstant: 96).isActive = true

        intervalField.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        intervalField.delegate = self
        intervalField.alignment = .right
        intervalField.widthAnchor.constraint(equalToConstant: 64).isActive = true

        intervalStepper.minValue = AppSettings.minPollInterval
        intervalStepper.maxValue = AppSettings.maxPollInterval
        intervalStepper.increment = 5
        intervalStepper.valueWraps = false
        intervalStepper.target = self
        intervalStepper.action = #selector(handleStepperChanged)

        let intervalRangeLbl = NSTextField(labelWithString: "范围 5 – 300 秒")
        intervalRangeLbl.font = NSFont.systemFont(ofSize: 11)
        intervalRangeLbl.textColor = .secondaryLabelColor

        intervalRow.addArrangedSubview(intervalLbl)
        intervalRow.addArrangedSubview(intervalField)
        intervalRow.addArrangedSubview(intervalStepper)
        intervalRow.addArrangedSubview(intervalRangeLbl)
        let history = NSButton(title: "历史与存储…", target: self, action: #selector(handleHistory))
        history.controlSize = .small
        intervalRow.addArrangedSubview(history)
        rootStack.addArrangedSubview(intervalRow)

        rootStack.addArrangedSubview(makeSeparator())

        // 3. 状态栏显示指标选择
        rootStack.addArrangedSubview(makeSectionLabel("顶部状态栏显示指标（建议 1–3 项适配刘海屏）"))

        let checkboxGrid = NSStackView()
        checkboxGrid.orientation = .vertical
        checkboxGrid.alignment = .leading
        checkboxGrid.spacing = 6
        checkboxGrid.setHuggingPriority(.required, for: .vertical)

        let rows: [[MetricKey]] = [
            [.co2, .pm25, .pm10, .tvoc],
            [.temperature, .humidity, .formaldehyde]
        ]

        for rowKeys in rows {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 12
            for key in rowKeys {
                let title = key == .formaldehyde ? "甲醛（有模块时）" : key.displayName
                let cb = NSButton(checkboxWithTitle: title, target: self, action: #selector(handleMetricCheckboxChanged))
                cb.font = NSFont.systemFont(ofSize: 12)
                metricCheckboxes.append((key, cb))
                row.addArrangedSubview(cb)
            }
            checkboxGrid.addArrangedSubview(row)
        }
        rootStack.addArrangedSubview(checkboxGrid)

        barPreviewLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        barPreviewLabel.textColor = .secondaryLabelColor
        barPreviewLabel.maximumNumberOfLines = 2
        barPreviewLabel.preferredMaxLayoutWidth = 432
        barPreviewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rootStack.addArrangedSubview(barPreviewLabel)
        barPreviewLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        rootStack.addArrangedSubview(makeSeparator())

        rootStack.addArrangedSubview(login)
        login.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // 两页共用一份草稿，取消不会注册登录项或启用提醒。
        let btnRow = NSStackView()
        btnRow.orientation = .horizontal
        btnRow.distribution = .fill
        btnRow.spacing = 8

        validationLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        validationLabel.textColor = .systemRed
        validationLabel.lineBreakMode = .byTruncatingTail
        validationLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        validationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let cancelBtn = HoverPillButton(title: "取消", target: self, action: #selector(handleCancel))
        cancelBtn.keyEquivalent = "\u{1b}"
        let saveBtn = HoverPillButton(title: "保存", target: self, action: #selector(handleSave))
        saveBtn.keyEquivalent = "\r"
        saveBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        cancelBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        btnRow.addArrangedSubview(validationLabel)
        btnRow.addArrangedSubview(cancelBtn)
        btnRow.addArrangedSubview(saveBtn)
        btnRow.translatesAutoresizingMaskIntoConstraints = false
        innerContainer.addSubview(btnRow)
        NSLayoutConstraint.activate([
            btnRow.leadingAnchor.constraint(equalTo: rootStack.leadingAnchor),
            btnRow.trailingAnchor.constraint(equalTo: rootStack.trailingAnchor),
            btnRow.bottomAnchor.constraint(equalTo: innerContainer.bottomAnchor, constant: -16),
            btnRow.topAnchor.constraint(greaterThanOrEqualTo: general.bottomAnchor, constant: 10),
            btnRow.topAnchor.constraint(greaterThanOrEqualTo: alerts.bottomAnchor, constant: 10)
        ])
    }

    private func makeSectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .labelColor
        return label
    }

    private func makeSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 432).isActive = true
        return box
    }

    private func loadCurrentSettings() {
        validationLabel.stringValue = ""
        let s = controller.settings
        primaryLabelField.stringValue = s.primaryLabel
        hostField.stringValue = s.deviceHost

        dualToggle.state = s.dualSensorEnabled ? .on : .off
        secondaryLabelField.stringValue = s.secondaryLabel
        secondaryHostField.stringValue = s.secondaryHost
        if let idx = DualStatusBarMode.allCases.firstIndex(of: s.dualStatusBarMode) {
            dualBarModePopup.selectItem(at: idx)
        }
        updateDualControlsEnabled()

        intervalField.stringValue = SettingsForm.intervalText(s.pollInterval)
        intervalStepper.doubleValue = s.pollInterval
        intervalStepper.isEnabled = true

        let selectedSet = Set(s.statusBarMetrics)
        for (key, cb) in metricCheckboxes {
            cb.state = selectedSet.contains(key) ? .on : .off
        }

        alerts.load(s)
        login.reload()
        showPage(0)
        notifStatusLabel.stringValue = "通知状态：\(controller.notificationStatusText)"
        updateBarPreview()
    }

    private func updateDualControlsEnabled() {
        let enabled = (dualToggle.state == .on)
        secondaryLabelField.isEnabled = enabled
        secondaryHostField.isEnabled = enabled
        dualBarModePopup.isEnabled = enabled
    }

    private func selectedDualModeFromUI() -> DualStatusBarMode {
        let idx = dualBarModePopup.indexOfSelectedItem
        guard idx >= 0, idx < DualStatusBarMode.allCases.count else { return .both }
        return DualStatusBarMode.allCases[idx]
    }

    private func selectedMetricsFromUI() -> [MetricKey] {
        let chosen = metricCheckboxes.compactMap { (key, cb) -> MetricKey? in
            cb.state == .on ? key : nil
        }
        return chosen.isEmpty ? [.co2] : chosen
    }

    private func updateBarPreview() {
        let chosen = selectedMetricsFromUI()
        let sample1: [MetricKey: Double] = [.co2: 642, .pm25: 12, .pm10: 15, .tvoc: 241, .temperature: 24.2, .humidity: 45, .formaldehyde: 0.02]
        let sample2: [MetricKey: Double] = [.co2: 815, .pm25: 16, .pm10: 20, .tvoc: 290, .temperature: 23.6, .humidity: 48, .formaldehyde: 0.03]

        let preview: String
        if dualToggle.state == .on {
            switch selectedDualModeFromUI() {
            case .both:
                preview = chosen.compactMap { key -> String? in
                    guard let v1 = sample1[key], let v2 = sample2[key] else { return nil }
                    return "\(key.dualBarPrefix)\(key.formatCompactNumber(v1))/\(key.formatCompactNumber(v2))\(key.dualBarSuffix)"
                }.joined(separator: " · ")
            case .average:
                let parts = chosen.compactMap { key -> String? in
                    guard let v1 = sample1[key], let v2 = sample2[key] else { return nil }
                    return key.formatForStatusBar((v1 + v2) / 2.0)
                }.joined(separator: " · ")
                preview = "均 \(parts)"
            case .primaryOnly:
                preview = chosen.compactMap { key -> String? in
                    guard let v1 = sample1[key] else { return nil }
                    return key.formatForStatusBar(v1)
                }.joined(separator: " · ")
            }
        } else {
            preview = chosen.compactMap { key -> String? in
                guard let v1 = sample1[key] else { return nil }
                return key.formatForStatusBar(v1)
            }.joined(separator: " · ")
        }
        barPreviewLabel.stringValue = "状态栏预览：\(AppIdentity.menuPrefix)\(preview)"
        barPreviewLabel.toolTip = barPreviewLabel.stringValue
    }

    // MARK: - LAN Auto-Discovery

    @objc private func handleToggleScan() {
        if activeScanner != nil {
            stopScanIfRunning()
            scanStatusLabel.textColor = .secondaryLabelColor
            scanStatusLabel.stringValue = "已停止扫描。"
            scanStatusLabel.isHidden = false
            return
        }

        let scanner = DeviceScanner()
        activeScanner = scanner
        clearScanResults()
        validationLabel.stringValue = ""

        scanButton.title = "停止扫描"
        scanSpinner.startAnimation(nil)
        scanStatusLabel.textColor = .secondaryLabelColor
        scanStatusLabel.stringValue = "正在扫描局域网与手机热点…"
        scanStatusLabel.isHidden = false

        scanner.scan(
            onProgress: { [weak self] done, total in
                guard let self = self, self.activeScanner === scanner else { return }
                self.scanStatusLabel.stringValue = "正在扫描局域网设备（\(done)/\(total)）…"
            },
            completion: { [weak self] devices, wasCancelled in
                guard let self = self, self.activeScanner === scanner else { return }
                self.activeScanner = nil
                self.scanSpinner.stopAnimation(nil)
                self.scanButton.title = "自动扫描局域网设备"

                if wasCancelled { return }

                self.discoveredDevices = devices
                guard !devices.isEmpty else {
                    self.scanStatusLabel.textColor = .systemOrange
                    self.scanStatusLabel.stringValue = "未发现设备，请检查检测仪和 Mac 是否在同一局域网且未开启客户端隔离。"
                    return
                }
                self.presentScanResults()
            }
        )
    }

    private var form: SettingsForm {
        SettingsForm(
            primary: hostField.stringValue,
            secondary: secondaryHostField.stringValue,
            dual: dualToggle.state == .on
        )
    }

    private func clearScanResults() {
        discoveredDevices.removeAll()
        discoveredPicker.removeAllItems()
        discoveredPicker.isHidden = true
        scanStatusLabel.stringValue = ""
        scanStatusLabel.isHidden = true
    }

    private func presentScanResults() {
        guard !discoveredDevices.isEmpty else { return }
        var fields = form
        fields.fillEmptyHosts(from: discoveredDevices.map(\.ip))
        if fields.primary != hostField.stringValue { hostField.stringValue = fields.primary }
        if fields.secondary != secondaryHostField.stringValue { secondaryHostField.stringValue = fields.secondary }

        discoveredPicker.removeAllItems()
        discoveredPicker.addItem(withTitle: "选择设备地址填入指定传感器…")
        for slot in SensorSlot.allCases where fields.dual || slot == .primary {
            for device in discoveredDevices {
                discoveredPicker.addItem(withTitle: "传感器 \(slot.rawValue + 1) · \(device.summaryLabel)")
                discoveredPicker.lastItem?.tag = slot.rawValue
                discoveredPicker.lastItem?.representedObject = device.ip
            }
        }
        discoveredPicker.selectItem(at: 0)
        discoveredPicker.isHidden = false
        scanStatusLabel.textColor = .systemGreen
        scanStatusLabel.stringValue = "发现 \(discoveredDevices.count) 台设备，请核对上方地址或从下方菜单中选择。"
    }

    @objc private func handlePickedDeviceChanged() {
        guard let item = discoveredPicker.selectedItem,
              let ip = item.representedObject as? String,
              let slot = SensorSlot(rawValue: item.tag) else { return }
        defer { discoveredPicker.selectItem(at: 0) }
        var fields = form
        guard fields.select(ip, for: slot) else {
            validationLabel.stringValue = "该设备已分配给另一台传感器，请先更换其地址。"
            return
        }
        validationLabel.stringValue = ""
        switch slot {
        case .primary: hostField.stringValue = fields.primary
        case .secondary: secondaryHostField.stringValue = fields.secondary
        }
        scanStatusLabel.stringValue = "已将 \(ip) 填入传感器 \(slot.rawValue + 1)，请核对后保存。"
    }

    private func stopScanIfRunning() {
        activeScanner?.cancel()
        activeScanner = nil
        scanSpinner.stopAnimation(nil)
        scanButton.title = "自动扫描局域网设备"
    }

    // MARK: - Other Actions

    @objc private func handleDualToggleChanged() {
        validationLabel.stringValue = ""
        updateDualControlsEnabled()
        presentScanResults()
        updateBarPreview()
    }

    @objc private func handleDualModeChanged() {
        updateBarPreview()
    }

    func controlTextDidChange(_ notification: Notification) {
        validationLabel.stringValue = ""
        guard let field = notification.object as? NSTextField, field === intervalField else { return }
        let seconds = SettingsForm.pollInterval(field.stringValue)
        intervalStepper.isEnabled = seconds != nil
        if let seconds { intervalStepper.doubleValue = seconds }
    }

    @objc private func handleStepperChanged() {
        validationLabel.stringValue = ""
        intervalField.stringValue = SettingsForm.intervalText(intervalStepper.doubleValue)
    }

    @objc private func handleMetricCheckboxChanged() {
        let anyOn = metricCheckboxes.contains { $0.1.state == .on }
        if !anyOn, let co2Box = metricCheckboxes.first(where: { $0.0 == .co2 })?.1 {
            co2Box.state = .on
        }
        updateBarPreview()
    }

    @objc private func handleTestNotification() {
        notifStatusLabel.stringValue = "通知状态：正在测试投递…"
        let requestID = UUID()
        notificationRequestID = requestID
        controller.sendTestNotification { [weak self] msg in
            guard self?.notificationRequestID == requestID else { return }
            self?.notifStatusLabel.stringValue = "通知状态：\(msg)"
        }
    }

    @objc private func handleCancel() {
        window?.close()
    }

    private func showError(_ message: String, in field: NSTextField) {
        showPage(field.isDescendant(of: alerts) ? 1 : 0)
        validationLabel.stringValue = message
        validationLabel.toolTip = message
        field.selectText(nil)
    }

    @objc private func handleSave() {
        let fields = form
        guard let cleanedHost = fields.primaryHost else {
            showError("请填写传感器 1 的 IP 或主机名（仅支持 HTTP）。", in: hostField)
            return
        }
        let cleanedSecondaryHost = fields.secondaryHost ?? ""
        if fields.dual {
            guard !cleanedSecondaryHost.isEmpty else {
                showError("请填写传感器 2 的 IP 或主机名（仅支持 HTTP）。", in: secondaryHostField)
                return
            }
            guard cleanedHost != cleanedSecondaryHost else {
                showError("双传感器模式需要两个不同的设备地址。", in: secondaryHostField)
                return
            }
        }
        guard let interval = SettingsForm.pollInterval(intervalField.stringValue) else {
            showError("轮询间隔应为 5–300 秒。", in: intervalField)
            return
        }
        let cleanedPrimaryLabel = AppSettings.cleanLabel(primaryLabelField.stringValue, fallback: AppSettings.defaultPrimaryLabel)
        let cleanedSecondaryLabel = AppSettings.cleanLabel(secondaryLabelField.stringValue, fallback: AppSettings.defaultSecondaryLabel)

        var newSettings = AppSettings(
            deviceHost: cleanedHost,
            primaryLabel: cleanedPrimaryLabel,
            dualSensorEnabled: fields.dual,
            secondaryHost: cleanedSecondaryHost,
            secondaryLabel: cleanedSecondaryLabel,
            dualStatusBarMode: selectedDualModeFromUI(),
            pollInterval: interval,
            statusBarMetrics: selectedMetricsFromUI(),
            co2AlertEnabled: controller.settings.co2AlertEnabled,
            co2AlertThreshold: controller.settings.co2AlertThreshold,
            smartAlerts: controller.settings.smartAlerts
        )
        if let (message, field) = alerts.validate(into: &newSettings) {
            showError(message, in: field)
            return
        }
        let needsApproval: Bool
        do {
            needsApproval = try login.applyIfNeeded()
        } catch {
            showPage(0)
            validationLabel.stringValue = "登录项操作失败，请检查系统设置。"
            validationLabel.toolTip = error.localizedDescription
            return
        }
        if newSettings != controller.settings { controller.updateSettings(newSettings) }
        if needsApproval {
            showPage(0)
            validationLabel.stringValue = "已保存，请在登录项设置中允许启动。"
            validationLabel.toolTip = validationLabel.stringValue
            return
        }
        window?.close()
    }
}
