import AppKit

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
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
    private let barPreviewLabel = NSTextField(labelWithString: "")

    private let alertToggle = NSButton(checkboxWithTitle: "开启 CO₂ 超标系统通知（默认关闭）", target: nil, action: nil)
    private let thresholdField = NSTextField()
    private let notifStatusLabel = NSTextField(wrappingLabelWithString: "")

    init(controller: MonitorController) {
        self.controller = controller
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 472, height: 600),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "AirMenuBar 设置"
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
        loadCurrentSettings()
        controller.refreshNotificationStatus { [weak self] status in
            self?.notifStatusLabel.stringValue = "通知状态：\(status)"
        }
        window?.center()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        stopScanIfRunning()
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

        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        innerContainer.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: innerContainer.topAnchor, constant: 38),
            rootStack.leadingAnchor.constraint(equalTo: innerContainer.leadingAnchor, constant: 20),
            rootStack.trailingAnchor.constraint(equalTo: innerContainer.trailingAnchor, constant: -20),
            rootStack.bottomAnchor.constraint(equalTo: innerContainer.bottomAnchor, constant: -16)
        ])

        // 1. 传感器 1
        rootStack.addArrangedSubview(makeSectionLabel("设备连接（支持手机热点与局域网自动清洗 http://）"))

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

        let scanHint = NSTextField(labelWithString: "搜到 1 台自动填入 1；开启双机且搜到 2 台自动分别填入")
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
        rootStack.addArrangedSubview(intervalRow)

        rootStack.addArrangedSubview(makeSeparator())

        // 3. 状态栏显示指标选择
        rootStack.addArrangedSubview(makeSectionLabel("顶部状态栏显示指标（建议 1–3 项适配刘海屏）"))

        let checkboxGrid = NSStackView()
        checkboxGrid.orientation = .vertical
        checkboxGrid.alignment = .leading
        checkboxGrid.spacing = 6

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
        rootStack.addArrangedSubview(barPreviewLabel)

        rootStack.addArrangedSubview(makeSeparator())

        // 4. CO₂ 超标通知（默认关闭）
        rootStack.addArrangedSubview(makeSectionLabel("CO₂ 超标提醒（冷却 20 分钟，回落 100 ppm 后重置）"))

        alertToggle.target = self
        alertToggle.action = #selector(handleAlertToggleChanged)
        rootStack.addArrangedSubview(alertToggle)

        let thresholdRow = NSStackView()
        thresholdRow.orientation = .horizontal
        thresholdRow.alignment = .centerY
        thresholdRow.spacing = 8

        let thresholdLbl = NSTextField(labelWithString: "触发阈值（ppm）：")
        thresholdLbl.font = NSFont.systemFont(ofSize: 12)

        thresholdField.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        thresholdField.alignment = .right
        thresholdField.widthAnchor.constraint(equalToConstant: 72).isActive = true

        let testNotifBtn = NSButton(title: "测试通知", target: self, action: #selector(handleTestNotification))
        testNotifBtn.bezelStyle = .rounded
        testNotifBtn.controlSize = .small

        thresholdRow.addArrangedSubview(thresholdLbl)
        thresholdRow.addArrangedSubview(thresholdField)
        thresholdRow.addArrangedSubview(testNotifBtn)
        rootStack.addArrangedSubview(thresholdRow)

        notifStatusLabel.font = NSFont.systemFont(ofSize: 10.5)
        notifStatusLabel.textColor = .secondaryLabelColor
        rootStack.addArrangedSubview(notifStatusLabel)
        notifStatusLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // 5. 底部按钮
        let btnRow = NSStackView()
        btnRow.orientation = .horizontal
        btnRow.spacing = 8

        let btnSpacer = NSView()
        btnSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let cancelBtn = HoverPillButton(title: "取消", target: self, action: #selector(handleCancel))
        cancelBtn.keyEquivalent = "\u{1b}"
        let saveBtn = HoverPillButton(title: "保存", target: self, action: #selector(handleSave))
        saveBtn.keyEquivalent = "\r"

        btnRow.addArrangedSubview(btnSpacer)
        btnRow.addArrangedSubview(cancelBtn)
        btnRow.addArrangedSubview(saveBtn)
        rootStack.addArrangedSubview(btnRow)
        btnRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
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

        intervalField.stringValue = String(Int(s.pollInterval))
        intervalStepper.doubleValue = s.pollInterval

        let selectedSet = Set(s.statusBarMetrics)
        for (key, cb) in metricCheckboxes {
            cb.state = selectedSet.contains(key) ? .on : .off
        }

        alertToggle.state = s.co2AlertEnabled ? .on : .off
        thresholdField.stringValue = String(s.co2AlertThreshold)
        thresholdField.isEnabled = s.co2AlertEnabled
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
        barPreviewLabel.stringValue = "状态栏预览：\(preview)"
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
        discoveredDevices = []
        discoveredPicker.isHidden = true
        discoveredPicker.removeAllItems()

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
                if devices.isEmpty {
                    self.scanStatusLabel.textColor = .systemOrange
                    self.scanStatusLabel.stringValue = "未发现设备：请确认 Mac 与检测仪在同一热点/Wi-Fi，且未开启客户端隔离。"
                } else if devices.count == 1, let first = devices.first {
                    let current1 = AppSettings.cleanOptionalHost(self.hostField.stringValue)
                    if self.dualToggle.state == .on && !current1.isEmpty && current1 != first.ip && AppSettings.cleanOptionalHost(self.secondaryHostField.stringValue).isEmpty {
                        self.secondaryHostField.stringValue = first.ip
                        self.scanStatusLabel.textColor = .systemGreen
                        self.scanStatusLabel.stringValue = "已发现并填入传感器 2：\(first.summaryLabel)"
                    } else {
                        self.hostField.stringValue = first.ip
                        self.scanStatusLabel.textColor = .systemGreen
                        self.scanStatusLabel.stringValue = "已发现并填入传感器 1：\(first.summaryLabel)"
                    }
                } else {
                    self.discoveredPicker.removeAllItems()
                    for dev in devices {
                        self.discoveredPicker.addItem(withTitle: dev.summaryLabel)
                    }
                    self.discoveredPicker.selectItem(at: 0)
                    self.discoveredPicker.isHidden = false
                    self.hostField.stringValue = devices[0].ip

                    if self.dualToggle.state == .on {
                        self.secondaryHostField.stringValue = devices[1].ip
                        self.scanStatusLabel.textColor = .systemGreen
                        self.scanStatusLabel.stringValue = "发现 \(devices.count) 台设备，已自动填入传感器 1 与传感器 2。"
                    } else {
                        self.scanStatusLabel.textColor = .systemGreen
                        self.scanStatusLabel.stringValue = "发现 \(devices.count) 台设备，已填入首台；勾选上方“双传感器模式”可同时监测两台。"
                    }
                }
            }
        )
    }

    @objc private func handlePickedDeviceChanged() {
        let idx = discoveredPicker.indexOfSelectedItem
        guard idx >= 0, idx < discoveredDevices.count else { return }
        hostField.stringValue = discoveredDevices[idx].ip
    }

    private func stopScanIfRunning() {
        activeScanner?.cancel()
        activeScanner = nil
        scanSpinner.stopAnimation(nil)
        scanButton.title = "自动扫描局域网设备"
    }

    // MARK: - Other Actions

    @objc private func handleDualToggleChanged() {
        updateDualControlsEnabled()
        updateBarPreview()
    }

    @objc private func handleDualModeChanged() {
        updateBarPreview()
    }

    @objc private func handleStepperChanged() {
        intervalField.stringValue = String(Int(intervalStepper.doubleValue))
    }

    @objc private func handleMetricCheckboxChanged() {
        let anyOn = metricCheckboxes.contains { $0.1.state == .on }
        if !anyOn, let co2Box = metricCheckboxes.first(where: { $0.0 == .co2 })?.1 {
            co2Box.state = .on
        }
        updateBarPreview()
    }

    @objc private func handleAlertToggleChanged() {
        thresholdField.isEnabled = (alertToggle.state == .on)
    }

    @objc private func handleTestNotification() {
        notifStatusLabel.stringValue = "通知状态：正在测试投递…"
        controller.sendTestNotification { [weak self] msg in
            self?.notifStatusLabel.stringValue = "通知状态：\(msg)"
        }
    }

    @objc private func handleCancel() {
        stopScanIfRunning()
        window?.close()
    }

    @objc private func handleSave() {
        stopScanIfRunning()
        let cleanedHost = AppSettings.cleanHost(hostField.stringValue)
        let cleanedPrimaryLabel = AppSettings.cleanLabel(primaryLabelField.stringValue, fallback: AppSettings.defaultPrimaryLabel)
        let cleanedSecondaryHost = AppSettings.cleanOptionalHost(secondaryHostField.stringValue)
        let cleanedSecondaryLabel = AppSettings.cleanLabel(secondaryLabelField.stringValue, fallback: AppSettings.defaultSecondaryLabel)

        let parsedInterval = Double(intervalField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? AppSettings.defaultPollInterval
        let clampedInterval = AppSettings.clampPollInterval(parsedInterval)

        let parsedThreshold = Int(thresholdField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? AppSettings.defaultCO2AlertThreshold
        let clampedThreshold = AppSettings.clampCO2Threshold(parsedThreshold)

        let newSettings = AppSettings(
            deviceHost: cleanedHost,
            primaryLabel: cleanedPrimaryLabel,
            dualSensorEnabled: dualToggle.state == .on,
            secondaryHost: cleanedSecondaryHost,
            secondaryLabel: cleanedSecondaryLabel,
            dualStatusBarMode: selectedDualModeFromUI(),
            pollInterval: clampedInterval,
            statusBarMetrics: selectedMetricsFromUI(),
            co2AlertEnabled: alertToggle.state == .on,
            co2AlertThreshold: clampedThreshold
        )
        controller.updateSettings(newSettings)
        window?.close()
    }
}
