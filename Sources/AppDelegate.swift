import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = MonitorController()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var popoverVC: PopoverViewController!
    private var settingsWindowController: SettingsWindowController?
    private var globalClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenuWithEditShortcuts()
        setupStatusItem()
        setupPopover()

        controller.onStateChange = { [weak self] in
            self?.refreshUI()
        }
        controller.onSettingsChange = { [weak self] _ in
            self?.refreshUI()
        }

        refreshUI()
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }

    private func refreshUI() {
        updateStatusItemTitle()
        popoverVC.renderAll()
    }

    /// 配置标准 Edit 菜单，确保设置窗口输入框内 Cmd+C / Cmd+V / Cmd+A / Cmd+X 正常工作
    private func setupMainMenuWithEditShortcuts() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 AirMenuBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    private func setupPopover() {
        popoverVC = PopoverViewController(controller: controller)
        popoverVC.onOpenSettings = { [weak self] in
            self?.closePopover()
            self?.openSettingsWindow()
        }
        popoverVC.onQuit = {
            NSApp.terminate(nil)
        }

        popover.contentViewController = popoverVC
        popover.behavior = .transient
        popover.animates = true
    }

    @objc private func handleStatusItemClick(_ sender: Any?) {
        let event = NSApp.currentEvent
        let isRightClick = (event?.type == .rightMouseUp) ||
            (event?.type == .rightMouseDown) ||
            (event?.modifierFlags.contains(.control) == true)

        if isRightClick {
            closePopover()
            showStatusContextMenu()
        } else {
            if popover.isShown {
                closePopover()
            } else {
                openPopover()
            }
        }
    }

    private func showStatusContextMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()
        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(handleContextRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let settingsItem = NSMenuItem(title: "打开设置…", action: #selector(handleContextSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 AirMenuBar", action: #selector(handleContextQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func handleContextRefresh() {
        controller.refreshNow()
    }

    @objc private func handleContextSettings() {
        openSettingsWindow()
    }

    @objc private func handleContextQuit() {
        NSApp.terminate(nil)
    }

    private func openPopover() {
        guard let button = statusItem.button else { return }
        popoverVC.renderAll()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)

        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                if self?.popover.isShown == true {
                    self?.closePopover()
                }
            }
        }
    }

    private func closePopover() {
        popover.performClose(nil)
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }

    private func openSettingsWindow() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(controller: controller)
        }
        settingsWindowController?.showAndActivate()
    }

    // MARK: - Status Bar Rendering

    private func updateStatusItemTitle() {
        guard let button = statusItem.button else { return }

        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 0.5, weight: .medium)
        let defaultAttrs: [NSAttributedString.Key: Any] = [.font: font]
        let settings = controller.settings

        if settings.isDualActive && settings.dualStatusBarMode != .primaryOnly {
            renderDualStatusBar(button: button, defaultAttrs: defaultAttrs, mode: settings.dualStatusBarMode)
            return
        }

        renderSingleStatusBar(button: button, state: controller.primaryState, defaultAttrs: defaultAttrs)
    }

    private func renderSingleStatusBar(
        button: NSStatusBarButton,
        state: AirMonitorState,
        defaultAttrs: [NSAttributedString.Key: Any]
    ) {
        switch state {
        case .loading, .offline, .authRequired:
            button.attributedTitle = NSAttributedString(string: "Air: --", attributes: defaultAttrs)
            button.toolTip = tooltipText()

        case .unmatched:
            button.attributedTitle = NSAttributedString(string: "Air: ?", attributes: defaultAttrs)
            button.toolTip = "响应可解析但未匹配到传感器字段"

        case .connected(let snap):
            let selectedKeys = controller.settings.statusBarMetrics
            let result = NSMutableAttributedString()
            var addedCount = 0

            for key in selectedKeys {
                guard let val = snap.usableValue(for: key) else { continue }
                if addedCount > 0 {
                    result.append(NSAttributedString(string: " · ", attributes: defaultAttrs))
                }
                result.append(styledMetricPiece(key: key, text: key.formatForStatusBar(val), value: val, defaultAttrs: defaultAttrs))
                addedCount += 1
            }

            if addedCount == 0 {
                button.attributedTitle = NSAttributedString(string: "Air: --", attributes: defaultAttrs)
            } else {
                button.attributedTitle = result
            }
            button.toolTip = tooltipText()
        }
    }

    private func renderDualStatusBar(
        button: NSStatusBarButton,
        defaultAttrs: [NSAttributedString.Key: Any],
        mode: DualStatusBarMode
    ) {
        let pSnap: AirQualitySnapshot? = {
            if case .connected(let snap) = controller.primaryState { return snap }
            return nil
        }()
        let sSnap: AirQualitySnapshot? = {
            if case .connected(let snap) = controller.secondaryState { return snap }
            return nil
        }()

        guard pSnap != nil || sSnap != nil else {
            if case .unmatched = controller.primaryState {
                button.attributedTitle = NSAttributedString(string: "Air: ?", attributes: defaultAttrs)
            } else {
                button.attributedTitle = NSAttributedString(string: "Air: --", attributes: defaultAttrs)
            }
            button.toolTip = tooltipText()
            return
        }

        let selectedKeys = controller.settings.statusBarMetrics
        let result = NSMutableAttributedString()
        var addedCount = 0

        if mode == .average {
            result.append(NSAttributedString(string: "均 ", attributes: defaultAttrs))
            for key in selectedKeys {
                let v1 = pSnap?.usableValue(for: key)
                let v2 = sSnap?.usableValue(for: key)
                let avg: Double?
                if let a = v1, let b = v2 {
                    avg = (a + b) / 2.0
                } else {
                    avg = v1 ?? v2
                }
                guard let val = avg else { continue }
                if addedCount > 0 {
                    result.append(NSAttributedString(string: " · ", attributes: defaultAttrs))
                }
                result.append(styledMetricPiece(key: key, text: key.formatForStatusBar(val), value: val, defaultAttrs: defaultAttrs))
                addedCount += 1
            }
        } else {
            // 双机并列：如 CO₂ 642/815 · PM 12/15，各自独立着色
            for key in selectedKeys {
                let v1 = pSnap?.usableValue(for: key)
                let v2 = sSnap?.usableValue(for: key)
                guard v1 != nil || v2 != nil else { continue }

                if addedCount > 0 {
                    result.append(NSAttributedString(string: " · ", attributes: defaultAttrs))
                }
                if !key.dualBarPrefix.isEmpty {
                    result.append(NSAttributedString(string: key.dualBarPrefix, attributes: defaultAttrs))
                }
                if let a = v1 {
                    result.append(styledMetricPiece(key: key, text: key.formatCompactNumber(a), value: a, defaultAttrs: defaultAttrs))
                } else {
                    result.append(NSAttributedString(string: "--", attributes: defaultAttrs))
                }
                result.append(NSAttributedString(string: "/", attributes: defaultAttrs))
                if let b = v2 {
                    result.append(styledMetricPiece(key: key, text: key.formatCompactNumber(b), value: b, defaultAttrs: defaultAttrs))
                } else {
                    result.append(NSAttributedString(string: "--", attributes: defaultAttrs))
                }
                if !key.dualBarSuffix.isEmpty {
                    result.append(NSAttributedString(string: key.dualBarSuffix, attributes: defaultAttrs))
                }
                addedCount += 1
            }
        }

        if addedCount == 0 {
            button.attributedTitle = NSAttributedString(string: "Air: --", attributes: defaultAttrs)
        } else {
            button.attributedTitle = result
        }
        button.toolTip = tooltipText()
    }

    private func styledMetricPiece(
        key: MetricKey,
        text: String,
        value: Double,
        defaultAttrs: [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        var attrs = defaultAttrs
        if key == .co2 {
            if value >= 1500 {
                attrs[.foregroundColor] = NSColor.systemRed
            } else if value >= 1000 {
                attrs[.foregroundColor] = NSColor.systemOrange
            }
        }
        return NSAttributedString(string: text, attributes: attrs)
    }

    private func tooltipText() -> String {
        let s = controller.settings
        func describe(_ slot: SensorSlot) -> String {
            let prefix = s.isDualActive ? "[\(s.label(for: slot))] " : ""
            switch controller.state(for: slot) {
            case .loading:
                return "\(prefix)正在连接 \(s.host(for: slot))"
            case .connected(let snap):
                var parts: [String] = []
                for key in MetricKey.primarySix {
                    if let val = snap.usableValue(for: key) {
                        parts.append("\(key.displayName) \(key.formatValue(val))\(key.defaultUnit)")
                    }
                }
                if let hcho = snap.usableValue(for: .formaldehyde) {
                    parts.append("甲醛 \(MetricKey.formaldehyde.formatValue(hcho))\(MetricKey.formaldehyde.defaultUnit)")
                }
                return "\(prefix)\(parts.joined(separator: " | "))"
            case .unmatched:
                return "\(prefix)未匹配到传感器字段"
            case .authRequired(let code, _, _):
                return "\(prefix)需要鉴权（HTTP \(code)）"
            case .offline(let reason, _, _):
                return "\(prefix)离线（\(reason)）"
            }
        }

        if s.isDualActive {
            return "\(describe(.primary))\n\(describe(.secondary))\n（左键面板 · 右键菜单）"
        }
        return "\(describe(.primary))\n（左键面板 · 右键菜单）"
    }
}
