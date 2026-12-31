import Contracts
import DirectActions
import Foundation
import LocalStore
import Router
import ToolService

// MARK: - Notepad Tools

private func notepadSummaryJSON(_ note: NoteItem, includeContent: Bool = false) -> JSONValue {
    let previewText = note.content
        .replacingOccurrences(of: "\r\n", with: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    var obj: [String: JSONValue] = [
        "id": .string(note.id),
        "title": .string(note.derivedTitle ?? ""),
        "pinned": .bool(note.isPinned),
        "createdAt": .string(Args.iso(note.createdAt)),
        "updatedAt": .string(Args.iso(note.updatedAt)),
        "length": .number(Double(note.content.count)),
    ]
    if includeContent {
        obj["content"] = .string(note.content)
    } else {
        obj["preview"] = .string(String(previewText.prefix(240)))
    }
    return .object(obj)
}

public struct NotepadListTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "notepad_list",
            summary: CoreLocalization.text("列出或按关键词搜索 Asky 内置记事本中的所有笔记"),
            inputSchema: Args.schema([
                "query": Args.stringProp,
                "pinnedOnly": ["type": "boolean"],
                "limit": Args.intProp,
            ], required: []),
            source: .notepad,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let query = (try Args.string(a["query"], "query", required: false)) ?? ""
        let pinnedOnly = a["pinnedOnly"]?.boolValue ?? false
        let limit = Args.int(a["limit"], default: 30, max: 100)
        let store = NotepadStore(config.store)
        var notes = NotepadStore.search(query, in: store.notes())
        if pinnedOnly {
            notes = notes.filter(\.isPinned)
        }
        let slice = Array(notes.prefix(limit))
        return AdapterOutput(
            output: .array(slice.map { notepadSummaryJSON($0) }),
            targets: slice.map { TargetRef(kind: "notepad", identifier: $0.id) }
        )
    }
}

public struct NotepadReadTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "notepad_read",
            summary: CoreLocalization.text("读取指定 Asky 记事本笔记的完整 Markdown 内容"),
            inputSchema: Args.schema(["id": Args.stringProp], required: ["id"]),
            source: .notepad,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let id = try Args.requiredString(a, "id")
        let store = NotepadStore(config.store)
        guard let note = store.notes().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的记事本笔记"))
        }
        return AdapterOutput(
            output: notepadSummaryJSON(note, includeContent: true),
            targets: [TargetRef(kind: "notepad", identifier: note.id)]
        )
    }
}

public struct NotepadCreateTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "notepad_create",
            summary: CoreLocalization.text("在 Asky 记事本中新建一条 Markdown 笔记"),
            inputSchema: Args.schema([
                "content": Args.stringProp,
                "pinned": ["type": "boolean"],
            ], required: ["content"]),
            source: .notepad,
            effect: .write,
            writeKind: .create,
            confirmation: .createDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let content = try Args.requiredString(a, "content")
        let title = NoteItem(content: content).derivedTitle ?? CoreLocalization.text("新建笔记")
        return ConfirmationPreview(target: title, changes: [String(content.prefix(160))])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let content = try Args.requiredString(a, "content")
        let pinned = a["pinned"]?.boolValue ?? false
        let store = NotepadStore(config.store)
        var created = try store.createNote(content: content)
        if pinned {
            try store.setPinned(true, id: created.id)
            created.isPinned = true
        }
        config.onNotepadChanged?()
        return AdapterOutput(
            output: notepadSummaryJSON(created, includeContent: true),
            targets: [TargetRef(kind: "notepad", identifier: created.id)]
        )
    }
}

