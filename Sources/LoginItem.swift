import AppKit
import ServiceManagement

enum LoginItemState: Equatable {
    case off, enabled, approvalRequired, unavailable

    var registered: Bool { self == .enabled || self == .approvalRequired }
    var label: String {
        switch self {
        case .off: "未开启"
        case .enabled: "已开启"
        case .approvalRequired: "需要在系统设置中允许"
        case .unavailable: "当前应用无法管理登录项"
        }
    }
}

@MainActor
protocol LoginItemManaging {
    var state: LoginItemState { get }
    func setRegistered(_ enabled: Bool) throws
    func openSettings()
}

/// 仅由正在运行的 AirMenuBar 管理自身登录项，不写 LaunchAgent 或复制辅助应用。
@MainActor
struct AppLoginItem: LoginItemManaging {
    private var isMainApp: Bool {
        Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier &&
            Bundle.main.bundleURL.pathExtension == "app"
    }

    var state: LoginItemState {
        guard isMainApp else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .notRegistered: return .off
        case .enabled: return .enabled
        case .requiresApproval: return .approvalRequired
        case .notFound: return .unavailable
        @unknown default: return .unavailable
        }
    }

    func setRegistered(_ enabled: Bool) throws {
        let current = state
        guard current != .unavailable else { throw CocoaError(.featureUnsupported) }
        guard current.registered != enabled else { return }
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }

    func openSettings() {
        if isMainApp { SMAppService.openSystemSettingsLoginItems() }
    }
}

@MainActor
final class LoginItemView: NSStackView {
    private let service: any LoginItemManaging
    private let toggle = NSButton(checkboxWithTitle: "登录时启动 \(AppIdentity.displayName)", target: nil, action: nil)
    private let message = NSTextField(labelWithString: "")
    private let system = NSButton(title: "登录项设置…", target: nil, action: nil)
    private var original: LoginItemState = .unavailable
    private var changed: Bool { (toggle.state == .on) != original.registered }

    init(service: any LoginItemManaging) {
        self.service = service
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 7
        toggle.font = .systemFont(ofSize: 12)
        toggle.target = self
        toggle.action = #selector(updateMessage)
        system.controlSize = .small
        system.target = self
        system.action = #selector(openSettings)
        message.font = .systemFont(ofSize: 10.5)
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.setContentHuggingPriority(.defaultLow, for: .horizontal)
        [toggle, message, system].forEach { addArrangedSubview($0) }
    }

    required init?(coder: NSCoder) { nil }

    func reload(keepingEdits: Bool = false) {
        if keepingEdits && changed { return }
        original = service.state
        toggle.state = original.registered ? .on : .off
        toggle.isEnabled = original != .unavailable
        system.isEnabled = original != .unavailable
        updateMessage()
    }

    @objc private func updateMessage() {
        message.stringValue = changed ? "保存后生效" : original.label
        message.toolTip = message.stringValue
        message.textColor = !changed && original == .approvalRequired ? .systemOrange : .secondaryLabelColor
    }

    @objc private func openSettings() { service.openSettings() }

    // 注册失败时读回系统真实状态。系统待批准的状态不能显示为已开启。
    func applyIfNeeded() throws -> Bool {
        guard changed else { return false }
        let desired = toggle.state == .on
        do {
            try service.setRegistered(desired)
        } catch {
            reload()
            if desired && original == .approvalRequired { return true }
            throw error
        }
        reload()
        guard original != .unavailable, original.registered == desired else { throw CocoaError(.featureUnsupported) }
        return original == .approvalRequired
    }
}
