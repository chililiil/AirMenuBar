import AppKit
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let controller = MonitorController()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var popoverVC: PopoverViewController!
    private var settingsWindowController: SettingsWindowController?
    private var historyWindowController: HistoryWindowController?
    private var analysisWindowController: AnalysisWindowController?
    private let ventilationSession = VentilationSession()
    private var expiryTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        UNUserNotificationCenter.current().delegate = self
        setupMainMenuWithEditShortcuts()
        setupStatusItem()
        setupPopover()

        controller.onStateChange = { [weak self] in
            self?.refreshUI()
        }

        refreshUI()
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        expiryTimer?.invalidate()
        controller.archive?.flush()
    }

    // 设置窗口处于前台时也展示用户主动请求的通知。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    private func refreshUI() {
        let now = Date()
        updateStatusItemTitle()
        if popover.isShown { popoverVC.renderAll() }
        historyWindowController?.refreshIfNeeded()
        ventilationSession.update(controller: controller, at: now)
        analysisWindowController?.refresh()
        scheduleExpiry(after: now)
    }

    // 设备声明的失效时间可能短于轮询周期。只重绘一次，不主动发出请求或保存数据。
    private func scheduleExpiry(after now: Date) {
        let interval = controller.settings.pollInterval
        var earliest = controller.primaryState.liveSnapshot?.nextExpiry(after: now, pollInterval: interval)
        if controller.settings.isDualActive,
           let other = controller.secondaryState.liveSnapshot?.nextExpiry(after: now, pollInterval: interval) {
            earliest = min(other, earliest ?? .distantFuture)
        }
        guard let earliest else {
            expiryTimer?.invalidate()
            expiryTimer = nil
            return
        }
        let deadline = earliest.addingTimeInterval(0.05)
        if let expiryTimer, expiryTimer.isValid {
            expiryTimer.fireDate = deadline
        } else {
            let timer = Timer(fireAt: deadline, interval: 0, target: self, selector: #selector(expireDisplay),
                              userInfo: nil, repeats: false)
            timer.tolerance = 0.15
            RunLoop.main.add(timer, forMode: .common)
            expiryTimer = timer
        }
    }

    @objc private func expireDisplay() {
        expiryTimer = nil
        refreshUI()
    }

    /// 配置标准 Edit 菜单，确保设置窗口输入框内 Cmd+C / Cmd+V / Cmd+A / Cmd+X 正常工作
    private func setupMainMenuWithEditShortcuts() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 \(AppIdentity.displayName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
        popoverVC.onOpenHistory = { [weak self] metric, slot in
            self?.closePopover()
            self?.openHistory(metric: metric, slot: slot)
        }
        popoverVC.onOpenAnalysis = { [weak self] in
            self?.closePopover()
            self?.openAnalysis()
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
        } else if controller.settings.deviceHost.isEmpty {
            openSettingsWindow()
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
        if !controller.settings.deviceHost.isEmpty { menu.addItem(refreshItem) }

        let historyItem = NSMenuItem(title: "历史记录…", action: #selector(handleHistory), keyEquivalent: "")
        historyItem.target = self
        menu.addItem(historyItem)

        let analysisItem = NSMenuItem(title: "空气分析", action: nil, keyEquivalent: "")
        let analysisMenu = NSMenu()
        for page in AnalysisPage.allCases {
            var title = page.title + "…"
            if page == .ventilation, case .running = ventilationSession.state { title = "通风分析（记录中）…" }
            let item = NSMenuItem(title: title, action: #selector(handleAnalysis(_:)), keyEquivalent: "")
            item.tag = page.rawValue
            item.target = self
            analysisMenu.addItem(item)
        }
        analysisItem.submenu = analysisMenu
        menu.addItem(analysisItem)

        let settingsItem = NSMenuItem(title: "打开设置…", action: #selector(handleContextSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 \(AppIdentity.displayName)", action: #selector(handleContextQuit), keyEquivalent: "q")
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

    @objc private func handleHistory() {
        openHistory()
    }

    @objc private func handleAnalysis(_ sender: NSMenuItem) {
        openAnalysis(AnalysisPage(rawValue: sender.tag))
    }

    private func openAnalysis(_ page: AnalysisPage? = nil) {
        guard let archive = controller.archive else { return }
        if analysisWindowController == nil {
            let window = AnalysisWindowController(controller: controller, archive: archive, session: ventilationSession)
            window.onClose = { [weak self] in self?.analysisWindowController = nil }
            window.onSettings = { [weak self] in self?.openSettingsWindow() }
            window.onHistory = { [weak self] in self?.openHistory() }
            analysisWindowController = window
        }
        analysisWindowController?.showAndActivate(page)
    }

    private func openHistory(metric: MetricKey? = nil, slot: SensorSlot? = nil) {
        guard let archive = controller.archive else { return }
        if historyWindowController == nil {
            let window = HistoryWindowController(controller: controller, archive: archive)
            window.onClose = { [weak self] in self?.historyWindowController = nil }
            window.onClear = { [weak self] in
                self?.ventilationSession.reset()
                self?.analysisWindowController?.refresh(force: true)
                self?.refreshUI()
            }
            window.onStorageChange = { [weak self] in self?.analysisWindowController?.refresh() }
            historyWindowController = window
        }
        historyWindowController?.showAndActivate(metric: metric, slot: slot)
    }

    @objc private func handleContextQuit() {
        NSApp.terminate(nil)
    }

    private func openPopover() {
        guard let button = statusItem.button else { return }
        popoverVC.renderAll()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
    }

    private func closePopover() {
        popover.performClose(nil)
    }

    private func openSettingsWindow() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(controller: controller)
            settingsWindowController?.onOpenHistory = { [weak self] in self?.openHistory() }
            settingsWindowController?.onClose = { [weak self] in self?.settingsWindowController = nil }
        }
        settingsWindowController?.showAndActivate()
    }

    // MARK: - Status Bar Rendering

    private func updateStatusItemTitle() {
        guard let button = statusItem.button else { return }

        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 0.5, weight: .medium)
        button.attributedTitle = StatusBarDisplay.title(
            settings: controller.settings, primary: controller.primaryState, secondary: controller.secondaryState,
            attributes: [.font: font]
        )
        let warning = controller.archive?.warning.map { "\n\($0)" } ?? ""
        button.toolTip = "\(AppIdentity.displayName)\n\(tooltipText())\(warning)"
    }

    private func tooltipText() -> String {
        let s = controller.settings
        if s.deviceHost.isEmpty { return "点击设置检测仪地址" }
        func describe(_ slot: SensorSlot) -> String {
            let prefix = s.isDualActive ? "[\(s.label(for: slot))] " : ""
            switch controller.state(for: slot) {
            case .loading:
                return "\(prefix)正在连接 \(s.host(for: slot))"
            case .connected(let snap):
                let now = Date()
                var parts: [String] = []
                for key in MetricKey.allCases {
                    if let val = snap.freshValue(for: key, at: now, pollInterval: s.pollInterval) {
                        parts.append("\(key.displayName) \(key.formatValue(val))\(key.defaultUnit)")
                    } else {
                        let condition = snap.freshness(for: key, at: now, pollInterval: s.pollInterval)
                        if condition != .missing { parts.append("\(key.displayName) \(condition.label)") }
                    }
                }
                return prefix + (parts.isEmpty ? "在线，暂无有效读数" : parts.joined(separator: " | "))
            case .unmatched:
                return "\(prefix)未匹配到传感器字段"
            case .authRequired(let code, _, _):
                return "\(prefix)需要鉴权（HTTP \(code)）"
            case .offline(let reason, _, _):
                return "\(prefix)离线（\(reason)）"
            }
        }

        if s.isDualActive {
            let hint = s.dualStatusBarMode == .average ? "\n均值仅包含两台设备都有效的指标" : ""
            return "\(describe(.primary))\n\(describe(.secondary))\(hint)\n（左键面板 · 右键菜单）"
        }
        return "\(describe(.primary))\n（左键面板 · 右键菜单）"
    }
}

// 只渲染在线读数。离线的上一次成功值仅供详情页明确标注后展示。
enum StatusBarDisplay {
    static func title(
        settings: AppSettings, primary: AirMonitorState, secondary: AirMonitorState,
        attributes: [NSAttributedString.Key: Any] = [:], at now: Date = Date()
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(string: AppIdentity.menuPrefix, attributes: attributes)
        func append(_ text: String, co2: Double? = nil) {
            var attrs = attributes
            if let value = co2, value >= 1000 {
                attrs[.foregroundColor] = value >= 1500 ? NSColor.systemRed : NSColor.systemOrange
            }
            result.append(NSAttributedString(string: text, attributes: attrs))
        }
        guard !settings.deviceHost.isEmpty else {
            append("设置…")
            return result
        }

        let mode = settings.isDualActive ? settings.dualStatusBarMode : .primaryOnly
        var added = false
        for key in settings.statusBarMetrics {
            let first = primary.liveSnapshot?.freshValue(for: key, at: now, pollInterval: settings.pollInterval)
            let second = secondary.liveSnapshot?.freshValue(for: key, at: now, pollInterval: settings.pollInterval)

            func separator() {
                if added { append(" · ") }
                else if mode == .average { append("均 ") }
                added = true
            }

            switch mode {
            case .primaryOnly:
                guard let value = first else { continue }
                separator()
                append(key.formatForStatusBar(value), co2: key == .co2 ? value : nil)
            case .average:
                guard let a = first, let b = second else { continue }
                let value = (a + b) / 2
                separator()
                append(key.formatForStatusBar(value), co2: key == .co2 ? value : nil)
            case .both:
                guard first != nil || second != nil else { continue }
                separator()
                append(key.dualBarPrefix)
                append(first.map(key.formatCompactNumber) ?? "--", co2: key == .co2 ? first : nil)
                append("/")
                append(second.map(key.formatCompactNumber) ?? "--", co2: key == .co2 ? second : nil)
                append(key.dualBarSuffix)
            }
        }
        if !added {
            let states = mode == .primaryOnly ? [primary] : [primary, secondary]
            let reasons = states.compactMap(\.liveSnapshot).flatMap { snapshot in
                settings.statusBarMetrics.map { snapshot.freshness(for: $0, at: now, pollInterval: settings.pollInterval) }
            }
            if case .unmatched = primary { append("Air: ?") }
            else if mode != .primaryOnly, case .unmatched = secondary { append("Air: ?") }
            else if reasons.contains(.warmingUp) { append("预热中") }
            else if reasons.contains(.expired) { append("已过期") }
            else { append(mode == .average ? "均 --" : "Air: --") }
        }
        return result
    }
}
