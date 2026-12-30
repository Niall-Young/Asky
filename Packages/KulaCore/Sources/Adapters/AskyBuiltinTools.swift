import AppKit
import Contracts
import DirectActions
import Foundation
import LocalStore
import ToolService

/// Injectable runtime for macOS system actions and System Settings panes.
/// Production defaults to `.live`; tests inject isolated fakes so no real system state changes.
public struct SystemActionsRuntime: Sendable {
    public var probeStates: @Sendable ([SystemActionID]) async -> [SystemActionID: SystemActionState]
    public var executeAction: @Sendable (
        SystemActionID,
        SystemActionState?,
        pid_t?,
        String?,
        SystemActionExecutionOptions
    ) async throws -> SystemActionExecutionResult
    public var frontmostExternalPID: @Sendable () async -> pid_t?
    public var openSystemSetting: @Sendable (SystemSettingID) async -> Bool
    public var probeNowPlaying: @Sendable () async -> NowPlayingSnapshot?

    public init(
        probeStates: @escaping @Sendable ([SystemActionID]) async -> [SystemActionID: SystemActionState],
        executeAction: @escaping @Sendable (
            SystemActionID,
            SystemActionState?,
            pid_t?,
            String?,
            SystemActionExecutionOptions
        ) async throws -> SystemActionExecutionResult,
        frontmostExternalPID: @escaping @Sendable () async -> pid_t? = { nil },
        openSystemSetting: @escaping @Sendable (SystemSettingID) async -> Bool = { _ in false },
        probeNowPlaying: @escaping @Sendable () async -> NowPlayingSnapshot? = { nil }
    ) {
        self.probeStates = probeStates
        self.executeAction = executeAction
        self.frontmostExternalPID = frontmostExternalPID
        self.openSystemSetting = openSystemSetting
        self.probeNowPlaying = probeNowPlaying
    }

    public static let live = SystemActionsRuntime(
        probeStates: { ids in await ToolService.probeSystemActionStates(for: ids) },
        executeAction: { id, currentState, frontPID, title, options in
            try await ToolService.executeSystemAction(
                id,
                currentState: currentState,
                frontApplicationPID: frontPID,
                localizedTitle: title,
                options: options
            )
        },
        frontmostExternalPID: { await MainActor.run { ToolService.frontmostExternalApplicationPID() } },
        openSystemSetting: { id in await MainActor.run { ToolService.openSystemSetting(id) } },
        probeNowPlaying: { await ToolService.probeNowPlaying() }
    )
}

/// Host-supplied closures allowing `Adapters` to query and act on Asky's built-in modules
/// without coupling `KulaCore` to `App`-layer settings models.
public struct AskyBuiltinToolsConfig: Sendable {
    public var store: LocalStore
    public var exchange: ExchangeRateService?
    public var quicklinks: @Sendable () -> [Quicklink]
    public var windowRooms: @Sendable () -> [WindowRoom]
    public var windowTilingOptions: @Sendable () -> WindowTilingOptions
    public var enabledSystemActions: @Sendable () -> Set<SystemActionID>
    /// The user's real System Actions preferences. The AI path builds its plan from this snapshot
    /// exactly like the Launcher, so it can never fall back to a wider default scope.
    public var systemActionPreferences: @Sendable () -> SystemActionPreferencesSnapshot
    public var enabledSystemSettings: @Sendable () -> Set<SystemSettingID>
    /// Runtime backend for system actions, settings panes and now-playing probes.
    public var systemActionsRuntime: SystemActionsRuntime
    /// Controlled read/write bridge for Asky's own whitelisted preferences.
    public var preferences: (any AskyPreferencesBridge)?
    /// Reserved batch B / C bridges. Absent bridges keep their domains undiscoverable.
    public var desktopBridges: DesktopBridges
    public var snippetFormats: @Sendable () -> [String: String]
    public var settingsSnapshot: @Sendable () -> JSONValue
    public var onScriptsChanged: (@Sendable () -> Void)?
    public var onSnippetsChanged: (@Sendable () -> Void)?
    public var onNotepadChanged: (@Sendable () -> Void)?
    public var saveQuicklink: (@Sendable (Quicklink) throws -> Void)?
    public var deleteQuicklink: (@Sendable (UUID) throws -> Bool)?
    public var saveWindowRoom: (@Sendable (WindowRoom) throws -> Void)?
    public var searchApps: (@Sendable (String, Int) async -> [JSONValue])?
    public var enableFeature: (@MainActor @Sendable (AskyFeature) throws -> Void)?
    public var openRoute: (@Sendable (String) async throws -> OpenRouteOutcome)?
    public var openChat: (@Sendable (String?, String?, Bool) async throws -> JSONValue)?
    public var runtimeStatus: (@Sendable () async -> JSONValue)?
    public var pluginsCatalog: (@Sendable () async -> JSONValue)?