public struct NotepadUpdateTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "notepad_update",
            summary: CoreLocalization.text("更新指定 Asky 记事本笔记的正文或置顶状态"),
            inputSchema: Args.schema([
                "id": Args.stringProp,
                "content": Args.stringProp,
                "pinned": ["type": "boolean"],
            ], required: ["id"]),
            source: .notepad,
            effect: .write,
            writeKind: .modify,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func resolveNote(_ a: JSONValue) throws -> NoteItem {
        let id = try Args.requiredString(a, "id")
        guard let existing = NotepadStore(config.store).notes().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的记事本笔记"))
        }
        return existing
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let existing = try resolveNote(a)
        let title = existing.derivedTitle ?? existing.id
        var changes: [String] = []
        if let content = try Args.string(a["content"], "content", required: false) {
            changes.append(CoreLocalization.format("更新正文（%d 字）", content.count))
        }
        if let pinned = a["pinned"]?.boolValue {
            changes.append(pinned ? CoreLocalization.text("置顶笔记") : CoreLocalization.text("取消置顶笔记"))
        }
        if changes.isEmpty {
            throw ToolError(.invalidArguments, CoreLocalization.text("请提供要更新的 content 或 pinned 字段"))
        }
        return ConfirmationPreview(target: title, changes: changes)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let existing = try resolveNote(a)
        let beforeContent = existing.content
        let content = try Args.string(a["content"], "content", required: false)
        let pinned = a["pinned"]?.boolValue
        guard content != nil || pinned != nil else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请提供要更新的 content 或 pinned 字段"))
        }
        let store = NotepadStore(config.store)
        var updated = existing
        if let content {
            guard let saved = try store.updateNote(id: existing.id, content: content) else {
                throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的记事本笔记"))
            }
            updated = saved
        }
        if let pinned {
            try store.setPinned(pinned, id: existing.id)
            updated.isPinned = pinned
        }
        config.onNotepadChanged?()
        var outFields = notepadSummaryJSON(updated, includeContent: true).objectValue ?? [:]
        outFields["before"] = .string(beforeContent)
        outFields["after"] = .string(updated.content)
        return AdapterOutput(
            output: .object(outFields),
            targets: [TargetRef(kind: "notepad", identifier: updated.id)]
        )
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let id = output?.targets.first?.identifier ?? a["id"]?.stringValue,
              let saved = NotepadStore(config.store).notes().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            return nil
        }
        var fields = notepadSummaryJSON(saved, includeContent: true).objectValue ?? [:]
        if let before = output?.output["before"] {
            fields["before"] = before
        }
        fields["after"] = .string(saved.content)
        return .object(fields)
    }
}

public struct NotepadAppendTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "notepad_append",
            summary: CoreLocalization.text("向指定的 Asky 记事本笔记末尾追加 Markdown 内容"),
            inputSchema: Args.schema([
                "id": Args.stringProp,
                "content": Args.stringProp,
                "separator": Args.stringProp,
            ], required: ["id", "content"]),
            source: .notepad,
            effect: .write,
            writeKind: .modify,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func resolveNote(_ a: JSONValue) throws -> NoteItem {
        let id = try Args.requiredString(a, "id")
        guard let existing = NotepadStore(config.store).notes().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的记事本笔记"))
        }
        return existing
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let existing = try resolveNote(a)
        let addition = try Args.requiredString(a, "content")
        return ConfirmationPreview(
            target: existing.derivedTitle ?? existing.id,
            changes: [String(addition.prefix(160))]
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let existing = try resolveNote(a)
        let beforeContent = existing.content
        let addition = try Args.requiredString(a, "content")
        let separator = a["separator"]?.stringValue ?? "\n\n"
        let merged = existing.content.isEmpty ? addition : existing.content + separator + addition
        guard let saved = try NotepadStore(config.store).updateNote(id: existing.id, content: merged) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的记事本笔记"))
        }
        config.onNotepadChanged?()
        var outFields = notepadSummaryJSON(saved, includeContent: true).objectValue ?? [:]
        outFields["before"] = .string(beforeContent)
        outFields["after"] = .string(saved.content)
        return AdapterOutput(
            output: .object(outFields),
            targets: [TargetRef(kind: "notepad", identifier: saved.id)]
        )
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let id = output?.targets.first?.identifier ?? a["id"]?.stringValue,
              let saved = NotepadStore(config.store).notes().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            return nil
        }
        var fields = notepadSummaryJSON(saved, includeContent: true).objectValue ?? [:]
        if let before = output?.output["before"] {
            fields["before"] = before
        }
        fields["after"] = .string(saved.content)
        return .object(fields)
    }
}

