import Foundation

/// Only local module switches. Data sharing and system permissions are never writable here.
public enum AskyFeature: String, CaseIterable, Sendable {
    case notepad, snippets, windowManagement, systemActions, systemSettings, browserSearch
    case colorPicker, screenshot, contacts, plugins, quickActions

    public static let enableTool = "asky_enable_feature"

    public var source: DataSourceID? {
        switch self {
        case .notepad: .notepad
        case .snippets: .snippets
        case .windowManagement: .windowManagement
        case .systemActions: .systemActions
        case .browserSearch: .chrome
        case .contacts: .contacts
        case .plugins: .plugins
        case .systemSettings, .colorPicker, .screenshot, .quickActions: nil
        }
    }

    public var settingsTab: String {
        switch self {
        case .windowManagement: "windows"
        case .browserSearch: "chrome"
        case .plugins: "extensions"
        default: rawValue
        }
    }

    public var title: String {
        switch self {
        case .notepad: CoreLocalization.text("记事本")
        case .snippets: CoreLocalization.text("文本片段")
        case .windowManagement: CoreLocalization.text("窗口管理")
        case .systemActions: CoreLocalization.text("系统动作")
        case .systemSettings: CoreLocalization.text("系统设置")
        case .browserSearch: CoreLocalization.text("浏览器搜索")
        case .colorPicker: CoreLocalization.text("取色器")
        case .screenshot: CoreLocalization.text("截图")
        case .contacts: CoreLocalization.text("通讯录")
        case .plugins: CoreLocalization.text("插件")
        case .quickActions: CoreLocalization.text("快捷操作")
        }
    }

    public func disabledMessage(inChat: Bool) -> String {
        var message = CoreLocalization.format("%@ 未开启", title) + " (asky://settings/\(settingsTab))"
        if inChat { message += " " + CoreLocalization.format("经用户确认后可调用 %@ 开启", Self.enableTool + "(feature: \(rawValue))") }
        return message
    }
}

public enum OpenRouteOutcome: Sendable, Hashable {
    case opened, completed, pending, cancelled, busy, notFound
    case featureDisabled(AskyFeature)
    case commandDisabled(String, settingsTab: String)
    case sourceDisabled(DataSourceID)
    case permissionDenied(String)
    case failed(String)

    public var succeeded: Bool { self == .opened || self == .completed }

    public var executionStatus: ExecutionStatus {
        switch self {
        case .opened, .completed: .completed
        case .pending: .pendingVerification
        case .cancelled: .cancelled
        case .failed, .notFound: .failed
        case .featureDisabled, .commandDisabled, .sourceDisabled, .permissionDenied, .busy: .rejected
        }
    }

    public func receipt(url: String?, inChat: Bool, enabled: AskyFeature? = nil) -> JSONValue {
        var result: [String: JSONValue] = ["opened": .bool(url != nil && succeeded)]
        if let url { result["url"] = .string(url) }
        if let enabled { result["enabledFeature"] = .string(enabled.rawValue) }
        var tab: String?
        let status: String
        switch self {
        case .opened: status = "opened"
        case .completed: status = "completed"
        case .pending: status = "pending"
        case .cancelled: status = "cancelled"
        case .busy: status = "busy"
        case .notFound: status = "notFound"
        case .failed(let reason):
            status = "failed"
            result["reason"] = .string(reason)
        case .featureDisabled(let feature):
            status = "featureDisabled"
            tab = feature.settingsTab
            result["featureKey"] = .string(feature.rawValue)
            result["featureName"] = .string(feature.title)
            result["canEnableInChat"] = .bool(inChat)
            result["reason"] = .string(feature.disabledMessage(inChat: inChat))
            if inChat { result["tool"] = .string(AskyFeature.enableTool) }
        case .commandDisabled(let id, let settingsTab):
            status = "commandDisabled"
            tab = settingsTab
            result["commandID"] = .string(id)
        case .sourceDisabled(let source):
            status = "sourceDisabled"
            tab = "dataAndMCP"
            result["source"] = .string(source.rawValue)
        case .permissionDenied(let permission):
            status = "permissionDenied"
            tab = "permissions"
            result["permission"] = .string(permission)
            // A missing macOS grant is never a disabled module: say so explicitly and point at the pane.
            result["opened"] = .bool(false)
            result["retryableAfterGrant"] = .bool(true)
        }
        result["status"] = .string(status)
        if let tab { result["settingsURL"] = .string("asky://settings/" + tab) }
        return .object(result)
    }
}