    public init(
        store: LocalStore,
        exchange: ExchangeRateService? = nil,
        quicklinks: @escaping @Sendable () -> [Quicklink] = { [] },
        windowRooms: @escaping @Sendable () -> [WindowRoom] = { [] },
        windowTilingOptions: @escaping @Sendable () -> WindowTilingOptions = { .init() },
        enabledSystemActions: @escaping @Sendable () -> Set<SystemActionID> = { Set(SystemActionID.allCases) },
        systemActionPreferences: @escaping @Sendable () -> SystemActionPreferencesSnapshot = { .init() },
        enabledSystemSettings: @escaping @Sendable () -> Set<SystemSettingID> = { Set(SystemSettingID.allCases) },
        systemActionsRuntime: SystemActionsRuntime = .live,
        preferences: (any AskyPreferencesBridge)? = nil,
        desktopBridges: DesktopBridges = .none,
        snippetFormats: @escaping @Sendable () -> [String: String] = {
            ["date": "yyyy-MM-dd", "time": "HH:mm", "datetime": "yyyy-MM-dd HH:mm"]
        },
        settingsSnapshot: @escaping @Sendable () -> JSONValue = { .object([:]) },
        onScriptsChanged: (@Sendable () -> Void)? = nil,
        onSnippetsChanged: (@Sendable () -> Void)? = nil,
        onNotepadChanged: (@Sendable () -> Void)? = nil,
        saveQuicklink: (@Sendable (Quicklink) throws -> Void)? = nil,
        deleteQuicklink: (@Sendable (UUID) throws -> Bool)? = nil,
        saveWindowRoom: (@Sendable (WindowRoom) throws -> Void)? = nil,
        searchApps: (@Sendable (String, Int) async -> [JSONValue])? = nil,
        enableFeature: (@MainActor @Sendable (AskyFeature) throws -> Void)? = nil,
        openRoute: (@Sendable (String) async throws -> OpenRouteOutcome)? = nil,
        openChat: (@Sendable (String?, String?, Bool) async throws -> JSONValue)? = nil,
        runtimeStatus: (@Sendable () async -> JSONValue)? = nil,
        pluginsCatalog: (@Sendable () async -> JSONValue)? = nil
    ) {
        self.store = store
        self.exchange = exchange
        self.quicklinks = quicklinks
        self.windowRooms = windowRooms
        self.windowTilingOptions = windowTilingOptions
        self.enabledSystemActions = enabledSystemActions
        self.systemActionPreferences = systemActionPreferences
        self.enabledSystemSettings = enabledSystemSettings
        self.systemActionsRuntime = systemActionsRuntime
        self.preferences = preferences
        self.desktopBridges = desktopBridges
        self.snippetFormats = snippetFormats
        self.settingsSnapshot = settingsSnapshot
        self.onScriptsChanged = onScriptsChanged
        self.onSnippetsChanged = onSnippetsChanged
        self.onNotepadChanged = onNotepadChanged
        self.saveQuicklink = saveQuicklink
        self.deleteQuicklink = deleteQuicklink
        self.saveWindowRoom = saveWindowRoom
        self.searchApps = searchApps
        self.enableFeature = enableFeature
        self.openRoute = openRoute
        self.openChat = openChat
        self.runtimeStatus = runtimeStatus
        self.pluginsCatalog = pluginsCatalog
    }
}

// MARK: - Snippets Tools

public struct SnippetsSearchTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "snippets_search",
            summary: CoreLocalization.text("搜索或读取用户的文本片段模板与展开内容"),
            inputSchema: Args.schema(["query": Args.stringProp, "limit": Args.intProp], required: []),
            source: .snippets,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let query = (try Args.string(a["query"], "query", required: false)) ?? ""
        let limit = Args.int(a["limit"], default: 30, max: 100)
        let snippetStore = SnippetStore(config.store)
        let all = snippetStore.all()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched: [Snippet]
        if q.isEmpty {
            matched = Array(all.prefix(limit))
        } else {
            let terms = q.split(whereSeparator: \.isWhitespace).map(String.init)
            matched = Array(all.filter { item in
                terms.allSatisfy { term in
                    item.name.localizedStandardContains(term)
                        || item.keyword.localizedStandardContains(term)
                        || item.content.localizedStandardContains(term)
                        || PinyinMatcher.matches(term, in: item.name)
                        || PinyinMatcher.matches(term, in: item.keyword)
                }
            }.prefix(limit))
        }
        let formats = config.snippetFormats()
        let rows: [JSONValue] = matched.map { item in
            let rendered = SnippetRenderer.render(
                item,
                allSnippets: all,
                context: SnippetRenderContext(formats: formats)
            )
            var obj: [String: JSONValue] = [
                "id": .string(item.id),
                "name": .string(item.name),
                "keyword": .string(item.normalizedKeyword),
                "enabled": .bool(item.enabled),
                "content": .string(item.content),
                "expandedText": .string(rendered.text),
            ]
            if !rendered.missingArguments.isEmpty {
                obj["missingArguments"] = .array(rendered.missingArguments.map { .string($0.name) })
            }
            return .object(obj)
        }
        let targets = matched.map { TargetRef(kind: "snippet", identifier: $0.id) }
        return AdapterOutput(output: .array(rows), targets: targets)
    }
}

public struct SnippetsCreateTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "snippets_create",
            summary: CoreLocalization.text("新建文本片段模板（支持占位符与可选展开别名）"),
            inputSchema: Args.schema([
                "name": Args.stringProp,
                "content": Args.stringProp,
                "keyword": Args.stringProp,
            ], required: ["name", "content"]),
            source: .snippets,
            effect: .write,
            writeKind: .create,
            confirmation: .createDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let name = try Args.requiredString(a, "name")
        let content = try Args.requiredString(a, "content")
        let keyword = (try Args.string(a["keyword"], "keyword", required: false)) ?? ""
        var changes = [String(content.prefix(120))]
        if !keyword.isEmpty {
            changes.append(CoreLocalization.format("展开别名：%@", keyword))
        }
        return ConfirmationPreview(target: name, changes: changes)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let name = try Args.requiredString(a, "name")
        let content = try Args.requiredString(a, "content")
        let keyword = (try Args.string(a["keyword"], "keyword", required: false)) ?? ""
        let snippetStore = SnippetStore(config.store)
        if !keyword.isEmpty,
           snippetStore.all().contains(where: { $0.normalizedKeyword.caseInsensitiveCompare(keyword) == .orderedSame }) {
            throw ToolError(.conflict, CoreLocalization.format("展开别名已被其他文本片段占用：%@", keyword))
        }
        let item = Snippet(name: name, content: content, keyword: keyword, enabled: true)
        snippetStore.upsert(item)
        config.onSnippetsChanged?()
        return AdapterOutput(
            output: [
                "id": .string(item.id),
                "name": .string(item.name),
                "keyword": .string(item.normalizedKeyword),
                "content": .string(item.content),
            ],
            targets: [TargetRef(kind: "snippet", identifier: item.id)]
        )
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let id = output?.targets.first?.identifier,
              let saved = SnippetStore(config.store).snippet(id: id) else { return nil }
        return [
            "id": .string(saved.id),
            "name": .string(saved.name),
            "keyword": .string(saved.normalizedKeyword),
            "content": .string(saved.content),
        ]
    }
}