public struct NotepadDeleteTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "notepad_delete",
            summary: CoreLocalization.text("删除指定的 Asky 记事本笔记"),
            inputSchema: Args.schema(["id": Args.stringProp], required: ["id"]),
            source: .notepad,
            effect: .write,
            writeKind: .delete,
            confirmation: .always,
            externallyExposable: true
        )
    }

    private func resolveNote(_ a: JSONValue) throws -> NoteItem {
        let id = try Args.requiredString(a, "id")
        guard let existing = NotepadStore(config.store).notes().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的记事本笔记"))
        }
        return existing
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let existing = try resolveNote(a)
        return ConfirmationPreview(
            target: existing.derivedTitle ?? existing.id,
            changes: [CoreLocalization.text("删除该记事本笔记")]
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let existing = try resolveNote(a)
        _ = try NotepadStore(config.store).removeNote(id: existing.id)
        config.onNotepadChanged?()
        return AdapterOutput(
            output: ["deleted": true, "id": .string(existing.id)],
            targets: [TargetRef(kind: "notepad", identifier: existing.id)]
        )
    }
}

// MARK: - Quicklinks CRUD Tools

public struct QuicklinksCreateTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "quicklinks_create",
            summary: CoreLocalization.text("新建一条快速链接（Quicklink）"),
            inputSchema: Args.schema([
                "name": Args.stringProp,
                "template": Args.stringProp,
                "keyword": Args.stringProp,
            ], required: ["name", "template"]),
            source: .quicklinks,
            effect: .write,
            writeKind: .create,
            confirmation: .createDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func makeQuicklink(_ a: JSONValue) throws -> Quicklink {
        let name = try Args.requiredString(a, "name").trimmingCharacters(in: .whitespacesAndNewlines)
        let template = try Args.requiredString(a, "template").trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword = try Args.string(a["keyword"], "keyword", required: false)
        guard case .success = Quicklink.validateTemplate(template) else {
            throw ToolError(.invalidArguments, CoreLocalization.text("快速链接模板无效或协议不受支持"))
        }
        return Quicklink(name: name, template: template, keyword: keyword)
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let ql = try makeQuicklink(a)
        return ConfirmationPreview(target: ql.name, changes: [ql.template])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        guard let save = config.saveQuicklink else {
            throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持修改快速链接"))
        }
        let ql = try makeQuicklink(a)
        try save(ql)
        var out: [String: JSONValue] = [
            "id": .string(ql.id.uuidString),
            "name": .string(ql.name),
            "template": .string(ql.template),
        ]
        if let kw = ql.normalizedKeyword { out["keyword"] = .string(kw) }
        return AdapterOutput(
            output: .object(out),
            targets: [TargetRef(kind: "quicklink", identifier: ql.id.uuidString)]
        )
    }
}

public struct QuicklinksUpdateTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "quicklinks_update",
            summary: CoreLocalization.text("修改已有快速链接的名称、链接模板或别名"),
            inputSchema: Args.schema([
                "id": Args.stringProp,
                "name": Args.stringProp,
                "template": Args.stringProp,
                "keyword": Args.stringProp,
            ], required: ["id"]),
            source: .quicklinks,
            effect: .write,
            writeKind: .modify,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func buildUpdated(_ a: JSONValue) throws -> Quicklink {
        let id = try Args.requiredString(a, "id")
        guard var item = config.quicklinks().first(where: { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到匹配的快速链接"))
        }
        if let name = try Args.string(a["name"], "name", required: false) {
            item.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let template = try Args.string(a["template"], "template", required: false) {
            let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
            guard case .success = Quicklink.validateTemplate(trimmed) else {
                throw ToolError(.invalidArguments, CoreLocalization.text("快速链接模板无效或协议不受支持"))
            }
            item.template = trimmed
        }
        if let keyword = a["keyword"]?.stringValue {
            item.keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return item
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let updated = try buildUpdated(a)
        return ConfirmationPreview(target: updated.name, changes: [updated.template])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        guard let save = config.saveQuicklink else {
            throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持修改快速链接"))
        }
        let updated = try buildUpdated(a)
        try save(updated)
        var out: [String: JSONValue] = [
            "id": .string(updated.id.uuidString),
            "name": .string(updated.name),
            "template": .string(updated.template),
        ]
        if let kw = updated.normalizedKeyword { out["keyword"] = .string(kw) }
        return AdapterOutput(
            output: .object(out),
            targets: [TargetRef(kind: "quicklink", identifier: updated.id.uuidString)]
        )
    }
}

public struct QuicklinksDeleteTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "quicklinks_delete",
            summary: CoreLocalization.text("删除指定的快速链接"),
            inputSchema: Args.schema(["id": Args.stringProp], required: ["id"]),
            source: .quicklinks,
            effect: .write,
            writeKind: .delete,
            confirmation: .always,
            externallyExposable: true
        )
    }

    private func resolve(_ a: JSONValue) throws -> Quicklink {
        let id = try Args.requiredString(a, "id")
        guard let item = config.quicklinks().first(where: { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到匹配的快速链接"))
        }
        return item
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let item = try resolve(a)
        return ConfirmationPreview(target: item.name, changes: [CoreLocalization.text("删除该快速链接")])
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        guard let remove = config.deleteQuicklink else {
            throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持修改快速链接"))
        }
        let item = try resolve(a)
        guard try remove(item.id) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到匹配的快速链接"))
        }
        return AdapterOutput(
            output: ["deleted": true, "id": .string(item.id.uuidString)],
            targets: [TargetRef(kind: "quicklink", identifier: item.id.uuidString)]
        )
    }
}

