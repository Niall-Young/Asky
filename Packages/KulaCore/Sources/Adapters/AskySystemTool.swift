import Contracts
import Foundation
import ToolService

/// Domain tool for macOS system actions, toggles and System Settings panes.
///
/// One entry point replaces the three legacy tools for the in-app Agent; the legacy tools stay
/// callable and stay visible to Launcher and external MCP callers. Every action decodes into its
/// real definition so reads stay reads and high-impact writes always reach a one-by-one approval.
public struct AskySystemTool: ToolAdapter {
    public static let toolName = DesktopToolNames.system

    enum Action: String, CaseIterable {
        case list, probe, run, set, listSettings, openSetting, nowPlaying

        static func parse(_ raw: String) -> Action? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return allCases.first { $0.rawValue.caseInsensitiveCompare(trimmed) == .orderedSame }
        }

        var isRead: Bool {
            switch self {
            case .list, .probe, .listSettings, .nowPlaying: true
            case .run, .set, .openSetting: false
            }
        }

        var isSystemSettingAction: Bool {
            self == .listSettings || self == .openSetting
        }

        /// Arguments accepted by this action. Anything else is rejected instead of silently ignored.
        var allowedKeys: Set<String> {
            switch self {
            case .list: ["action", "query", "probeStates", "limit"]
            case .probe: ["action", "id"]
            case .run: ["action", "id", "volume", "step", "ejectScope", "excludedBundleIDs"]
            case .set: ["action", "id", "desired"]
            case .listSettings: ["action", "query", "limit"]
            case .openSetting: ["action", "id"]
            case .nowPlaying: ["action"]
            }
        }
    }

    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: Self.toolName,
            summary: CoreLocalization.text("查询并执行 macOS 系统动作与系统开关，并可直达系统设置面板"),
            inputSchema: Args.schema([
                "action": ["type": "string", "enum": .array(Action.allCases.map { .string($0.rawValue) })],
                "id": Args.stringProp,
                "desired": ["type": "boolean"],
                "volume": Args.intProp,
                "step": Args.intProp,
                "ejectScope": ["type": "string", "enum": .array(SystemActionEjectScope.allCases.map { .string($0.rawValue) })],
                "excludedBundleIDs": ["type": "array", "items": Args.stringProp],
                "query": Args.stringProp,
                "probeStates": ["type": "boolean"],
                "limit": Args.intProp,
            ], required: ["action"]),
            source: .launcher,
            effect: .write,
            writeKind: .modify,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: false
        )
    }

    private func action(_ a: JSONValue) throws -> Action {
        let raw = try Args.requiredString(a, "action")
        guard let action = Action.parse(raw) else {
            throw ToolError(.invalidArguments, CoreLocalization.format("未知的动作：%@", raw))
        }
        let extra = Set(a.objectValue.map { Array($0.keys) } ?? []).subtracting(action.allowedKeys)
        guard extra.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 不适用于动作 %@",
                                                                       extra.sorted().joined(separator: "、"), action.rawValue))
        }
        return action
    }

    public func resolvedDefinition(_ arguments: JSONValue, origin: CallerOrigin) -> ToolDefinition {
        guard let raw = arguments["action"]?.stringValue, let action = Action.parse(raw) else {
            return definition
        }
        let source: DataSourceID = action.isSystemSettingAction ? .launcher : .systemActions
        if action.isRead {
            return ToolDefinition(name: Self.toolName, summary: definition.summary, inputSchema: definition.inputSchema,
                                  source: source, effect: .read, confirmation: .never,
                                  externallyExposable: false)
        }
        if action == .openSetting {
            return ToolDefinition(name: Self.toolName, summary: definition.summary, inputSchema: definition.inputSchema,
                                  source: .launcher, effect: .write, writeKind: .handoff,
                                  confirmation: .explicitDirectOtherwiseConfirm, externallyExposable: false)
        }
        return ToolDefinition(name: Self.toolName, summary: definition.summary, inputSchema: definition.inputSchema,
                              source: .systemActions, effect: .write, writeKind: .modify,
                              confirmation: .explicitDirectOtherwiseConfirm, externallyExposable: false)
    }

    public func requiresFreshApproval(_ arguments: JSONValue) async throws -> Bool {
        guard let raw = arguments["action"]?.stringValue,
              let action = Action.parse(raw), action == .run || action == .set,
              let id = arguments["id"]?.stringValue, let resolved = DesktopActionPolicy.resolveAction(id) else {
            return false
        }
        return DesktopActionPolicy.requiresFreshApproval(resolved.id)
    }

    // MARK: - Resolution

    private func resolveAction(_ a: JSONValue) throws -> SystemAction {
        let raw = try Args.requiredString(a, "id")
        guard let action = DesktopActionPolicy.resolveAction(raw) else {
            throw ToolError(.invalidArguments, CoreLocalization.format("未知的系统动作：%@", raw))
        }
        guard config.enabledSystemActions().contains(action.id) else {
            throw ToolError(.sourceDisabled, CoreLocalization.format("系统动作未启用：%@", CoreLocalization.text(action.titleKey)))
        }
        return action
    }

    private func resolvePane(_ a: JSONValue) throws -> SystemSettingPane {
        let raw = try Args.requiredString(a, "id")
        guard let pane = SystemSettingCatalog.pane(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            ?? SystemSettingCatalog.all.first(where: {
                CoreLocalization.text($0.titleKey).caseInsensitiveCompare(raw) == .orderedSame
                    || $0.englishTitle.caseInsensitiveCompare(raw) == .orderedSame
            }) else {
            throw ToolError(.invalidArguments, CoreLocalization.format("未知的系统设置面板：%@", raw))
        }
        guard config.enabledSystemSettings().contains(pane.id) else {
            throw ToolError(.sourceDisabled, CoreLocalization.format("系统设置面板未启用：%@", CoreLocalization.text(pane.titleKey)))
        }
        return pane
    }

    private func executionOptions(_ a: JSONValue) throws -> SystemActionExecutionOptions {
        try SystemActionsRunTool.buildExecutionOptions(from: a, snapshot: config.systemActionPreferences())
    }

    private func denial(for action: Action) -> OpenRouteOutcome? {
        action.isSystemSettingAction
            ? ToolAccess.denial(for: nil, feature: .systemSettings)
            : ToolAccess.denial(for: .systemActions, feature: .systemActions)
    }

    // MARK: - Preview

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let action = try action(a)
        switch action {
        case .run, .set:
            let resolved = try resolveAction(a)
            let title = CoreLocalization.text(resolved.titleKey)
            var changes = [CoreLocalization.text(resolved.detailKey)]
            if action == .set {
                guard resolved.isToggle else {
                    throw ToolError(.invalidArguments, CoreLocalization.format("该系统动作不支持目标设值：%@", title))
                }
                guard let desired = a["desired"]?.boolValue else {
                    throw ToolError(.invalidArguments, CoreLocalization.format("缺少参数 %@", "desired"))
                }
                changes.append(CoreLocalization.format("目标状态：%@", desired ? CoreLocalization.text("已开启") : CoreLocalization.text("已关闭")))
            }
            let options = try executionOptions(a)
            if resolved.id == .ejectDisks {
                changes.append(options.ejectScope == .diskImagesOnly
                    ? CoreLocalization.text("范围：仅磁盘映像")
                    : CoreLocalization.text("范围：全部可移除磁盘"))
            }
            if !options.excludedBundleIdentifiers.isEmpty,
               [.quitOtherApps, .quitAllApps, .hideOtherApps, .restartFrontmostApp].contains(resolved.id) {
                changes.append(CoreLocalization.format("已排除 %d 个应用", options.excludedBundleIdentifiers.count))
            }
            return ConfirmationPreview(target: title, changes: changes)
        case .openSetting:
            if denial(for: .openSetting) != nil {
                return ConfirmationPreview(target: CoreLocalization.text("系统设置"), changes: [])
            }
            let pane = try resolvePane(a)
            return ConfirmationPreview(target: CoreLocalization.text(pane.titleKey), changes: [CoreLocalization.text("打开系统设置面板")])
        case .list, .probe, .listSettings, .nowPlaying:
            return ConfirmationPreview(target: definition.summary, changes: [])
        }
    }

    // MARK: - Execute

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let action = try action(a)
        if let denied = denial(for: action) {
            return AdapterOutput(route: denied, url: nil)
        }
        switch action {
        case .list: return try await list(a)
        case .probe: return try await probe(a)
        case .run: return try await run(a)
        case .set: return try await set(a)
        case .listSettings: return try listSettings(a)
        case .openSetting: return try await openSetting(a)
        case .nowPlaying: return try await nowPlaying()
        }
    }

    private func list(_ a: JSONValue) async throws -> AdapterOutput {
        let query = ((try Args.string(a["query"], "query", required: false)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldProbe = a["probeStates"]?.boolValue ?? true
        let limit = Args.int(a["limit"], default: 50, max: 50)
        let enabled = config.enabledSystemActions()
        let candidates = SystemActionCatalog.all.filter { item in
            guard enabled.contains(item.id) else { return false }
            guard !query.isEmpty else { return true }
            let title = CoreLocalization.text(item.titleKey)
            return title.localizedStandardContains(query)
                || item.englishTitle.localizedStandardContains(query)
                || item.id.rawValue.localizedStandardContains(query)
                || item.defaultSearchAliases.contains { $0.localizedStandardContains(query) }
                || PinyinMatcher.matches(query, in: title)
        }
        let probeIDs = shouldProbe ? candidates.filter { !$0.isSlowProbe || !query.isEmpty }.map(\.id) : []
        let states = probeIDs.isEmpty ? [:] : await config.systemActionsRuntime.probeStates(probeIDs)
        let rows: [JSONValue] = candidates.prefix(limit).map { item in
            var obj: [String: JSONValue] = [
                "id": .string(item.id.rawValue),
                "title": .string(CoreLocalization.text(item.titleKey)),
                "englishTitle": .string(item.englishTitle),
                "kind": .string(item.kind.rawValue),
                "group": .string(item.group.rawValue),
                "supportsSet": .bool(item.isToggle),
                "requiresFreshApproval": .bool(DesktopActionPolicy.requiresFreshApproval(item.id)),
            ]
            if let state = states[item.id], state.known {
                obj["available"] = .bool(state.available)
                if item.isToggle { obj["isOn"] = .bool(state.enabled) }
                if let detail = state.detail, !detail.isEmpty { obj["detail"] = .string(detail) }
            }
            return .object(obj)
        }
        return AdapterOutput(
            output: .object(["status": .string("completed"), "action": .string("list"), "items": .array(rows)]),
            targets: candidates.prefix(limit).map { TargetRef(kind: "system-action", identifier: $0.id.rawValue) }
        )
    }

    private func probe(_ a: JSONValue) async throws -> AdapterOutput {
        let resolved = try resolveAction(a)
        let state = await config.systemActionsRuntime.probeStates([resolved.id])[resolved.id]
        var obj: [String: JSONValue] = [
            "status": .string("completed"),
            "action": .string("probe"),
            "id": .string(resolved.id.rawValue),
            "title": .string(CoreLocalization.text(resolved.titleKey)),
            "known": .bool(state?.known ?? false),
            "available": .bool(state?.available ?? false),
            "supportsSet": .bool(resolved.isToggle),
        ]
        if resolved.isToggle, let state, state.known { obj["isOn"] = .bool(state.enabled) }
        if let detail = state?.detail, !detail.isEmpty { obj["detail"] = .string(detail) }
        return AdapterOutput(output: .object(obj), targets: [TargetRef(kind: "system-action", identifier: resolved.id.rawValue)])
    }

    private func run(_ a: JSONValue) async throws -> AdapterOutput {
        let resolved = try resolveAction(a)
        let options = try executionOptions(a)
        switch try await perform(resolved, currentState: nil, options: options) {
        case .denied(let output):
            return output
        case .completed(let result):
            var out: [String: JSONValue] = [
                "status": .string("completed"),
                "action": .string("run"),
                "id": .string(resolved.id.rawValue),
                "title": .string(CoreLocalization.text(resolved.titleKey)),
                "message": .string(result.feedbackMessage),
            ]
            if resolved.isToggle, result.state.known { out["isOn"] = .bool(result.state.enabled) }
            return AdapterOutput(output: .object(out), targets: [TargetRef(kind: "system-action", identifier: resolved.id.rawValue)])
        }
    }

    /// Idempotent target state. Probes first, returns `unchanged` when already correct, and
    /// refuses to flip a state it cannot read.
    private func set(_ a: JSONValue) async throws -> AdapterOutput {
        let resolved = try resolveAction(a)
        guard resolved.isToggle else {
            throw ToolError(.invalidArguments, CoreLocalization.format("该系统动作不支持目标设值：%@", CoreLocalization.text(resolved.titleKey)))
        }
        guard let desired = a["desired"]?.boolValue else {
            throw ToolError(.invalidArguments, CoreLocalization.format("缺少参数 %@", "desired"))
        }
        let state = await config.systemActionsRuntime.probeStates([resolved.id])[resolved.id]
        guard let state, state.known, state.available else {
            throw ToolError(.unavailable, CoreLocalization.text("无法确定当前状态，已拒绝设值以避免误翻转"))
        }
        let title = CoreLocalization.text(resolved.titleKey)
        guard state.enabled != desired else {
            return AdapterOutput(
                output: .object([
                    "status": .string("unchanged"),
                    "action": .string("set"),
                    "id": .string(resolved.id.rawValue),
                    "title": .string(title),
                    "isOn": .bool(state.enabled),
                ]),
                targets: [TargetRef(kind: "system-action", identifier: resolved.id.rawValue)]
            )
        }
        let options = try executionOptions(a)
        switch try await perform(resolved, currentState: state, options: options) {
        case .denied(let output):
            return output
        case .completed(let result):
            return AdapterOutput(
                output: .object([
                    "status": .string("completed"),
                    "action": .string("set"),
                    "id": .string(resolved.id.rawValue),
                    "title": .string(title),
                    "before": .bool(state.enabled),
                    "isOn": .bool(result.state.known ? result.state.enabled : desired),
                    "message": .string(result.feedbackMessage),
                ]),
                targets: [TargetRef(kind: "system-action", identifier: resolved.id.rawValue)]
            )
        }
    }

    private enum PerformOutcome {
        case completed(SystemActionExecutionResult)
        case denied(AdapterOutput)
    }

    private func perform(
        _ resolved: SystemAction,
        currentState: SystemActionState?,
        options: SystemActionExecutionOptions
    ) async throws -> PerformOutcome {
        let title = CoreLocalization.text(resolved.titleKey)
        let frontPID = await config.systemActionsRuntime.frontmostExternalPID()
        let probed: SystemActionState?
        if let currentState {
            probed = currentState
        } else {
            probed = await config.systemActionsRuntime.probeStates([resolved.id])[resolved.id]
        }
        do {
            let result = try await config.systemActionsRuntime.executeAction(
                resolved.id,
                probed,
                frontPID,
                title,
                options
            )
            return .completed(result)
        } catch let error as SystemActionError where error.code == .permissionDenied {
            let permission = DesktopActionPolicy.permission(for: resolved.id)
            var output = AdapterOutput(route: .missingPermission(permission), url: nil)
            output.output = DesktopPermissionReceipt.denied(permission, reason: error.message)
            return .denied(output)
        } catch {
            throw ToolError(.adapterFailure, error.localizedDescription)
        }
    }

    private func listSettings(_ a: JSONValue) throws -> AdapterOutput {
        let query = ((try Args.string(a["query"], "query", required: false)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = Args.int(a["limit"], default: 54, max: 54)
        let enabled = config.enabledSystemSettings()
        let panes = SystemSettingCatalog.all.filter { pane in
            guard enabled.contains(pane.id) else { return false }
            guard !query.isEmpty else { return true }
            let title = CoreLocalization.text(pane.titleKey)
            return title.localizedStandardContains(query)
                || pane.englishTitle.localizedStandardContains(query)
                || pane.id.rawValue.localizedStandardContains(query)
                || pane.defaultSearchAliases.contains { $0.localizedStandardContains(query) }
                || PinyinMatcher.matches(query, in: title)
        }
        let rows: [JSONValue] = panes.prefix(limit).map { pane in
            [
                "id": .string(pane.id.rawValue),
                "title": .string(CoreLocalization.text(pane.titleKey)),
                "englishTitle": .string(pane.englishTitle),
                "group": .string(pane.group.rawValue),
                "url": .string(pane.preferenceURLStrings.first ?? ""),
            ]
        }
        return AdapterOutput(
            output: .object([
                "status": .string("completed"),
                "action": .string("listSettings"),
                "total": .number(Double(SystemSettingCatalog.all.count)),
                "items": .array(rows),
            ]),
            targets: panes.prefix(limit).map { TargetRef(kind: "system-setting", identifier: $0.id.rawValue) }
        )
    }

    private func openSetting(_ a: JSONValue) async throws -> AdapterOutput {
        let pane = try resolvePane(a)
        let opened = await config.systemActionsRuntime.openSystemSetting(pane.id)
        var output = AdapterOutput(
            route: opened ? .opened : .failed(CoreLocalization.text("无法打开目标界面")),
            url: nil
        )
        output.output = .object([
            "status": .string(opened ? "opened" : "failed"),
            "action": .string("openSetting"),
            "panelID": .string(pane.id.rawValue),
            "title": .string(CoreLocalization.text(pane.titleKey)),
            "opened": .bool(opened),
        ])
        output.targets = opened ? [TargetRef(kind: "system-setting", identifier: pane.id.rawValue)] : []
        return output
    }

    private func nowPlaying() async throws -> AdapterOutput {
        let snapshot = await config.systemActionsRuntime.probeNowPlaying()
        guard let snapshot else {
            return AdapterOutput(output: .object([
                "status": .string("notFound"),
                "action": .string("nowPlaying"),
                "reason": .string(CoreLocalization.text("当前没有正在播放的媒体")),
            ]))
        }
        var obj: [String: JSONValue] = [
            "status": .string("completed"),
            "action": .string("nowPlaying"),
            "title": .string(snapshot.title),
            "appName": .string(snapshot.appName),
            "isPlaying": .bool(snapshot.isPlaying),
        ]
        if let artist = snapshot.artist { obj["artist"] = .string(artist) }
        if let album = snapshot.album { obj["album"] = .string(album) }
        if let bundleID = snapshot.bundleIdentifier { obj["bundleIdentifier"] = .string(bundleID) }
        return AdapterOutput(output: .object(obj), targets: [TargetRef(kind: "now-playing", identifier: snapshot.appName)])
    }
}