public struct SnippetsUpdateTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "snippets_update",
            summary: CoreLocalization.text("修改已有文本片段的名称、正文或别名"),
            inputSchema: Args.schema([
                "id": Args.stringProp,
                "name": Args.stringProp,
                "content": Args.stringProp,
                "keyword": Args.stringProp,
            ], required: ["id"]),
            source: .snippets,
            effect: .write,
            writeKind: .modify,
            confirmation: .createDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let id = try Args.requiredString(a, "id")
        guard let existing = SnippetStore(config.store).snippet(id: id) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的文本片段"))
        }
        var changes: [String] = []
        if let name = try Args.string(a["name"], "name", required: false) {
            changes.append(CoreLocalization.format("名称：%@", name))
        }
        if let keyword = a["keyword"]?.stringValue {
            changes.append(CoreLocalization.format("展开别名：%@", keyword))
        }
        if let content = try Args.string(a["content"], "content", required: false) {
            changes.append(String(content.prefix(120)))
        }
        return ConfirmationPreview(target: existing.name, changes: changes)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let id = try Args.requiredString(a, "id")
        let snippetStore = SnippetStore(config.store)
        guard var item = snippetStore.snippet(id: id) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的文本片段"))
        }
        let beforeContent = item.content
        if let name = try Args.string(a["name"], "name", required: false) {
            item.name = name
        }
        if let content = try Args.string(a["content"], "content", required: false) {
            item.content = content
        }
        if let rawKeyword = a["keyword"]?.stringValue {
            let trimmed = rawKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               snippetStore.all().contains(where: { $0.id != id && $0.normalizedKeyword.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                throw ToolError(.conflict, CoreLocalization.format("展开别名已被其他文本片段占用：%@", trimmed))
            }
            item.keyword = trimmed
        }
        snippetStore.upsert(item)
        config.onSnippetsChanged?()
        return AdapterOutput(
            output: [
                "id": .string(item.id),
                "name": .string(item.name),
                "keyword": .string(item.normalizedKeyword),
                "enabled": .bool(item.enabled),
                "content": .string(item.content),
                "before": .string(beforeContent),
                "after": .string(item.content),
            ],
            targets: [TargetRef(kind: "snippet", identifier: item.id)]
        )
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let id = output?.targets.first?.identifier,
              let saved = SnippetStore(config.store).snippet(id: id) else { return nil }
        var result: [String: JSONValue] = [
            "id": .string(saved.id),
            "name": .string(saved.name),
            "keyword": .string(saved.normalizedKeyword),
            "enabled": .bool(saved.enabled),
            "content": .string(saved.content),
            "after": .string(saved.content),
        ]
        if let before = output?.output["before"] {
            result["before"] = before
        }
        return .object(result)
    }
}

public struct SnippetsDeleteTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "snippets_delete",
            summary: CoreLocalization.text("删除指定的文本片段"),
            inputSchema: Args.schema(["id": Args.stringProp], required: ["id"]),
            source: .snippets,
            effect: .write,
            writeKind: .delete,
            confirmation: .always,
            externallyExposable: true
        )
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let id = try Args.requiredString(a, "id")
        guard let existing = SnippetStore(config.store).snippet(id: id) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的文本片段"))
        }
        return ConfirmationPreview(target: existing.name, changes: [String(existing.previewLine.prefix(120))])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let id = try Args.requiredString(a, "id")
        let snippetStore = SnippetStore(config.store)
        guard let existing = snippetStore.snippet(id: id) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的文本片段"))
        }
        snippetStore.delete(id: id)
        config.onSnippetsChanged?()
        return AdapterOutput(
            output: ["deleted": true, "id": .string(id), "name": .string(existing.name)],
            targets: [TargetRef(kind: "snippet", identifier: id)]
        )
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let id = output?.targets.first?.identifier,
              SnippetStore(config.store).snippet(id: id) == nil else { return nil }
        return ["deleted": true]
    }
}

// MARK: - Clipboard History Tools

public struct ClipboardSearchTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "clipboard_search",
            summary: CoreLocalization.text("搜索本机剪贴板历史（支持按文本、链接、邮箱、图片 OCR 或文件筛选）"),
            inputSchema: Args.schema([
                "query": Args.stringProp,
                "scope": ["type": "string", "enum": ["all", "text", "link", "email", "image", "file", "video"]],
                "limit": Args.intProp,
            ], required: []),
            source: .clipboard,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let query = (try Args.string(a["query"], "query", required: false)) ?? ""
        let rawScope = (try Args.string(a["scope"], "scope", required: false)) ?? "all"
        let scope = ClipboardAccess.SearchScope(rawValue: rawScope) ?? .all
        let limit = Args.int(a["limit"], default: 20, max: 60)
        let clipboardStore = ClipboardStore(config.store)
        let items = ClipboardAccess.search(in: clipboardStore, query: query, scope: scope, limit: limit)
        let payload: [JSONValue] = items.map { item in
            var obj: [String: JSONValue] = [
                "id": .string(item.id),
                "kind": .string(item.kind.rawValue),
                "pinned": .bool(item.pinned),
                "createdAt": .string(Args.iso(item.createdAt)),
            ]
            if let text = item.text, !text.isEmpty {
                obj["text"] = .string(String(text.prefix(4_000)))
            }
            if let ocr = item.ocrText, !ocr.isEmpty {
                obj["ocrText"] = .string(String(ocr.prefix(2_000)))
            }
            if !item.filePaths.isEmpty {
                obj["filePaths"] = .array(item.filePaths.map { .string($0) })
            }
            if let sourceApp = item.sourceApp, !sourceApp.isEmpty {
                obj["sourceApp"] = .string(sourceApp)
            }
            return .object(obj)
        }
        let targets = items.map { TargetRef(kind: "clipboard", identifier: $0.id) }
        return AdapterOutput(output: .array(payload), targets: targets)
    }
}