// MARK: - Window Room Capture Tool

public struct WindowCaptureRoomTool: DesktopWritePlanning {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "window_capture_room",
            summary: CoreLocalization.text("将当前打开的窗口布局保存为新的多窗口场景（Window Room）"),
            inputSchema: Args.schema([
                "name": Args.stringProp,
                "keyword": Args.stringProp,
            ], required: ["name"]),
            source: .windowManagement,
            effect: .write,
            writeKind: .create,
            confirmation: .createDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private var windows: DesktopWindows { DesktopWindows(bridge: config.windowBridge, config: config) }

    package func plan(_ arguments: JSONValue) async throws -> DesktopWrite {
        try await windows.plan(legacyWindowArguments(arguments, action: "captureRoom"))
    }

    public func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        try await plan(arguments).confirmationPreview
    }

    public func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        try await plan(arguments).execute(arguments)
    }
}

// MARK: - Asky Launcher Search & Control Tools

public struct AskySearchTool: ToolAdapter {
    /// On-demand capability discovery is an internal-Agent projection only; the external schema stays frozen.
    static let capabilitiesScope = "capabilities"

    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    private static let baseScopes = ["apps", "notepad", "snippets", "quicklinks", "systemActions", "windowRooms"]

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "asky_search",
            summary: CoreLocalization.text("在 Asky 统一搜索应用、记事本、文本片段、快速链接、系统动作与多窗口场景"),
            inputSchema: Args.schema([
                "query": Args.stringProp,
                "scopes": [
                    "type": "array",
                    "items": [
                        "type": "string",
                        "enum": .array(Self.baseScopes.map { .string($0) }),
                    ],
                ],
                "limit": Args.intProp,
            ], required: ["query"]),
            source: .launcher,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func definition(for origin: CallerOrigin) -> ToolDefinition {
        guard case .agent = origin else { return definition }
        var def = definition
        if config.desktopBridges.operations != nil {
            def.summary += " " + CoreLocalization.text("用 capabilities 查找浏览器、记录、命令、终端和通讯录操作")
        }
        def.inputSchema = Args.schema([
            "query": Args.stringProp,
            "scopes": [
                "type": "array",
                "items": [
                    "type": "string",
                    "enum": .array((Self.baseScopes + [Self.capabilitiesScope]).map { .string($0) }),
                ],
            ],
            "limit": Args.intProp,
        ], required: ["query"])
        return def
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        try await execute(a, requestID: "", origin: .launcher)
    }

