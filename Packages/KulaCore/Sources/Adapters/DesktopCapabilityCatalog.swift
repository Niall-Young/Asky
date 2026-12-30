import Contracts
import Foundation
import ToolService

/// One whitelisted Asky preference as the Agent sees it.
public struct AskyPreferenceDescriptor: Sendable, Hashable {
    public let key: String
    /// `"string"` or `"boolean"`.
    public let type: String
    /// Every accepted value, or nil when the value is free-form but still validated by the host.
    public let allowedValues: [JSONValue]?
    public let value: JSONValue
    public let defaultValue: JSONValue
    /// Optimistic-concurrency token derived from the current persisted values.
    public let revision: String

    public init(key: String, type: String, allowedValues: [JSONValue]?, value: JSONValue,
                defaultValue: JSONValue, revision: String) {
        self.key = key
        self.type = type
        self.allowedValues = allowedValues
        self.value = value
        self.defaultValue = defaultValue
        self.revision = revision
    }

    public var json: JSONValue {
        var obj: [String: JSONValue] = [
            "key": .string(key),
            "type": .string(type),
            "value": value,
            "defaultValue": defaultValue,
            "revision": .string(revision),
        ]
        if let allowedValues { obj["allowedValues"] = .array(allowedValues) }
        return .object(obj)
    }
}

/// Result of a controlled preference write, read back from the real persisted state.
public struct AskyPreferenceMutation: Sendable, Hashable {
    public let key: String
    public let oldValue: JSONValue
    public let newValue: JSONValue
    public let persisted: Bool
    public let applied: Bool
    public let revision: String
    public let restartRequired: Bool

    public init(key: String, oldValue: JSONValue, newValue: JSONValue, persisted: Bool,
                applied: Bool, revision: String, restartRequired: Bool = false) {
        self.key = key
        self.oldValue = oldValue
        self.newValue = newValue
        self.persisted = persisted
        self.applied = applied
        self.revision = revision
        self.restartRequired = restartRequired
    }

    public var json: JSONValue {
        [
            "key": .string(key),
            "oldValue": oldValue,
            "newValue": newValue,
            "persisted": .bool(persisted),
            "applied": .bool(applied),
            "revision": .string(revision),
            "restartRequired": .bool(restartRequired),
        ]
    }
}

/// Host bridge for Asky's own whitelisted preferences.
///
/// The host owns validation, persistence and read-back; the adapter only projects the result.
/// Feature switches are deliberately absent: enabling a module stays behind `asky_enable_feature`.
public protocol AskyPreferencesBridge: Sendable {
    func descriptors() async -> [AskyPreferenceDescriptor]
    /// Throws `ToolError(.conflict, …)` when `expectedRevision` no longer matches.
    func set(key: String, value: JSONValue, expectedRevision: String?) async throws -> AskyPreferenceMutation
    func reset(key: String, expectedRevision: String?) async throws -> AskyPreferenceMutation
}

/// One discoverable desktop capability domain. Discovery never lists static action IDs.
public struct DesktopCapabilityEntry: Sendable, Hashable {
    public let domain: String
    public let tool: String
    public let summary: String
    public let actions: [String]
    public let permissions: [DesktopPermission]
    public let interactive: Bool
    /// Delivery batch that owns the implementation.
    public let batch: String

    public init(domain: String, tool: String, summary: String, actions: [String],
                permissions: [DesktopPermission] = [], interactive: Bool = false, batch: String) {
        self.domain = domain
        self.tool = tool
        self.summary = summary
        self.actions = actions
        self.permissions = permissions
        self.interactive = interactive
        self.batch = batch
    }

    public var json: JSONValue {
        [
            "domain": .string(domain),
            "tool": .string(tool),
            "summary": .string(summary),
            "actions": .array(actions.map(JSONValue.string)),
            "permissions": .array(permissions.map { .string($0.rawValue) }),
            "interactive": .bool(interactive),
            "batch": .string(batch),
        ]
    }
}