public struct ClipboardCopyTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "clipboard_copy",
            summary: CoreLocalization.text("将指定文本或剪贴板历史条目复制到系统剪贴板"),
            inputSchema: Args.schema(["text": Args.stringProp, "itemID": Args.stringProp], required: []),
            source: .clipboard,
            effect: .write,
            writeKind: .create,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        if let itemID = try Args.string(a["itemID"], "itemID", required: false) {
            guard let item = ClipboardStore(config.store).item(id: itemID) else {
                throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的剪贴板记录"))
            }
            let summary = item.text.map { String($0.prefix(120)) } ?? item.filePaths.joined(separator: ", ")
            return ConfirmationPreview(target: CoreLocalization.text("系统剪贴板"), changes: [summary])
        }
        let text = try Args.requiredString(a, "text")
        return ConfirmationPreview(target: CoreLocalization.text("系统剪贴板"), changes: [String(text.prefix(120))])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        if let itemID = try Args.string(a["itemID"], "itemID", required: false) {
            guard let item = ClipboardStore(config.store).item(id: itemID) else {
                throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的剪贴板记录"))
            }
            let copied = await MainActor.run { ClipboardAccess.copy(item) }
            guard copied else {
                throw ToolError(.adapterFailure, CoreLocalization.text("复制到系统剪贴板失败"))
            }
            return AdapterOutput(
                output: [
                    "copied": true,
                    "itemID": .string(item.id),
                    "preview": .string(String((item.text ?? item.filePaths.first ?? "").prefix(200))),
                ],
                targets: [TargetRef(kind: "clipboard", identifier: item.id)]
            )
        }
        let text = try Args.requiredString(a, "text")
        let copied = await MainActor.run { ClipboardAccess.copyText(text) }
        guard copied else {
            throw ToolError(.adapterFailure, CoreLocalization.text("复制到系统剪贴板失败"))
        }
        return AdapterOutput(
            output: ["copied": true, "text": .string(text)],
            targets: [TargetRef(kind: "clipboard-text", identifier: String(text.prefix(80)))]
        )
    }
}

// MARK: - Quicklinks Tools

public struct QuicklinksListTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "quicklinks_list",
            summary: CoreLocalization.text("列出或搜索已配置的快速链接（Quicklinks）"),
            inputSchema: Args.schema(["query": Args.stringProp, "limit": Args.intProp], required: []),
            source: .quicklinks,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let query = (try Args.string(a["query"], "query", required: false)) ?? ""
        let limit = Args.int(a["limit"], default: 30, max: 100)
        let all = config.quicklinks()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched: [Quicklink]
        if q.isEmpty {
            matched = Array(all.prefix(limit))
        } else {
            matched = Array(all.filter { item in
                item.name.localizedStandardContains(q)
                    || (item.normalizedKeyword?.localizedStandardContains(q) == true)
                    || item.template.localizedStandardContains(q)
                    || PinyinMatcher.matches(q, in: item.name)
            }.prefix(limit))
        }
        let rows: [JSONValue] = matched.map { item in
            var obj: [String: JSONValue] = [
                "id": .string(item.id.uuidString),
                "name": .string(item.name),
                "template": .string(item.template),
                "supportsQuery": .bool(item.supportsQuery),
            ]
            if let kw = item.normalizedKeyword {
                obj["keyword"] = .string(kw)
            }
            if let kind = item.targetKind {
                obj["targetKind"] = .string(kind.rawValue)
            }
            return .object(obj)
        }
        return AdapterOutput(
            output: .array(rows),
            targets: matched.map { TargetRef(kind: "quicklink", identifier: $0.id.uuidString) }
        )
    }
}

public struct QuicklinksOpenTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig
    private let opener: @MainActor @Sendable (URL, String?) -> Bool

    public init(
        _ config: AskyBuiltinToolsConfig,
        opener: @escaping @MainActor @Sendable (URL, String?) -> Bool = { url, appPath in
            if let appPath, !appPath.isEmpty {
                let appURL = URL(fileURLWithPath: appPath)
                NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
                return true
            }
            return ToolService.openLauncherURL(url)
        }
    ) {
        self.config = config
        self.opener = opener
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "quicklinks_open",
            summary: CoreLocalization.text("执行并打开指定的快速链接（可传入查询参数）"),
            inputSchema: Args.schema([
                "id": Args.stringProp,
                "name": Args.stringProp,
                "query": Args.stringProp,
            ], required: []),
            source: .quicklinks,
            effect: .write,
            writeKind: .create,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func resolveQuicklink(_ a: JSONValue) async throws -> (Quicklink, QuicklinkResolution) {
        let id = try Args.string(a["id"], "id", required: false)
        let name = try Args.string(a["name"], "name", required: false)
        let query = (try Args.string(a["query"], "query", required: false)) ?? ""
        let all = config.quicklinks()
        let item: Quicklink?
        if let id {
            item = all.first { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }
        } else if let name {
            item = all.first {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
                    || $0.normalizedKeyword?.caseInsensitiveCompare(name) == .orderedSame
            } ?? all.first {
                $0.name.localizedStandardContains(name) || PinyinMatcher.matches(name, in: $0.name)
            }
        } else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请提供快速链接的 id 或名称"))
        }
        guard let item else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到匹配的快速链接"))
        }
        let clipboard = item.usesClipboard ? await MainActor.run { ClipboardAccess.currentPlainText() } : ""
        switch item.resolve(with: QuicklinkContext(query: query, clipboard: clipboard)) {
        case .success(let resolution):
            return (item, resolution)
        case .failure:
            throw ToolError(.invalidArguments, CoreLocalization.text("快速链接模板解析失败，请检查查询参数"))
        }
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let (item, resolution) = try await resolveQuicklink(a)
        return ConfirmationPreview(target: item.name, changes: [resolution.displayTarget])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let (item, resolution) = try await resolveQuicklink(a)
        let opened = await MainActor.run { opener(resolution.url, item.normalizedApplicationPath) }
        guard opened else {
            throw ToolError(.adapterFailure, CoreLocalization.text("无法打开该快速链接"))
        }
        return AdapterOutput(
            output: [
                "id": .string(item.id.uuidString),
                "name": .string(item.name),
                "target": .string(resolution.displayTarget),
            ],
            targets: [TargetRef(kind: "quicklink", identifier: item.id.uuidString)]
        )
    }
}

// MARK: - Window Management Tools

