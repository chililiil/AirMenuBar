import AppKit

enum AnalysisPage: Int, CaseIterable {
    case daily, ventilation, difference

    var title: String {
        switch self {
        case .daily: "每日报告"
        case .ventilation: "通风分析"
        case .difference: "双机差值"
        }
    }
}

@MainActor
final class AnalysisWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    var onHistory: (() -> Void)?
    var onSettings: (() -> Void)?

    private let controller: MonitorController
    private let archive: HistoryArchive
    private let session: VentilationSession
    private let tabs = NSSegmentedControl(labels: AnalysisPage.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let container = NSView()
    private var activeView: NSView?
    private var daily: DailyReportView?
    private var ventilation: VentilationView?
    private var difference: DifferenceView?
    private(set) var selected: AnalysisPage = .daily

    init(controller: MonitorController, archive: HistoryArchive, session: VentilationSession) {
        self.controller = controller
        self.archive = archive
        self.session = session
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 770, height: 546),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 730, height: 516)
        window.title = "\(AppIdentity.displayName) · 空气分析"
        window.isReleasedWhenClosed = false
        let surface = AdaptiveSurfaceView(frame: window.contentLayoutRect)
        surface.darkColor = .windowBackgroundColor
        surface.lightColor = .windowBackgroundColor
        surface.autoresizingMask = [.width, .height]
        window.contentView = surface
        window.center()
        super.init(window: window)
        window.delegate = self

        tabs.target = self
        tabs.action = #selector(changePage)
        tabs.segmentDistribution = .fillEqually
        tabs.setAccessibilityLabel("分析内容")
        let history = NSButton(title: "历史记录…", target: self, action: #selector(openHistory))
        let settings = NSButton(title: "设置…", target: self, action: #selector(openSettings))
        let toolbar = NSStackView(views: [tabs, NSView(), history, settings])
        toolbar.alignment = .centerY
        toolbar.spacing = 8
        for child in [toolbar, container] {
            child.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(child)
            child.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 20).isActive = true
            child.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -20).isActive = true
        }
        NSLayoutConstraint.activate([
            tabs.widthAnchor.constraint(equalToConstant: 322),
            toolbar.topAnchor.constraint(equalTo: surface.topAnchor, constant: 14),
            toolbar.heightAnchor.constraint(equalToConstant: 28),
            container.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 16),
            container.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -18)
        ])
        if case .running = session.state { selected = .ventilation }
    }

    required init?(coder: NSCoder) { nil }

    func showAndActivate(_ page: AnalysisPage? = nil) {
        select(page ?? selected)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func openHistory() { onHistory?() }
    @objc private func openSettings() { onSettings?() }

    @objc private func changePage() {
        if let page = AnalysisPage(rawValue: tabs.selectedSegment) { select(page) }
    }

    // 延迟创建分析内容，只有可见的当前页随轮询刷新。切换页面或关闭窗口时取消旧查询。
    func select(_ page: AnalysisPage) {
        selected = page
        tabs.selectedSegment = page.rawValue
        let view: NSView
        switch page {
        case .daily:
            let report = daily ?? DailyReportView(controller: controller, archive: archive)
            daily = report
            view = report
        case .ventilation:
            let record = ventilation ?? VentilationView(controller: controller, session: session)
            ventilation = record
            view = record
        case .difference:
            let comparison = difference ?? DifferenceView(controller: controller)
            difference = comparison
            view = comparison
        }
        if activeView !== view {
            daily?.deactivate()
            activeView?.removeFromSuperview()
            activeView = view
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        refresh(force: true)
    }

    func refresh(force: Bool = false) {
        guard force || window?.occlusionState.contains(.visible) == true else { return }
        switch selected {
        case .daily: daily?.refresh(force: force)
        case .ventilation: ventilation?.refresh()
        case .difference: difference?.refresh()
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true { refresh() }
        else { daily?.deactivate() }
    }

    func windowWillClose(_ notification: Notification) {
        daily?.deactivate()
        onClose?()
    }
}
