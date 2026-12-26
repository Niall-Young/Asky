import Foundation
import MapKit
import Contracts
import ToolService
import Memory

func memoryError(_ e: Error) -> Error {
    switch e as? MemoryFolder.EditError {
    case .notFound?: ToolError(.targetNotFound, CoreLocalization.text("该记忆文件里没有这段文字，请按文件中的原文填写"))
    case .ambiguous?: ToolError(.ambiguousTarget, CoreLocalization.text("这段文字在记忆文件里出现了多次，请多带一些上下文"))
    case .empty?: ToolError(.invalidArguments, CoreLocalization.text("内容不能为空"))
    case .invalidFileName?: ToolError(.invalidArguments, CoreLocalization.text("文件名只能是 MEMORY.md 或小写英文短名，如 projects.md"))
    case nil: e
    }
}

private let fileProp: JSONValue = ["type": "string", "description": .string(CoreLocalization.text("记忆文件名；省略或 MEMORY.md 表示索引，主题文件如 projects.md"))]

/// Reads one topic file listed in the memory index. The index itself is already in every conversation's context.
public struct MemoryReadTool: ToolAdapter {
    let memory: MemoryFolder
    public init(_ memory: MemoryFolder) { self.memory = memory }
    public var definition: ToolDefinition {
        ToolDefinition(name: "memory_read", summary: CoreLocalization.text("读取记忆索引中列出的主题文件全文"),
                       inputSchema: Args.schema(["file": fileProp], required: ["file"]),
                       source: .memory, effect: .read, confirmation: .never, externallyExposable: true)
    }
    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let name: String
        do { name = try MemoryFolder.fileName(a["file"]?.stringValue) } catch { throw memoryError(error) }
        let text = memory.read(name)
        guard !text.isEmpty else {
            throw ToolError(.targetNotFound, CoreLocalization.text("没有这个记忆文件；现有主题文件：") + memory.topicFiles().joined(separator: "、"))
        }
        return AdapterOutput(output: ["file": .string(name), "text": .string(String(text.prefix(MemoryFolder.maxTopicCharacters)))])
    }
}

/// Searches across `MEMORY.md` and all topic files by keyword, returning matching snippets.
public struct MemorySearchTool: ToolAdapter {
    let memory: MemoryFolder
    public init(_ memory: MemoryFolder) { self.memory = memory }
    public var definition: ToolDefinition {
        ToolDefinition(name: "memory_search", summary: CoreLocalization.text("按关键词搜索记忆索引与全部主题文件中的相关片段"),
                       inputSchema: Args.schema([
                        "query": ["type": "string", "description": .string(CoreLocalization.text("memory.search.query"))],
                        "limit": ["type": "integer", "description": .string(CoreLocalization.text("最多返回条数，默认 8"))]
                       ], required: ["query"]),
                       source: .memory, effect: .read, confirmation: .never, externallyExposable: true)
    }
    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let query = try Args.requiredString(a, "query")
        let limit = Args.int(a["limit"], default: 8, max: 20)
        let hits = memory.search(query, limit: limit)
        let items: [JSONValue] = hits.map { hit in
            ["file": .string(hit.file), "line": .number(Double(hit.lineNumber)), "snippet": .string(hit.snippet)]
        }
        return AdapterOutput(output: [
            "hits": .array(items),
            "topicFiles": .array(memory.topicFiles().map(JSONValue.string))
        ])
    }
}

/// Appends something the user explicitly asked Asky to remember. Inferred saves only become suggestions.
public struct MemorySaveTool: ToolAdapter {
    static let maxBatchItems = 20

    private struct Entry {
        let content: String
        let file: String
        let section: String?
        let description: String?
        let type: MemoryFolder.MemoryType?
        let keywords: [String]
    }

    let memory: MemoryFolder
    let onMutation: (@Sendable () -> Void)?
    public init(_ memory: MemoryFolder, onMutation: (@Sendable () -> Void)? = nil) {
        self.memory = memory
        self.onMutation = onMutation
    }

    private static var singleItemProperties: [String: JSONValue] {
        [
            "content": ["type": "string", "description": .string(CoreLocalization.text("一句完整、可独立理解的陈述，例如「用户的常用机场是浦东」"))],
            "file": fileProp,
            "section": ["type": "string", "enum": .array(MemoryFolder.sections.map(JSONValue.string)),
                        "description": .string(CoreLocalization.format("写入 MEMORY.md 时的分组：%@（稳定事实）或%@", MemoryFolder.sections[0], MemoryFolder.sections[1]))],
            "description": ["type": "string", "description": .string(CoreLocalization.text("新建主题文件时，一句话说明它记什么，会登记到索引"))],
            "type": ["type": "string", "enum": .array(MemoryFolder.MemoryType.allCases.map { .string($0.rawValue) }),
                     "description": .string(CoreLocalization.text("新建主题文件时的分类：user（身份事实）、feedback（纠正与做事偏好）、project（持续事项）、reference（外部参考指针）"))],
            "keywords": ["type": "array", "items": ["type": "string"],
                         "description": .string(CoreLocalization.text("可选检索关键词列表，方便后续按话题自动召回"))]
        ]
    }