    public func execute(_ a: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        let query = try Args.requiredString(a, "query").trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = Args.int(a["limit"], default: 20, max: 50)
        let mapping: [String: DataSourceID] = [
            "apps": .launcher, "notepad": .notepad, "snippets": .snippets,
            "quicklinks": .quicklinks, "systemActions": .systemActions, "windowRooms": .windowManagement
        ]
        let values = a["scopes"]?.arrayValue ?? []
        let requested = values.compactMap(\.stringValue)
        let wantsCapabilities = requested.contains(Self.capabilitiesScope)
        guard (a["scopes"] == nil || a["scopes"]?.arrayValue != nil),
              requested.count == values.count,
              requested.allSatisfy({ mapping[$0] != nil || $0 == Self.capabilitiesScope }) else {
            throw ToolError(.invalidArguments, "scopes")
        }
        if wantsCapabilities {
            guard case .agent = origin else {
                throw ToolError(.notExposed, CoreLocalization.text("该工具不向 AI 以外的调用方开放"))
            }
        }
        func denial(_ scope: String) -> OpenRouteOutcome? {
            guard let source = mapping[scope] else { return .notFound }
            return ToolAccess.denial(for: source, feature: AskyFeature.allCases.first { $0.source == source })
        }
        func allowed(_ scope: String) throws -> Bool {
            guard requested.isEmpty || requested.contains(scope) else { return false }
            guard let block = denial(scope) else { return true }
            guard !requested.isEmpty else { return false }
            if case .featureDisabled(let feature) = block {
                throw ToolError(.sourceDisabled, feature.disabledMessage(inChat: ToolAccess.inChat))
            }
            throw ToolError(.sourceDisabled, CoreLocalization.format("数据源未启用：%@", scope))
        }
        for scope in requested where scope != Self.capabilitiesScope { _ = try allowed(scope) }

        var results: [JSONValue] = []
        let perScopeCap = max(4, limit)

        if wantsCapabilities {
            // Discovery only: authorized domains, action summaries and required permissions.
            // It never searches files, history or the clipboard, and it never executes anything.
            let entries = DesktopCapabilityCatalog.search(query: query, limit: perScopeCap, config: config)
            results += entries.map { entry in
                var obj = entry.json.objectValue ?? [:]
                obj["kind"] = .string("capability")
                if entry.tool == DesktopToolNames.records {
                    obj["actionsByKind"] = .object(Dictionary(uniqueKeysWithValues: RecordKind.allCases.filter(\.allowed).map {
                        ($0.rawValue, JSONValue.array($0.actions.sorted().map(JSONValue.string)))
                    }))
                }
                if entry.tool == DesktopToolNames.commands {
                    obj["kinds"] = .array(CommandKind.allCases.filter {
                        ToolAccess.denial(for: $0.source, feature: $0.feature) == nil
                    }.map { .string($0.rawValue) })
                }
                return .object(obj)
            }
        }

        if try allowed("apps"), let searchApps = config.searchApps {
            results += await searchApps(query, perScopeCap)
        }
        if try allowed("notepad") {
            let notes = NotepadStore.search(query, in: NotepadStore(config.store).notes()).prefix(perScopeCap)
            results += notes.map { note in
                [
                    "kind": "notepad",
                    "id": .string(note.id),
                    "title": .string(note.derivedTitle ?? ""),
                    "subtitle": .string(String(note.content.prefix(120))),
                    "pinned": .bool(note.isPinned),
                ]
            }
        }
        if try allowed("snippets") {
            let snippets = SnippetStore(config.store).all().filter {
                $0.name.localizedStandardContains(query)
                    || $0.keyword.localizedStandardContains(query)
                    || $0.content.localizedStandardContains(query)
                    || PinyinMatcher.matches(query, in: $0.name)
            }.prefix(perScopeCap)
            results += snippets.map { item in
                [
                    "kind": "snippet",
                    "id": .string(item.id),
                    "title": .string(item.name),
                    "subtitle": .string(item.normalizedKeyword),
                ]
            }
        }
        if try allowed("quicklinks") {
            let links = config.quicklinks().filter {
                $0.name.localizedStandardContains(query)
                    || ($0.normalizedKeyword?.localizedStandardContains(query) == true)
                    || $0.template.localizedStandardContains(query)
                    || PinyinMatcher.matches(query, in: $0.name)
            }.prefix(perScopeCap)
            results += links.map { item in
                [
                    "kind": "quicklink",
                    "id": .string(item.id.uuidString),
                    "title": .string(item.name),
                    "subtitle": .string(item.template),
                ]
            }
        }
        if try allowed("systemActions") {
            let enabled = config.enabledSystemActions()
            let actions = SystemActionCatalog.all.filter { action in
                guard enabled.contains(action.id) else { return false }
                let title = CoreLocalization.text(action.titleKey)
                return title.localizedStandardContains(query)
                    || action.englishTitle.localizedStandardContains(query)
                    || action.id.rawValue.localizedStandardContains(query)
                    || PinyinMatcher.matches(query, in: title)
            }.prefix(perScopeCap)
            results += actions.map { action in
                [
                    "kind": "systemAction",
                    "id": .string(action.id.rawValue),
                    "title": .string(CoreLocalization.text(action.titleKey)),
                    "subtitle": .string(CoreLocalization.text(action.detailKey)),
                ]
            }
        }
        if try allowed("windowRooms") {
            let rooms = config.windowRooms().filter {
                $0.name.localizedStandardContains(query) || PinyinMatcher.matches(query, in: $0.name)
            }.prefix(perScopeCap)
            results += rooms.map { room in
                [
                    "kind": "windowRoom",
                    "id": .string(room.id.uuidString),
                    "title": .string(room.name),
                    "subtitle": .string(room.uniqueApplicationNames.joined(separator: ", ")),
                ]
            }
        }

        return AdapterOutput(output: [
            "query": .string(query),
            "results": .array(Array(results.prefix(limit))),
        ])
    }
}