public struct WindowListTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "window_list",
            summary: CoreLocalization.text("列出当前打开的应用窗口、已保存的多窗口场景（Rooms）及可用分屏命令"),
            inputSchema: Args.schema(["query": Args.stringProp], required: []),
            source: .windowManagement,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let query = ((try Args.string(a["query"], "query", required: false)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var windowsPayload: [JSONValue] = []
        var accessibilityGranted = true
        do {
            let snapshot = try await ToolService.launcherWindows()
            let entries = snapshot.entries.filter { entry in
                query.isEmpty
                    || entry.title.localizedStandardContains(query)
                    || entry.application.localizedStandardContains(query)
                    || PinyinMatcher.matches(query, in: entry.title)
                    || PinyinMatcher.matches(query, in: entry.application)
            }
            windowsPayload = entries.prefix(40).map { entry in
                [
                    "id": .string(entry.id),
                    "title": .string(entry.title),
                    "application": .string(entry.application),
                    "isMinimized": .bool(entry.isMinimized),
                ]
            }
        } catch WindowSearchError.accessibility {
            accessibilityGranted = false
        } catch {
            windowsPayload = []
        }

        let rooms = config.windowRooms().filter { room in
            query.isEmpty || room.name.localizedStandardContains(query) || PinyinMatcher.matches(query, in: room.name)
        }
        let roomsPayload: [JSONValue] = rooms.map { room in
            [
                "id": .string(room.id.uuidString),
                "name": .string(room.name),
                "windowCount": .number(Double(room.items.count)),
                "apps": .array(Array(Set(room.items.map(\.applicationName))).sorted().map { .string($0) }),
            ]
        }
        let commandsPayload: [JSONValue] = WindowTilingCommandID.allCases.map { id in
            let cmd = WindowTilingCatalog.command(id)
            return [
                "id": .string(id.rawValue),
                "title": .string(CoreLocalization.text(cmd.titleKey)),
            ]
        }
        return AdapterOutput(output: [
            "accessibilityAuthorized": .bool(accessibilityGranted),
            "windows": .array(windowsPayload),
            "rooms": .array(roomsPayload),
            "tilingCommands": .array(commandsPayload),
        ])
    }
}

public struct WindowTileTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "window_tile",
            summary: CoreLocalization.text("对前台窗口或指定应用窗口执行分屏布局操作（如左半屏、右半屏、最大化、居中）"),
            inputSchema: Args.schema([
                "command": Args.stringProp,
                "windowID": Args.stringProp,
                "appName": Args.stringProp,
            ], required: ["command"]),
            source: .windowManagement,
            effect: .write,
            writeKind: .modify,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func resolveCommand(_ raw: String) throws -> WindowTilingCommand {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let cmd = WindowTilingCatalog.command(rawValue: normalized) { return cmd }
        if let match = WindowTilingCommandID.allCases.map(WindowTilingCatalog.command).first(where: {
            CoreLocalization.text($0.titleKey).caseInsensitiveCompare(raw) == .orderedSame
                || $0.englishTitle.caseInsensitiveCompare(raw) == .orderedSame
        }) {
            return match
        }
        throw ToolError(.invalidArguments, CoreLocalization.format("未知的窗口分屏命令：%@", raw))
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let cmd = try resolveCommand(try Args.requiredString(a, "command"))
        let appName = try Args.string(a["appName"], "appName", required: false)
        let windowID = try Args.string(a["windowID"], "windowID", required: false)
        let target = appName ?? windowID ?? CoreLocalization.text("当前前台窗口")
        return ConfirmationPreview(target: target, changes: [CoreLocalization.text(cmd.titleKey)])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let cmd = try resolveCommand(try Args.requiredString(a, "command"))
        let windowID = try Args.string(a["windowID"], "windowID", required: false)
        let appName = try Args.string(a["appName"], "appName", required: false)
        let options = config.windowTilingOptions()
        do {
            if let windowID {
                let snapshot = try await ToolService.launcherWindows()
                try await ToolService.applyWindowTilingCommand(cmd.id, options: options, forWindowID: windowID, in: snapshot)
                return AdapterOutput(
                    output: ["command": .string(cmd.id.rawValue), "title": .string(CoreLocalization.text(cmd.titleKey)), "windowID": .string(windowID)],
                    targets: [TargetRef(kind: "window", identifier: windowID)]
                )
            } else if let appName {
                let snapshot = try await ToolService.launcherWindows()
                guard let entry = snapshot.entries.first(where: {
                    $0.application.localizedStandardContains(appName)
                        || $0.title.localizedStandardContains(appName)
                        || PinyinMatcher.matches(appName, in: $0.application)
                }) else {
                    throw ToolError(.targetNotFound, CoreLocalization.format("未找到匹配的应用窗口：%@", appName))
                }
                try await ToolService.applyWindowTilingCommand(cmd.id, options: options, forWindowID: entry.id, in: snapshot)
                return AdapterOutput(
                    output: [
                        "command": .string(cmd.id.rawValue),
                        "title": .string(CoreLocalization.text(cmd.titleKey)),
                        "application": .string(entry.application),
                        "windowTitle": .string(entry.title),
                    ],
                    targets: [TargetRef(kind: "window", identifier: entry.id)]
                )
            } else {
                try await ToolService.applyWindowTilingCommandToFrontmost(cmd.id, options: options)
                return AdapterOutput(
                    output: ["command": .string(cmd.id.rawValue), "title": .string(CoreLocalization.text(cmd.titleKey))],
                    targets: [TargetRef(kind: "window-command", identifier: cmd.id.rawValue)]
                )
            }
        } catch let error as ToolError {
            throw error
        } catch WindowSearchError.accessibility {
            throw ToolError(.permissionDenied, CoreLocalization.text("窗口操作需要辅助功能权限，请在系统设置中允许 Asky"))
        } catch {
            throw ToolError(.adapterFailure, CoreLocalization.text("窗口分屏执行失败，目标窗口可能已关闭或不支持调整"))
        }
    }
}

