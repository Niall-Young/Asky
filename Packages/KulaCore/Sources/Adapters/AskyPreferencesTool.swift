import Contracts
import Foundation
import ToolService

/// Controlled read/write access to Asky's own whitelisted preferences.
///
/// Only the in-app Agent may call it; external MCP never sees the tool at all. Feature switches are
/// deliberately absent — enabling a module stays behind `asky_enable_feature`.
public struct AskyPreferencesTool: ToolAdapter {
    public static let toolName = DesktopToolNames.preferences

    enum Action: String, CaseIterable {
        case describe, get, set, reset

        var isRead: Bool { self == .describe || self == .get }

        var allowedKeys: Set<String> {
            switch self {
            case .describe: ["action", "keys"]
            case .get: ["action", "key"]
            case .set: ["action", "key", "value", "expectedRevision"]
            case .reset: ["action", "key", "expectedRevision"]
            }
        }
    }

    /// First batch of whitelisted keys. Anything else is refused before the host is consulted.
    public static let allowedKeys: Set<String> = [
        "appearance", "brandColor", "liquidGlass", "useNumberGroupingSeparator",
        "defaultCurrencyCode", "defaultTimeZoneIdentifier", "screenColorFormat",
    ]

    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: Self.toolName,
            summary: CoreLocalization.text("读取并修改 Asky 常用偏好（仅应用内 Agent 可用）"),
            inputSchema: Args.schema([
                "action": ["type": "string", "enum": .array(Action.allCases.map { .string($0.rawValue) })],
                "key": ["type": "string", "enum": .array(Self.allowedKeys.sorted().map { .string($0) })],
                "keys": ["type": "array", "items": Args.stringProp],
                "value": ["anyOf": [["type": "string"], ["type": "boolean"]]],
                "expectedRevision": Args.stringProp,
            ], required: ["action"]),
            source: .askySettings,
            effect: .write,
            writeKind: .modify,
            confirmation: .always,
            externallyExposable: false
        )
    }

    private func action(_ a: JSONValue) throws -> Action {
        let raw = try Args.requiredString(a, "action").lowercased()
        guard let action = Action(rawValue: raw) else {
            throw ToolError(.invalidArguments, CoreLocalization.format("未知的动作：%@", raw))
        }
        let extra = Set(a.objectValue.map { Array($0.keys) } ?? []).subtracting(action.allowedKeys)
        guard extra.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 不适用于动作 %@",
                                                                       extra.sorted().joined(separator: "、"), action.rawValue))
        }
        return action
    }

    private func bridge() throws -> any AskyPreferencesBridge {
        guard let bridge = config.preferences else {
            throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持偏好读写"))
        }
        return bridge
    }

    private func key(_ a: JSONValue) throws -> String {
        let raw = try Args.requiredString(a, "key")
        guard Self.allowedKeys.contains(raw) else {
            throw ToolError(.invalidArguments, CoreLocalization.format("不支持的偏好键：%@", raw))
        }
        return raw
    }

    public func resolvedDefinition(_ arguments: JSONValue, origin: CallerOrigin) -> ToolDefinition {
        guard let raw = arguments["action"]?.stringValue?.lowercased(), let action = Action(rawValue: raw), action.isRead else {
            return definition
        }
        return ToolDefinition(name: Self.toolName, summary: definition.summary, inputSchema: definition.inputSchema,
                              source: .askySettings, effect: .read, confirmation: .never,
                              externallyExposable: false)
    }

    /// Every preference write is a one-by-one approval, whatever the approval mode is.
    public func requiresFreshApproval(_ arguments: JSONValue) async throws -> Bool {
        guard let raw = arguments["action"]?.stringValue?.lowercased(), let action = Action(rawValue: raw) else { return false }
        return !action.isRead
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let action = try action(a)
        switch action {
        case .describe, .get:
            return ConfirmationPreview(target: definition.summary, changes: [])
        case .set:
            let key = try key(a)
            guard let value = a["value"], value != .null else {
                throw ToolError(.invalidArguments, CoreLocalization.format("缺少参数 %@", "value"))
            }
            let current = try await bridge().descriptors().first { $0.key == key }
            guard let current else { throw ToolError(.targetNotFound, CoreLocalization.format("不支持的偏好键：%@", key)) }
            try validate(value, against: current)
            return ConfirmationPreview(
                target: key,
                changes: [CoreLocalization.format("由 %@ 改为 %@", display(current.value), display(value))],
                title: CoreLocalization.text("修改 Asky 偏好")
            )
        case .reset:
            let key = try key(a)
            let current = try await bridge().descriptors().first { $0.key == key }
            guard let current else { throw ToolError(.targetNotFound, CoreLocalization.format("不支持的偏好键：%@", key)) }
            return ConfirmationPreview(
                target: key,
                changes: [CoreLocalization.format("由 %@ 恢复为默认值 %@", display(current.value), display(current.defaultValue))],
                title: CoreLocalization.text("恢复 Asky 偏好默认值")
            )
        }
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let action = try action(a)
        switch action {
        case .describe:
            let requested = a["keys"]?.arrayValue?.compactMap(\.stringValue)
            var descriptors = await (try bridge()).descriptors()
            if let requested, !requested.isEmpty {
                let unknown = requested.filter { !Self.allowedKeys.contains($0) }
                guard unknown.isEmpty else {
                    throw ToolError(.invalidArguments, CoreLocalization.format("不支持的偏好键：%@", unknown.sorted().joined(separator: "、")))
                }
                descriptors = descriptors.filter { requested.contains($0.key) }
            }
            return AdapterOutput(
                output: .object([
                    "status": .string("completed"),
                    "action": .string("describe"),
                    "items": .array(descriptors.map(\.json)),
                ]),
                targets: descriptors.map { TargetRef(kind: "asky-preference", identifier: $0.key) }
            )
        case .get:
            let key = try key(a)
            guard let descriptor = await (try bridge()).descriptors().first(where: { $0.key == key }) else {
                throw ToolError(.targetNotFound, CoreLocalization.format("不支持的偏好键：%@", key))
            }
            var obj = descriptor.json.objectValue ?? [:]
            obj["status"] = .string("completed")
            obj["action"] = .string("get")
            return AdapterOutput(output: .object(obj), targets: [TargetRef(kind: "asky-preference", identifier: key)])
        case .set:
            let key = try key(a)
            guard let value = a["value"], value != .null else {
                throw ToolError(.invalidArguments, CoreLocalization.format("缺少参数 %@", "value"))
            }
            let bridge = try bridge()
            guard let current = await bridge.descriptors().first(where: { $0.key == key }) else {
                throw ToolError(.targetNotFound, CoreLocalization.format("不支持的偏好键：%@", key))
            }
            try validate(value, against: current)
            let mutation = try await bridge.set(key: key, value: value,
                                                expectedRevision: try Args.string(a["expectedRevision"], "expectedRevision", required: false))
            return AdapterOutput(
                output: .object(["status": .string("completed"), "action": .string("set")]
                    .merging(mutation.json.objectValue ?? [:]) { _, new in new }),
                targets: [TargetRef(kind: "asky-preference", identifier: key)]
            )
        case .reset:
            let key = try key(a)
            let bridge = try bridge()
            let mutation = try await bridge.reset(key: key,
                                                  expectedRevision: try Args.string(a["expectedRevision"], "expectedRevision", required: false))
            return AdapterOutput(
                output: .object(["status": .string("completed"), "action": .string("reset")]
                    .merging(mutation.json.objectValue ?? [:]) { _, new in new }),
                targets: [TargetRef(kind: "asky-preference", identifier: key)]
            )
        }
    }

    /// The host owns the real value domain; this rejects anything outside the published allow-list
    /// before a confirmation prompt or write can reach it.
    private func validate(_ value: JSONValue, against descriptor: AskyPreferenceDescriptor) throws {
        if descriptor.type == "boolean" {
            guard value.boolValue != nil else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值类型不受支持：%@", descriptor.key))
            }
        } else if descriptor.type == "string" {
            guard value.stringValue != nil else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值类型不受支持：%@", descriptor.key))
            }
        }
        if descriptor.key == "defaultTimeZoneIdentifier" {
            guard let tz = value.stringValue, TimeZone.knownTimeZoneIdentifiers.contains(tz) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值不在允许范围内：%@", descriptor.key))
            }
            return
        }
        guard let allowed = descriptor.allowedValues else { return }
        guard allowed.contains(value) else {
            throw ToolError(.invalidArguments, CoreLocalization.format("偏好值不在允许范围内：%@", descriptor.key))
        }
    }

    private func display(_ value: JSONValue) -> String {
        if let text = value.stringValue { return text }
        if let flag = value.boolValue { return flag ? "true" : "false" }
        return String(describing: value)
    }
}