public struct AskyOpenTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "asky_open",
            summary: CoreLocalization.text("打开 Asky 指定面板或执行安全校验后的 asky:// 路由（如启动器、记事本、剪贴板、设置页、取色器）"),
            inputSchema: Args.schema([
                "target": [
                    "type": "string",
                    "enum": ["launcher", "clipboard", "windows", "chat", "notepad", "settings", "color-picker"],
                ],
                "url": Args.stringProp,
                "query": Args.stringProp,
                "tab": Args.stringProp,
                "noteID": Args.stringProp,
            ], required: []),
            source: .launcher,
            effect: .write,
            writeKind: .handoff,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    func resolveURL(_ a: JSONValue) throws -> String {
        if let rawURL = try Args.string(a["url"], "url", required: false) {
            let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            switch AskyURLRoute.parse(trimmed) {
            case .success:
                return trimmed
            case .failure:
                throw ToolError(.invalidArguments, CoreLocalization.text("无效或不受支持的 asky:// 路由"))
            }
        }
        guard let target = try Args.string(a["target"], "target", required: false)?.lowercased() else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请提供 target 或 url 参数"))
        }
        let query = try Args.string(a["query"], "query", required: false)
        let tab = try Args.string(a["tab"], "tab", required: false)
        let noteID = try Args.string(a["noteID"], "noteID", required: false)

        var components = URLComponents()
        components.scheme = AskyURLRoute.scheme
        switch target {
        case "launcher":
            components.host = "search"
            if let query { components.queryItems = [URLQueryItem(name: "q", value: query)] }
        case "clipboard":
            components.host = "clipboard"
            if let query { components.queryItems = [URLQueryItem(name: "q", value: query)] }
        case "windows":
            components.host = "windows"
            if let query { components.queryItems = [URLQueryItem(name: "q", value: query)] }
        case "chat":
            components.host = "chat"
            if let query { components.queryItems = [URLQueryItem(name: "prompt", value: query)] }
        case "notepad":
            if let noteID {
                guard let url = AskyURLRoute.noteURL(id: noteID) else {
                    throw ToolError(.invalidArguments, CoreLocalization.text("无效或不受支持的 asky:// 路由"))
                }
                return url.absoluteString
            }
            components.host = "command"
            components.path = "/notepad"
        case "settings":
            components.host = "settings"
            if let tab, !tab.isEmpty {
                components.path = "/\(tab)"
            }
        case "color-picker":
            components.host = "color-picker"
        default:
            throw ToolError(.invalidArguments, CoreLocalization.text("无效或不受支持的 asky:// 路由"))
        }
        guard let built = components.url?.absoluteString else {
            throw ToolError(.invalidArguments, CoreLocalization.text("无效或不受支持的 asky:// 路由"))
        }
        if target != "notepad" || noteID != nil {
            guard case .success = AskyURLRoute.parse(built) else {
                throw ToolError(.invalidArguments, CoreLocalization.text("无效或不受支持的 asky:// 路由"))
            }
        }
        return built
    }

    /// A route that resolves to a high-impact system action is approved one call at a time,
    /// so a generic "open" can never hide the real write behind it.
    public func requiresFreshApproval(_ arguments: JSONValue) async throws -> Bool {
        guard let url = try? resolveURL(arguments), case .success(let route) = AskyURLRoute.parse(url) else { return false }
        if ToolAccess.denial(for: route.targetSource, feature: route.feature) != nil { return false }
        if route.feature == .screenshot { return true }
        guard case .command(let link) = route, link.kind == .systemAction else { return false }
        return DesktopActionPolicy.requiresFreshApproval(actionID: link.id)
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let url = try resolveURL(a)
        let route = try AskyURLRoute.parse(url).get()
        if route.commandLink?.isRetiredScript == true {
            var preview = ConfirmationPreview(target: "", changes: [])
            preview.stopped = .cancelled
            return preview
        }
        if case .mcp = ToolAccess.origin, route.feature == .screenshot || route.feature == .colorPicker {
            throw ToolError(.notExposed, CoreLocalization.text("该工具不向外部 MCP 开放"))
        }
        if route.feature == .screenshot, let denied = ToolAccess.denial(for: route.targetSource, feature: .screenshot)
            ?? (route.commandLink?.id == "screenshotPin" ? ToolAccess.denial(for: .clipboard) : nil) {
            var preview = ConfirmationPreview(target: AskyFeature.screenshot.title, changes: [])
            preview.stopped = denied
            return preview
        }
        var changes = [url]
        if case .success(.command(let link)) = AskyURLRoute.parse(url), link.kind == .systemAction,
           let action = DesktopActionPolicy.resolveAction(link.id) {
            changes = [CoreLocalization.text(action.titleKey), CoreLocalization.text(action.detailKey), url]
        }
        return ConfirmationPreview(target: CoreLocalization.text("打开 Asky 界面"), changes: changes)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        guard let openRoute = config.openRoute else {
            throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持界面导航"))
        }
        let url = try resolveURL(a)
        let outcome = try await perform(url, handler: openRoute)
        return AdapterOutput(route: outcome, url: url)
    }

    func perform(_ url: String, handler: @Sendable (String) async throws -> OpenRouteOutcome) async throws -> OpenRouteOutcome {
        let route = try AskyURLRoute.parse(url).get()
        if route.commandLink?.isRetiredScript == true { return .cancelled }
        if let denied = ToolAccess.denial(for: route.targetSource, feature: route.feature) { return denied }
        if route.commandLink?.id == "screenshotPin", let denied = ToolAccess.denial(for: .clipboard) { return denied }
        return try await handler(url)
    }
}

