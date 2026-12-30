import Foundation

/// macOS system permissions a desktop capability may depend on.
///
/// Kept in `Contracts` so every layer (Router, ToolService, Adapters, App) reports the same
/// structured denial instead of a free-form message, and never confuses it with `featureDisabled`.
public enum DesktopPermission: String, CaseIterable, Sendable, Hashable, Codable {
    case accessibility
    case screenRecording
    case fullDiskAccess
    case automation
    case contacts
    case calendar
    case reminders
    case bluetooth

    /// Every desktop permission is granted in Asky's own permission pane, never by the agent.
    public static let settingsURL = "asky://settings/permissions"

    public var title: String {
        switch self {
        case .accessibility: CoreLocalization.text("辅助功能")
        case .screenRecording: CoreLocalization.text("屏幕录制")
        case .fullDiskAccess: CoreLocalization.text("完全磁盘访问")
        case .automation: CoreLocalization.text("自动化")
        case .contacts: CoreLocalization.text("通讯录")
        case .calendar: CoreLocalization.text("日历")
        case .reminders: CoreLocalization.text("提醒事项")
        case .bluetooth: CoreLocalization.text("蓝牙")
        }
    }
}

public extension OpenRouteOutcome {
    /// A missing macOS system permission. Distinct from `featureDisabled` / `sourceDisabled`:
    /// the module is on, the operating system simply has not granted access yet.
    static func missingPermission(_ permission: DesktopPermission) -> OpenRouteOutcome {
        .permissionDenied(permission.rawValue)
    }
}

/// Structured receipt for a capability that stopped at a missing system permission.
public enum DesktopPermissionReceipt {
    public static func denied(_ permission: DesktopPermission, reason: String? = nil) -> JSONValue {
        var result: [String: JSONValue] = [
            "status": .string("permissionDenied"),
            "permission": .string(permission.rawValue),
            "permissionName": .string(permission.title),
            "settingsURL": .string(DesktopPermission.settingsURL),
            "opened": .bool(false),
            "retryableAfterGrant": .bool(true),
        ]
        if let reason, !reason.isEmpty { result["reason"] = .string(reason) }
        return .object(result)
    }
}

/// Reserved extension point for batch B (files / applications / windows).
///
/// Batch A only freezes the contract so later packages can register an implementation without
/// touching the shared policy, approval or receipt pipeline.
public protocol DesktopTargetBridge: Sendable {
    /// Resolves a session-scoped reference into a typed description. Implementations must re-verify
    /// the real path, bundle identity or pid + launch time before returning.
    func resolve(targetRef: String) async throws -> JSONValue
}

/// Reserved extension point for batch C (screenshots / OCR / color picking).
public protocol CaptureBridge: Sendable {
    /// Produces a short-lived capture reference. Never persists a screenshot library.
    func capture(request: JSONValue) async throws -> JSONValue
}

public protocol DesktopOperationsBridge: Sendable {}

/// Optional bridges a host may register. Absent bridges simply keep their domains undiscoverable.
public struct DesktopBridges: Sendable {
    public var target: (any DesktopTargetBridge)?
    public var operations: (any DesktopOperationsBridge)?
    public var capture: (any CaptureBridge)?

    public init(target: (any DesktopTargetBridge)? = nil, capture: (any CaptureBridge)? = nil,
                operations: (any DesktopOperationsBridge)? = nil) {
        self.operations = operations
        self.target = target
        self.capture = capture
    }

    public static let none = DesktopBridges()
}