    public var definition: ToolDefinition {
        var props = Self.singleItemProperties
        props["items"] = [
            "type": "array",
            "description": .string(CoreLocalization.text("批量保存多条记忆时使用；每项格式同单条参数，优先一次性传入而非多次调用")),
            "items": Args.schema(Self.singleItemProperties, required: ["content"])
        ]
        return ToolDefinition(
            name: "memory_save",
            summary: CoreLocalization.text("把用户明确要求记住的信息追加到记忆索引或主题文件"),
            inputSchema: Args.schema(props, required: []),
            source: .memory, effect: .write, writeKind: .create, confirmation: .createDirectOtherwiseConfirm,
            externallyExposable: true
        )
    }

    private func parseEntry(_ item: JSONValue, fallback parent: JSONValue? = nil) throws -> Entry {
        let content = MemoryExtractionSanitizer.unstamped(try Args.requiredString(item, "content"))
        guard !MemoryLineKindParser.parse(content).body.isEmpty else { throw memoryError(MemoryFolder.EditError.empty) }
        guard content.count <= 500 else {
            throw ToolError(.invalidArguments, CoreLocalization.text("记忆内容过长，请精简为一句话"))
        }
        let rawFile = item["file"]?.stringValue ?? parent?["file"]?.stringValue
        let name: String
        do { name = try MemoryFolder.fileName(rawFile) } catch { throw memoryError(error) }
        let section = item["section"]?.stringValue ?? parent?["section"]?.stringValue
        let description = item["description"]?.stringValue ?? parent?["description"]?.stringValue
        let rawType = item["type"]?.stringValue ?? parent?["type"]?.stringValue
        let type = rawType.flatMap { MemoryFolder.MemoryType(rawValue: $0.lowercased()) }
        let keywords = (item["keywords"]?.arrayValue ?? parent?["keywords"]?.arrayValue)?.compactMap(\.stringValue) ?? []
        return Entry(content: content, file: name, section: section, description: description, type: type, keywords: keywords)
    }

    private func parseEntries(_ a: JSONValue) throws -> [Entry] {
        if let rawItems = a["items"] {
            guard let array = rawItems.arrayValue, !array.isEmpty else {
                throw ToolError(.invalidArguments, CoreLocalization.text("批量记忆不能为空"))
            }
            guard array.count <= Self.maxBatchItems else {
                throw ToolError(.invalidArguments, CoreLocalization.format("单次最多批量保存 %d 条记忆", Self.maxBatchItems))
            }
            return try array.map { try parseEntry($0, fallback: a) }
        }
        return [try parseEntry(a)]
    }

    private static func uniqueFiles(from entries: [Entry]) -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for entry in entries where seen.insert(entry.file).inserted {
            ordered.append(entry.file)
        }
        return ordered
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let entries = try parseEntries(a)
        let files = Self.uniqueFiles(from: entries)
        let target = "记忆 " + files.joined(separator: "、")
        let limit = entries.count > 1 ? 120 : 300
        let changes = entries.map { "添加：" + String($0.content.prefix(limit)) }
        return ConfirmationPreview(target: target, changes: changes)
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        try await execute(a, requestID: "", origin: .launcher)
    }

    public func execute(_ a: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        let entries = try parseEntries(a)
        var anyAdded = false
        for entry in entries {
            do {
                let added = try memory.add(
                    entry.content,
                    section: entry.section,
                    file: entry.file,
                    description: entry.description,
                    type: entry.type,
                    keywords: entry.keywords, provenanceSource: origin.memorySource(for: entry.content),
                    isExplicitUserRequest: MemoryWriteContext.userRequested
                )
                if added { anyAdded = true }
            } catch {
                throw memoryError(error)
            }
        }
        if anyAdded { onMutation?() }
        let files = Self.uniqueFiles(from: entries)
        let primaryFile = files.count == 1 ? files[0] : MemoryFolder.indexName
        let savedItems: [JSONValue] = entries.map { entry in
            ["file": .string(entry.file), "content": .string(entry.content)]
        }
        return AdapterOutput(
            output: [
                "saved": true,
                "file": .string(primaryFile),
                "files": .array(files.map(JSONValue.string)),
                "count": .number(Double(entries.count)),
                "items": .array(savedItems)
            ],
            targets: files.map { TargetRef(kind: "memory", identifier: $0) }
        )
    }

    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let entries = try? parseEntries(a), !entries.isEmpty else { return nil }
        for entry in entries {
            guard memory.read(entry.file).contains(MemoryLineKindParser.parse(MemoryExtractionSanitizer.unstamped(entry.content)).body) else { return nil }
        }
        return ["saved": true, "count": .number(Double(entries.count))]
    }
}