public struct WindowRestoreRoomTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "window_restore_room",
            summary: CoreLocalization.text("一键恢复已保存的多窗口场景（Window Room）"),
            inputSchema: Args.schema(["id": Args.stringProp, "name": Args.stringProp], required: []),
            source: .windowManagement,
            effect: .write,
            writeKind: .modify,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func resolveRoom(_ a: JSONValue) throws -> WindowRoom {
        let id = try Args.string(a["id"], "id", required: false)
        let name = try Args.string(a["name"], "name", required: false)
        let rooms = config.windowRooms()
        if let id, let room = rooms.first(where: { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }) {
            return room
        }
        if let name {
            if let exact = rooms.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                return exact
            }
            if let matched = rooms.first(where: { $0.name.localizedStandardContains(name) || PinyinMatcher.matches(name, in: $0.name) }) {
                return matched
            }
        }
        if id == nil && name == nil {
            throw ToolError(.invalidArguments, CoreLocalization.text("请提供多窗口场景的 id 或名称"))
        }
        throw ToolError(.targetNotFound, CoreLocalization.text("未找到匹配的多窗口场景"))
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let room = try resolveRoom(a)
        let apps = Array(Set(room.items.map(\.applicationName))).sorted().joined(separator: "、")
        return ConfirmationPreview(target: room.name, changes: apps.isEmpty ? [] : [apps])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let room = try resolveRoom(a)
        let options = config.windowTilingOptions()
        do {
            _ = try await ToolService.restoreWindowRoom(room, options: options)
            return AdapterOutput(
                output: [
                    "id": .string(room.id.uuidString),
                    "name": .string(room.name),
                    "windowCount": .number(Double(room.items.count)),
                ],
                targets: [TargetRef(kind: "window-room", identifier: room.id.uuidString)]
            )
        } catch WindowSearchError.accessibility {
            throw ToolError(.permissionDenied, CoreLocalization.text("窗口操作需要辅助功能权限，请在系统设置中允许 Asky"))
        } catch {
            throw ToolError(.adapterFailure, CoreLocalization.text("恢复多窗口场景失败"))
        }
    }
}

// MARK: - System Actions Tools

public struct SystemActionsListTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "system_actions_list",
            summary: CoreLocalization.text("列出可用的 macOS 系统动作与当前开关状态"),
            inputSchema: Args.schema(["query": Args.stringProp, "probeStates": ["type": "boolean"]], required: []),
            source: .systemActions,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let query = ((try Args.string(a["query"], "query", required: false)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldProbe = a["probeStates"]?.boolValue ?? true
        let enabledIDs = config.enabledSystemActions()
        let candidates = SystemActionCatalog.all.filter { action in
            guard enabledIDs.contains(action.id) else { return false }
            if query.isEmpty { return true }
            let localizedTitle = CoreLocalization.text(action.titleKey)
            return localizedTitle.localizedStandardContains(query)
                || action.englishTitle.localizedStandardContains(query)
                || action.id.rawValue.localizedStandardContains(query)
                || action.defaultSearchAliases.contains(where: { $0.localizedStandardContains(query) })
                || PinyinMatcher.matches(query, in: localizedTitle)
        }
        let probeIDs = shouldProbe ? candidates.filter { !$0.isSlowProbe || !query.isEmpty }.map(\.id) : []
        let states = probeIDs.isEmpty ? [:] : await config.systemActionsRuntime.probeStates(probeIDs)
        let rows: [JSONValue] = candidates.map { action in
            var obj: [String: JSONValue] = [
                "id": .string(action.id.rawValue),
                "title": .string(CoreLocalization.text(action.titleKey)),
                "englishTitle": .string(action.englishTitle),
                "kind": .string(action.kind.rawValue),
                "needsConfirmation": .bool(action.needsConfirmation),
            ]
            if let state = states[action.id], state.known {
                obj["available"] = .bool(state.available)
                if action.isToggle {
                    obj["isOn"] = .bool(state.enabled)
                }
                if let detail = state.detail, !detail.isEmpty {
                    obj["detail"] = .string(detail)
                }
            }
            return .object(obj)
        }
        return AdapterOutput(
            output: .array(rows),
            targets: candidates.map { TargetRef(kind: "system-action", identifier: $0.id.rawValue) }
        )
    }
}