/// Authorized desktop capability domains. Only domains the host actually wired and enabled are discoverable.
public enum DesktopCapabilityCatalog {
    public static func entries(config: AskyBuiltinToolsConfig) -> [DesktopCapabilityEntry] {
        var entries: [DesktopCapabilityEntry] = []
        if ToolAccess.denial(for: .systemActions, feature: .systemActions) == nil {
            entries.append(DesktopCapabilityEntry(
                domain: "system",
                tool: DesktopToolNames.system,
                summary: CoreLocalization.text("查询并执行 macOS 系统动作与系统开关"),
                actions: ["list", "probe", "run", "set", "nowPlaying"],
                permissions: [],
                batch: "A"
            ))
        }
        if ToolAccess.denial(for: nil, feature: .systemSettings) == nil {
            entries.append(DesktopCapabilityEntry(
                domain: "systemSettings",
                tool: DesktopToolNames.system,
                summary: CoreLocalization.text("查询并直达 macOS 系统设置面板"),
                actions: ["listSettings", "openSetting"],
                permissions: [],
                batch: "A"
            ))
        }
        if config.preferences != nil, ToolAccess.denial(for: .askySettings) == nil {
            entries.append(DesktopCapabilityEntry(
                domain: "preferences",
                tool: DesktopToolNames.preferences,
                summary: CoreLocalization.text("读取并修改 Asky 常用偏好"),
                actions: ["describe", "get", "set", "reset"],
                permissions: [],
                batch: "A"
            ))
        }
        if let bridge = config.desktopBridges.target as? DesktopTargets, ToolAccess.origin == nil || ToolAccess.inChat {
            for domain in DesktopDomain.allCases where bridge.enabled(domain.command) &&
                ToolAccess.denial(for: domain.source, feature: domain == .windows ? .windowManagement : nil) == nil {
                entries.append(DesktopCapabilityEntry(
                    domain: domain.rawValue, tool: domain.name, summary: domain.summary,
                    actions: domain.actions, permissions: domain == .windows ? [.accessibility] : [], batch: "B"
                ))
            }
        }
        let captureActions = CaptureAction.allCases.filter { ToolAccess.denial(for: .launcher, feature: $0.feature) == nil }
        if config.desktopBridges.capture != nil, !captureActions.isEmpty {
            entries.append(DesktopCapabilityEntry(
                domain: "capture",
                tool: DesktopToolNames.capture,
                summary: CoreLocalization.text("屏幕捕获、取色与文字识别"),
                actions: captureActions.map(\.rawValue),
                permissions: captureActions.contains(.area) ? [.screenRecording] : [],
                interactive: true,
                batch: "C"
            ))
        }
        if let host = config.desktopBridges.operations as? DesktopOperations, ToolAccess.origin == nil || ToolAccess.inChat {
            entries += OperationDomain.allCases.compactMap { OperationTool(domain: $0, config: config, host: host).entry }
            if ToolAccess.denial(for: .askySettings) == nil {
                entries.append(.init(domain: "calculator", tool: "calculator_evaluate",
                    summary: CoreLocalization.text("计算、换算与历史续算"), actions: CalculatorEvaluateTool.modes, batch: "D"))
            }
        }
        return entries
    }

    /// Keyword search over authorized domains only. Never touches files, history or the clipboard.
    public static func search(query: String, limit: Int, config: AskyBuiltinToolsConfig) -> [DesktopCapabilityEntry] {
        let entries = entries(config: config)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(entries.prefix(limit)) }
        return Array(entries.filter { entry in
            (entry.tool == DesktopToolNames.records && RecordKind.allCases.contains { $0.allowed && $0.rawValue.localizedStandardContains(trimmed) })
                || (entry.tool == DesktopToolNames.commands && CommandKind.allCases.contains {
                    $0.rawValue.localizedStandardContains(trimmed) && ToolAccess.denial(for: $0.source, feature: $0.feature) == nil
                })
                || entry.domain.localizedStandardContains(trimmed)
                || entry.tool.localizedStandardContains(trimmed)
                || entry.summary.localizedStandardContains(trimmed)
                || entry.actions.contains { name in
                    name.localizedStandardContains(trimmed) ||
                    (entry.tool == DesktopToolNames.capture && CaptureAction(rawValue: name)?.title.localizedStandardContains(trimmed) == true)
                }
                || PinyinMatcher.matches(trimmed, in: entry.summary)
        }.prefix(limit))
    }
}