/// Replaces text in a memory file after a user correction.
/// The files are user-editable, so an explicit user request runs without an extra prompt.
public struct MemoryCorrectTool: ToolAdapter {
    let memory: MemoryFolder
    let onMutation: (@Sendable () -> Void)?
    public init(_ memory: MemoryFolder, onMutation: (@Sendable () -> Void)? = nil) {
        self.memory = memory
        self.onMutation = onMutation
    }
    public var definition: ToolDefinition {
        ToolDefinition(name: "memory_correct", summary: CoreLocalization.text("按用户的纠正修改记忆文件中的一段文字"),
                       inputSchema: Args.schema(["file": fileProp,
                                                 "old": ["type": "string", "description": .string(CoreLocalization.text("该文件中原样出现的旧文字"))],
                                                 "content": ["type": "string", "description": .string(CoreLocalization.text("替换后的完整陈述"))]],
                                                required: ["old", "content"]),
                       source: .memory, effect: .write, writeKind: .modify, confirmation: .explicitDirectOtherwiseConfirm,
                       externallyExposable: true)
    }
    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let old = try Args.requiredString(a, "old")
        do { _ = try MemoryFolder.uniqueRange(of: old, in: memory.read(try MemoryFolder.fileName(a["file"]?.stringValue))) }
        catch { throw memoryError(error) }
        return ConfirmationPreview(target: "记忆「\(old.prefix(80))」",
                                   changes: ["改为：" + String(try Args.requiredString(a, "content").prefix(300))])
    }
    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        try await execute(a, requestID: "", origin: .launcher)
    }

    public func execute(_ a: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        let name: String
        let before: String
        let after: String
        do {
            name = try MemoryFolder.fileName(a["file"]?.stringValue)
            before = memory.read(name)
            let content = try Args.requiredString(a, "content")
            try memory.replace(try Args.requiredString(a, "old"), with: content, file: name, provenanceSource: origin.memorySource(for: content))
            after = memory.read(name)
        } catch { throw memoryError(error) }
        onMutation?()
        return AdapterOutput(
            output: [
                "corrected": true,
                "file": .string(name),
                "before": .string(before),
                "after": .string(after),
            ],
            targets: [TargetRef(kind: "memory", identifier: name)]
        )
    }
    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let name = output?.targets.first?.identifier, let content = a["content"]?.stringValue else { return nil }
        let current = memory.read(name)
        guard current.contains(MemoryLineKindParser.parse(MemoryExtractionSanitizer.unstamped(content)).body) else { return nil }
        var fields: [String: JSONValue] = [
            "corrected": true,
            "file": .string(name),
            "after": .string(current),
        ]
        if let before = output?.output["before"] {
            fields["before"] = before
        }
        return .object(fields)
    }
}

/// Removes the line the user asked Asky to forget from a memory file.
public struct MemoryForgetTool: ToolAdapter {
    let memory: MemoryFolder
    let onMutation: (@Sendable () -> Void)?
    public init(_ memory: MemoryFolder, onMutation: (@Sendable () -> Void)? = nil) {
        self.memory = memory
        self.onMutation = onMutation
    }
    public var definition: ToolDefinition {
        ToolDefinition(name: "memory_forget", summary: CoreLocalization.text("从记忆文件删除用户要求忘记的那一行"),
                       inputSchema: Args.schema(["file": fileProp,
                                                 "old": ["type": "string", "description": .string(CoreLocalization.text("该文件中原样出现的文字"))]],
                                                required: ["old"]),
                       source: .memory, effect: .write, writeKind: .delete, confirmation: .explicitDirectOtherwiseConfirm,
                       externallyExposable: true)
    }
    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let old = try Args.requiredString(a, "old")
        do { _ = try MemoryFolder.uniqueRange(of: old, in: memory.read(try MemoryFolder.fileName(a["file"]?.stringValue))) }
        catch { throw memoryError(error) }
        return ConfirmationPreview(target: "记忆「\(old.prefix(80))」", changes: ["删除这一行"])
    }
    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let name: String
        do {
            name = try MemoryFolder.fileName(a["file"]?.stringValue)
            try memory.remove(try Args.requiredString(a, "old"), file: name)
        } catch { throw memoryError(error) }
        onMutation?()
        return AdapterOutput(output: ["deleted": true], targets: [TargetRef(kind: "memory", identifier: name)])
    }
    public func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let name = output?.targets.first?.identifier, let old = a["old"]?.stringValue,
              !memory.read(name).contains(old.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return ["deleted": true]
    }
}