public struct SystemActionsRunTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig
    private let requiresConfirmationActionsOnly: Bool

    public init(_ config: AskyBuiltinToolsConfig, requiresConfirmationActionsOnly: Bool = false) {
        self.config = config
        self.requiresConfirmationActionsOnly = requiresConfirmationActionsOnly
    }

    public var definition: ToolDefinition {
        if requiresConfirmationActionsOnly {
            return ToolDefinition(
                name: "system_actions_confirm_run",
                summary: CoreLocalization.text("执行需要用户确认的 macOS 高影响系统动作（如重新启动、关机、注销）"),
                inputSchema: Args.schema(["id": Args.stringProp], required: ["id"]),
                source: .systemActions,
                effect: .write,
                writeKind: .delete,
                confirmation: .always,
                externallyExposable: true
            )
        }
        return ToolDefinition(
            name: "system_actions_toggle",
            summary: CoreLocalization.text("执行无需破坏性确认的 macOS 系统动作或开关（如切换深色模式、防休眠、夜览、静音麦克风等）"),
            inputSchema: Args.schema([
                "id": Args.stringProp,
                "volume": Args.intProp,
                "step": Args.intProp,
                "ejectScope": ["type": "string", "enum": .array(SystemActionEjectScope.allCases.map { .string($0.rawValue) })],
                "excludedBundleIDs": ["type": "array", "items": Args.stringProp],
            ], required: ["id"]),
            source: .systemActions,
            effect: .write,
            writeKind: .modify,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func resolveAction(_ a: JSONValue) throws -> SystemAction {
        let raw = try Args.requiredString(a, "id")
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matched = SystemActionCatalog.action(rawValue: normalized)
            ?? SystemActionCatalog.all.first {
                CoreLocalization.text($0.titleKey).caseInsensitiveCompare(raw) == .orderedSame
                    || $0.englishTitle.caseInsensitiveCompare(raw) == .orderedSame
            }
        guard let action = matched else {
            throw ToolError(.invalidArguments, CoreLocalization.format("未知的系统动作：%@", raw))
        }
        guard config.enabledSystemActions().contains(action.id) else {
            throw ToolError(.sourceDisabled, CoreLocalization.format("系统动作未启用：%@", CoreLocalization.text(action.titleKey)))
        }
        if action.needsConfirmation != requiresConfirmationActionsOnly {
            let expectedTool = action.needsConfirmation ? "system_actions_confirm_run" : "system_actions_toggle"
            throw ToolError(.invalidArguments, CoreLocalization.format("请改用工具 %@ 执行此系统动作", expectedTool))
        }
        return action
    }

    /// High-impact actions always need a one-by-one approval, whatever tool or route reached them.
    public func requiresFreshApproval(_ arguments: JSONValue) async throws -> Bool {
        guard let raw = arguments["id"]?.stringValue, let action = DesktopActionPolicy.resolveAction(raw) else { return false }
        return DesktopActionPolicy.requiresFreshApproval(action.id)
    }

    /// Builds the plan from the user's frozen preference snapshot. Caller arguments may only narrow it.
    private func executionOptions(_ a: JSONValue) throws -> SystemActionExecutionOptions {
        try Self.buildExecutionOptions(from: a, snapshot: config.systemActionPreferences())
    }

    static func buildExecutionOptions(
        from a: JSONValue,
        snapshot: SystemActionPreferencesSnapshot
    ) throws -> SystemActionExecutionOptions {
        let volumePercent: Int?
        if let rawVol = a["volume"], rawVol != .null {
            guard let clamped = rawVol.clampedInt(in: 0...100, rounding: .toNearestOrAwayFromZero) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "volume"))
            }
            volumePercent = clamped
        } else {
            volumePercent = nil
        }

        let requestedStep: Int?
        if let rawStep = a["step"], rawStep != .null {
            guard let clamped = rawStep.clampedInt(in: 1...50, rounding: .towardZero) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "step"))
            }
            requestedStep = clamped
        } else {
            requestedStep = nil
        }

        let requestedScope: SystemActionEjectScope?
        if let rawScopeValue = a["ejectScope"], rawScopeValue != .null {
            guard let rawScope = rawScopeValue.stringValue,
                  let parsed = SystemActionEjectScope(rawValue: rawScope) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "ejectScope"))
            }
            requestedScope = parsed
        } else {
            requestedScope = nil
        }

        let requestedExcluded: Set<String>?
        if let rawExcluded = a["excludedBundleIDs"], rawExcluded != .null {
            guard let items = rawExcluded.arrayValue else {
                throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "excludedBundleIDs"))
            }
            let strings = items.compactMap(\.stringValue)
            guard strings.count == items.count else {
                throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "excludedBundleIDs"))
            }
            requestedExcluded = Set(strings.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        } else {
            requestedExcluded = nil
        }

        return snapshot.executionOptions(
            volumePercent: volumePercent,
            requestedStep: requestedStep,
            requestedExcludedBundleIdentifiers: requestedExcluded,
            requestedEjectScope: requestedScope
        )
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let action = try resolveAction(a)
        let title = CoreLocalization.text(action.titleKey)
        let detail = CoreLocalization.text(action.detailKey)
        let options = try executionOptions(a)
        var changes = [detail]
        if action.id == .ejectDisks {
            changes.append(options.ejectScope == .diskImagesOnly
                ? CoreLocalization.text("范围：仅磁盘映像")
                : CoreLocalization.text("范围：全部可移除磁盘"))
        }
        if !options.excludedBundleIdentifiers.isEmpty,
           [.quitOtherApps, .quitAllApps, .hideOtherApps, .restartFrontmostApp].contains(action.id) {
            changes.append(CoreLocalization.format("已排除 %d 个应用", options.excludedBundleIdentifiers.count))
        }
        return ConfirmationPreview(target: title, changes: changes)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let action = try resolveAction(a)
        let title = CoreLocalization.text(action.titleKey)
        let frontPID = await config.systemActionsRuntime.frontmostExternalPID()
        let currentState = await config.systemActionsRuntime.probeStates([action.id])[action.id]
        let options = try executionOptions(a)
        do {
            let result = try await config.systemActionsRuntime.executeAction(
                action.id,
                currentState,
                frontPID,
                title,
                options
            )
            var out: [String: JSONValue] = [
                "id": .string(action.id.rawValue),
                "title": .string(title),
                "message": .string(result.feedbackMessage),
            ]
            if action.isToggle, result.state.known {
                out["isOn"] = .bool(result.state.enabled)
            }
            return AdapterOutput(
                output: .object(out),
                targets: [TargetRef(kind: "system-action", identifier: action.id.rawValue)]
            )
        } catch let error as SystemActionError where error.code == .permissionDenied {
            let permission = DesktopActionPolicy.permission(for: action.id)
            var output = AdapterOutput(route: .missingPermission(permission), url: nil)
            output.output = DesktopPermissionReceipt.denied(permission, reason: error.message)
            return output
        } catch {
            throw ToolError(.adapterFailure, error.localizedDescription)
        }
    }
}

// MARK: - Asky Settings & Calculator / Conversion Tools

public struct AskyInspectSettingsTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "asky_inspect_settings",
            summary: CoreLocalization.text("读取 Asky 当前配置、触发指令词、快捷键、数据源状态及支持的换算单位清单（不含密钥）"),
            inputSchema: Args.schema([
                "topic": ["type": "string", "enum": ["all", "shortcuts", "keywords", "units", "sources", "general"]],
            ], required: []),
            source: .askySettings,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public static var supportedUnitsPayload: JSONValue {
        [
            "length": ["mm (毫米)", "cm (厘米)", "m (米)", "km (千米/公里)", "in (英寸)", "ft (英尺)", "yd (码)", "mi (英里)"],
            "mass": ["mg (毫克)", "g (克)", "kg (千克/公斤)", "t (吨)", "斤", "两", "oz (盎司)", "lb (磅)"],
            "temperature": ["°C (摄氏度)", "°F (华氏度)", "K (开尔文)"],
            "volume": ["mL (毫升)", "L (升)", "gal (加仑)", "fl oz (液盎司)", "cup (杯)"],
            "currencyNote": "166 ISO 4217 货币（如 CNY/人民币、USD/美元、EUR/欧元、JPY/日元、HKD/港币、GBP/英镑等）",
            "timeZonePresets": .array(TimeZonePresentation.presets.map { .string("\($0.localizedName) (\($0.identifier))") }),
        ]
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let topic = ((try Args.string(a["topic"], "topic", required: false)) ?? "all").lowercased()
        let full = config.settingsSnapshot()
        var out: [String: JSONValue] = [:]
        if topic == "all" || topic == "units" {
            out["supportedUnits"] = Self.supportedUnitsPayload
        }
        if case .object(let dict) = full {
            if topic == "all" {
                for (k, v) in dict { out[k] = v }
            } else if let section = dict[topic] {
                out[topic] = section
            } else {
                for (k, v) in dict { out[k] = v }
            }
        }
        return AdapterOutput(
            output: .object(out),
            targets: [TargetRef(kind: "asky-settings", identifier: topic)]
        )
    }
}