// MARK: - Asky Runtime Status Tool

public struct AskyStatusTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "asky_status",
            summary: CoreLocalization.text("查询 Asky 运行状态、各模块计数、近期使用统计与待触发提醒计划"),
            inputSchema: Args.schema([
                "includeUsage": ["type": "boolean"],
                "includeReminders": ["type": "boolean"],
            ], required: []),
            source: .askySettings,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let includeUsage = a["includeUsage"]?.boolValue ?? true
        let includeReminders = a["includeReminders"]?.boolValue ?? true

        var counts: [String: JSONValue] = [:]
        if ToolAccess.denial(for: .notepad) == nil {
            counts["notepadNotes"] = .number(Double(NotepadStore(config.store).notes().count))
        }
        if ToolAccess.denial(for: .snippets) == nil {
            counts["snippets"] = .number(Double(SnippetStore(config.store).all().count))
        }
        if ToolAccess.denial(for: .quicklinks) == nil { counts["quicklinks"] = .number(Double(config.quicklinks().count)) }
        if ToolAccess.denial(for: .windowManagement) == nil { counts["windowRooms"] = .number(Double(config.windowRooms().count)) }
        if ToolAccess.denial(for: .conversations) == nil {
            counts["conversations"] = .number(Double(ConversationStore(config.store).list(limit: 500).count))
        }
        var out: [String: JSONValue] = ["counts": .object(counts)]
        if let runtimeStatus = config.runtimeStatus, case .object(let extra) = await runtimeStatus() {
            for (k, v) in extra { out[k] = v }
        }
        if includeUsage {
            let days = (try? UsageStore(config.store.db).days()) ?? []
            let recent = days.suffix(7).map { day -> JSONValue in
                [
                    "date": .string(Args.iso(day.date)),
                    "launcherOpens": .number(Double(day.launcher)),
                    "questions": .number(Double(day.questions)),
                ]
            }
            out["recentUsage"] = .array(recent)
        }
        if includeReminders {
            let plans = ReminderStore(config.store).plans(status: [.scheduled, .snoozed], limit: 20)
            out["pendingReminders"] = .array(plans.map { plan in
                [
                    "id": .string(plan.id),
                    "reason": .string(plan.reason.rawValue),
                    "title": .string(plan.title),
                    "body": .string(plan.body),
                    "fireDate": .string(Args.iso(plan.fireDate)),
                    "status": .string(plan.status.rawValue),
                ]
            })
        }
        return AdapterOutput(output: .object(out), targets: [TargetRef(kind: "asky-status", identifier: "runtime")])
    }
}