/// All native tool adapters, wired once by the App.
public struct NativeTools: Sendable {
    public let eventKit = EventKitBridge()
    public let contacts = ContactsBridge()
    public let chrome = ChromeBridge()
    public let notes: NotesBridge
    private let messagesEnabled: @Sendable () -> Bool
    private let contactsEnabled: @Sendable () -> Bool
    private let messagesDays: @Sendable () -> Int
    private let bookmarksLoader: @Sendable () throws -> [ChromeBookmark]
    private let builtin: AskyBuiltinToolsConfig?

    public init(notesFolders: @escaping @Sendable () -> [NotesFolder],
                messagesEnabled: @escaping @Sendable () -> Bool = { false },
                messagesDays: @escaping @Sendable () -> Int = { 3 },
                contactsEnabled: @escaping @Sendable () -> Bool = { false },
                bookmarksLoader: @escaping @Sendable () throws -> [ChromeBookmark] = { try ChromeBookmarkService.read() },
                builtin: AskyBuiltinToolsConfig? = nil) {
        self.messagesEnabled = messagesEnabled
        self.messagesDays = messagesDays
        self.contactsEnabled = contactsEnabled
        self.bookmarksLoader = bookmarksLoader
        self.builtin = builtin
        notes = NotesBridge(allowed: notesFolders)
    }

    public func adapters(memory: MemoryFolder?, onMemoryMutation: (@Sendable () -> Void)? = nil,
                         defaultSoulStyle: @escaping @Sendable () -> String = { "friendly" },
                         defaultCustomInstructions: @escaping @Sendable () -> String? = { nil },
                         onSoulMutation: (@Sendable () -> Void)? = nil) -> [any ToolAdapter] {
        var all: [any ToolAdapter] = [
            CalendarListTool(eventKit), CalendarSearchTool(eventKit), CalendarCreateTool(eventKit), CalendarUpdateTool(eventKit), CalendarDeleteTool(eventKit),
            RemindersListTool(eventKit), RemindersCreateTool(eventKit),
            NotesListFoldersTool(notes), NotesSearchTool(notes), NotesReadTool(notes), NotesCreateTool(notes), NotesAppendTool(notes),
            ContactsSearchTool(contacts), MessagesDraftTool(contacts),
            MessagesSearchTool(enabled: messagesEnabled, days: messagesDays, names: { [contacts, contactsEnabled] in
                contactsEnabled() ? contacts.nameIndex() : [:]
            }),
            ChromeListTabsTool(chrome), ChromeActivateTabTool(chrome),
            ChromeSearchBookmarksTool(loadBookmarks: bookmarksLoader), ChromeOpenURLTool(),
            ShortcutsListTool(), ShortcutsRunTool(), WebSearchTool(), WebReadPageTool(), MapsSearchPlacesTool(), MapsRoutesTool(),
            ApplicationMenuSearchTool(), ApplicationMenuClickTool(),
        ]
        if let builtin {
            all += builtin.adapters()
        }
        if let memory {
            all += [
                SoulUpdateTool(memory, currentStyle: defaultSoulStyle,
                               currentCustomInstructions: defaultCustomInstructions, onSoulMutation: onSoulMutation),
                MemoryReadTool(memory),
                MemorySearchTool(memory),
                MemorySaveTool(memory, onMutation: onMemoryMutation),
                MemoryCorrectTool(memory, onMutation: onMemoryMutation),
                MemoryForgetTool(memory, onMutation: onMemoryMutation),
            ] as [any ToolAdapter]
        }
        return all
    }

    public func register(into service: ToolService, memory: MemoryFolder?,
                         defaultSoulStyle: @escaping @Sendable () -> String = { "friendly" },
                         defaultCustomInstructions: @escaping @Sendable () -> String? = { nil },
                         onMemoryMutation: (@Sendable () -> Void)? = nil, onSoulMutation: (@Sendable () -> Void)? = nil) async {
        for a in adapters(memory: memory, onMemoryMutation: onMemoryMutation, defaultSoulStyle: defaultSoulStyle,
                          defaultCustomInstructions: defaultCustomInstructions, onSoulMutation: onSoulMutation) {
            await service.register(a)
        }
    }
}

private extension CallerOrigin {
    func memorySource(for content: String) -> String? {
        if case .mcp = self { return "mcp" }
        return MemoryWriteContext.current?.provenance(for: content)
    }
}