public struct CalculatorEvaluateTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "calculator_evaluate",
            summary: CoreLocalization.text("执行数学计算、单位换算、实时汇率换算或查询本机计算换算历史"),
            inputSchema: Args.schema([
                "expression": Args.stringProp,
                "historyQuery": Args.stringProp,
                "limit": Args.intProp,
            ], required: []),
            source: .askySettings,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let expression = try Args.string(a["expression"], "expression", required: false)
        let historyQuery = try Args.string(a["historyQuery"], "historyQuery", required: false)
        let limit = Args.int(a["limit"], default: 20, max: 100)

        if let expression {
            if let unit = UnitConverter.convert(expression) {
                return AdapterOutput(
                    output: [
                        "kind": "unit",
                        "expression": .string(expression),
                        "result": .string("\(unit.formattedValue) \(unit.toAbbreviation ?? unit.toSymbol)"),
                        "equation": .string(unit.display),
                        "fromUnit": .string(unit.fromName),
                        "toUnit": .string(unit.toName),
                    ],
                    targets: [TargetRef(kind: "calculation", identifier: expression)]
                )
            }
            if let exchange = config.exchange, let currencyQuery = CurrencyQuery.parse(expression) {
                let results = await ToolService.launcherCurrencyResults(currencyQuery, service: exchange)
                let converted: [JSONValue] = results.compactMap { item in
                    guard case .converted(let value, let rate, let rateDate, _, let q) = item else { return nil }
                    let formatted = Calculator.format(value, fractionDigits: 2)
                    return [
                        "from": .string(q.from),
                        "to": .string(q.to),
                        "amount": .number(q.amount),
                        "result": .string("\(formatted) \(q.to)"),
                        "equation": .string("\(Calculator.format(q.amount)) \(q.from) = \(formatted) \(q.to)"),
                        "rate": .number(rate),
                        "rateDate": .string(rateDate),
                    ]
                }
                if let primary = converted.first {
                    return AdapterOutput(
                        output: [
                            "kind": "currency",
                            "expression": .string(expression),
                            "result": primary["result"] ?? .null,
                            "equation": primary["equation"] ?? .null,
                            "conversions": .array(converted),
                        ],
                        targets: [TargetRef(kind: "calculation", identifier: expression)]
                    )
                }
            }
            if let numeric = Calculator.evaluate(expression) {
                let formatted = Calculator.format(numeric)
                return AdapterOutput(
                    output: [
                        "kind": "math",
                        "expression": .string(expression),
                        "result": .string(formatted),
                        "equation": .string("\(expression) = \(formatted)"),
                    ],
                    targets: [TargetRef(kind: "calculation", identifier: expression)]
                )
            }
            throw ToolError(.invalidArguments, CoreLocalization.format("无法解析算式或换算表达式：%@", expression))
        }

        let records = ToolService.calculatorHistory(in: config.store, query: historyQuery ?? "")
        let historyRows: [JSONValue] = records.prefix(limit).map { rec in
            var obj: [String: JSONValue] = [
                "id": .string(rec.id),
                "expression": .string(rec.expression),
                "result": .string(rec.result),
            ]
            if let eq = rec.equation { obj["equation"] = .string(eq) }
            if let created = rec.createdAt { obj["createdAt"] = .string(Args.iso(created)) }
            return .object(obj)
        }
        return AdapterOutput(output: ["kind": "history", "records": .array(historyRows)])
    }
}

extension AskyBuiltinToolsConfig {
    public func adapters() -> [any ToolAdapter] {
        [
            ScriptCommandTool(config: self, operation: .list),
            ScriptCommandTool(config: self, operation: .run),
            ScriptCommandTool(config: self, operation: .create),
            ScriptCommandTool(config: self, operation: .update),
            SnippetsSearchTool(self),
            SnippetsCreateTool(self),
            SnippetsUpdateTool(self),
            SnippetsDeleteTool(self),
            ClipboardSearchTool(self),
            ClipboardCopyTool(self),
            QuicklinksListTool(self),
            QuicklinksOpenTool(self),
            QuicklinksCreateTool(self),
            QuicklinksUpdateTool(self),
            QuicklinksDeleteTool(self),
            WindowListTool(self),
            WindowTileTool(self),
            WindowRestoreRoomTool(self),
            WindowCaptureRoomTool(self),
            SystemActionsListTool(self),
            SystemActionsRunTool(self, requiresConfirmationActionsOnly: false),
            SystemActionsRunTool(self, requiresConfirmationActionsOnly: true),
            AskySystemTool(self),
            AskyPreferencesTool(self),
            AskyInspectSettingsTool(self),
            AskyStatusTool(self),
            CalculatorEvaluateTool(self),
            NotepadListTool(self),
            NotepadReadTool(self),
            NotepadCreateTool(self),
            NotepadUpdateTool(self),
            NotepadAppendTool(self),
            NotepadDeleteTool(self),
            AskySearchTool(self),
            AskyOpenTool(self),
            AskyEnableFeatureTool(self),
            HistoryListTool(self),
            AskyOpenChatTool(self),
            PluginsListTool(self),
        ]
    }
}