// MARK: - Conversations & Chat Tools

public struct HistoryListTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "history_list",
            summary: CoreLocalization.text("列出 Asky 中近期保存的 AI 对话会话列表"),
            inputSchema: Args.schema(["limit": Args.intProp], required: []),
            source: .conversations,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let limit = Args.int(a["limit"], default: 20, max: 100)
        let list = ConversationStore(config.store).list(limit: limit)
        let rows: [JSONValue] = list.map { conv in
            [
                "id": .string(conv.id),
                "title": .string(conv.title),
                "updatedAt": .string(Args.iso(conv.updatedAt)),
            ]
        }
        return AdapterOutput(
            output: ["conversations": .array(rows), "historicalData": true],
            targets: list.map { TargetRef(kind: "conversation", identifier: $0.id) }
        )
    }
}

public struct AskyOpenChatTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "asky_open_chat",
            summary: CoreLocalization.text("打开 Asky AI 对话窗口，可指定新对话、已有会话或预填提问内容"),
            inputSchema: Args.schema([
                "prompt": Args.stringProp,
                "conversationID": Args.stringProp,
                "newConversation": ["type": "boolean"],
            ], required: []),
            source: .conversations,
            effect: .write,
            writeKind: .handoff,
            confirmation: .explicitDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let prompt = try Args.string(a["prompt"], "prompt", required: false)
        let convID = try Args.string(a["conversationID"], "conversationID", required: false)
        var changes: [String] = []
        if let convID { changes.append(CoreLocalization.format("会话：%@", convID)) }
        if let prompt { changes.append(String(prompt.prefix(160))) }
        if changes.isEmpty { changes.append(CoreLocalization.text("打开 Asky AI 对话")) }
        return ConfirmationPreview(target: CoreLocalization.text("Asky AI 对话"), changes: changes)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        guard let openChat = config.openChat else {
            throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持打开 AI 对话"))
        }
        let prompt = try Args.string(a["prompt"], "prompt", required: false)
        let convID = try Args.string(a["conversationID"], "conversationID", required: false)
        let startNew = a["newConversation"]?.boolValue ?? (convID == nil && prompt != nil)
        let result = try await openChat(prompt, convID, startNew)
        return AdapterOutput(output: result, targets: [TargetRef(kind: "asky-chat", identifier: convID ?? "active")])
    }
}

// MARK: - Plugins & Skills Catalog Tool

public struct PluginsListTool: ToolAdapter {
    private let config: AskyBuiltinToolsConfig

    public init(_ config: AskyBuiltinToolsConfig) {
        self.config = config
    }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "plugins_list",
            summary: CoreLocalization.text("列出 Asky 已安装的插件和技能"),
            inputSchema: Args.schema([:], required: []),
            source: .plugins,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        guard let catalog = config.pluginsCatalog else {
            return AdapterOutput(output: ["plugins": .array([]), "skills": .array([])])
        }
        return AdapterOutput(output: await catalog())
    }
}
