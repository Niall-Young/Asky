import Foundation
import Contracts
import os
import SQLite3

// MARK: - Executions (dedupe + persistence of tool calls)

public struct ExecutionRecord: Sendable, Hashable {
    public var requestID: String
    public var tool: String
    public var argumentsDigest: String
    public var origin: String
    public var taskID: String?
    public var status: ExecutionStatus
    public var result: ExecutionResult?
    public var createdAt: Date
    public var updatedAt: Date

    public init(requestID: String, tool: String, argumentsDigest: String, origin: String, taskID: String?,
                status: ExecutionStatus, result: ExecutionResult?, createdAt: Date, updatedAt: Date) {
        self.requestID = requestID
        self.tool = tool
        self.argumentsDigest = argumentsDigest
        self.origin = origin
        self.taskID = taskID
        self.status = status
        self.result = result
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct ExecutionStore: Sendable {
    let db: Database
    public init(_ store: LocalStore) { db = store.db }

    init(database: Database) { db = database }

    public func records(requestIDs: Set<String>) throws -> [String: ExecutionRecord] {
        guard !requestIDs.isEmpty else { return [:] }
        let rows = try db.query("SELECT * FROM executions WHERE request_id IN (SELECT value FROM json_each(?))",
                                [JSONText.encode(requestIDs)])
        return Dictionary(uniqueKeysWithValues: rows.map(Self.decode).map { ($0.requestID, $0) })
    }

    public func record(requestID: String) -> ExecutionRecord? {
        (try? db.query("SELECT * FROM executions WHERE request_id = ?", [requestID]))?.first.map(Self.decode)
    }

    /// Most recent completed / in-flight execution with the same origin and digest inside `window` (for write dedupe).
    public func recent(digest: String, origin: String, within window: TimeInterval, now: Date = Date()) -> ExecutionRecord? {
        (try? db.query("""
            SELECT * FROM executions WHERE args_digest = ? AND origin = ? AND updated_at >= ?
              AND status IN ('completed','pendingVerification') ORDER BY updated_at DESC LIMIT 1
            """, [digest, origin, now.addingTimeInterval(-window)]))?.first.map(Self.decode)
    }

    public func upsert(_ r: ExecutionRecord) throws {
        try db.run("""
            INSERT INTO executions(request_id, tool, args_digest, origin, task_id, status, result, created_at, updated_at)
            VALUES(?,?,?,?,?,?,?,?,?)
            ON CONFLICT(request_id) DO UPDATE SET status = excluded.status, result = excluded.result,
              updated_at = excluded.updated_at
            """, [r.requestID, r.tool, r.argumentsDigest, r.origin, r.taskID, r.status.rawValue,
                  r.result.map { JSONText.encode($0) }, r.createdAt, r.updatedAt])
    }

    public func pendingVerification(limit: Int = 50) -> [ExecutionRecord] {
        ((try? db.query("SELECT * FROM executions WHERE status = 'pendingVerification' ORDER BY updated_at DESC LIMIT ?",
                        [limit])) ?? []).map(Self.decode)
    }

    /// Completed web_search / web_read_page outputs for the given origins, newest first.
    public func completedWebOutputs(origins: [String], limit: Int = 80) -> [(tool: String, output: JSONValue)] {
        let unique = Array(Set(origins.filter { !$0.isEmpty }))
        guard !unique.isEmpty, limit > 0 else { return [] }
        let placeholders = Array(repeating: "?", count: unique.count).joined(separator: ",")
        let sql = """
            SELECT tool, result FROM executions
            WHERE origin IN (\(placeholders))
              AND tool IN ('web_search', 'web_read_page')
              AND status = 'completed'
              AND result IS NOT NULL
            ORDER BY updated_at DESC LIMIT ?
            """
        var bindings: [(any SQLBindable)?] = unique
        bindings.append(limit)
        guard let rows = try? db.query(sql, bindings) else { return [] }
        return rows.compactMap { row in
            guard let tool = row.string("tool"),
                  let result = JSONText.decode(row.string("result"), as: ExecutionResult.self),
                  let output = result.output else { return nil }
            return (tool, output)
        }
    }

    static func decode(_ row: Row) -> ExecutionRecord {
        ExecutionRecord(requestID: row.string("request_id") ?? "", tool: row.string("tool") ?? "",
                        argumentsDigest: row.string("args_digest") ?? "", origin: row.string("origin") ?? "",
                        taskID: row.string("task_id"),
                        status: ExecutionStatus(rawValue: row.string("status") ?? "") ?? .failed,
                        result: JSONText.decode(row.string("result"), as: ExecutionResult.self),
                        createdAt: row.date("created_at") ?? .distantPast, updatedAt: row.date("updated_at") ?? .distantPast)
    }
}

// MARK: - Sources & activity

public struct SourceRecord: Sendable, Hashable {
    public var id: String
    public var kind: String
    public var title: String
    public var permissions: SourcePermissions
    public var createdAt: Date
    public init(id: String, kind: String, title: String, permissions: SourcePermissions, createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.title = title
        self.permissions = permissions
        self.createdAt = createdAt
    }
}

public struct SourceStore: Sendable {
    let db: Database
    public init(_ store: LocalStore) { db = store.db }

    public func upsert(_ s: SourceRecord) throws {
        try db.run("""
            INSERT INTO sources(id, kind, title, permissions, created_at) VALUES(?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, permissions = excluded.permissions
            """, [s.id, s.kind, s.title, s.permissions.rawValue, s.createdAt])
    }

    public func source(_ id: String) -> SourceRecord? {
        (try? db.query("SELECT * FROM sources WHERE id = ?", [id]))?.first.map {
            SourceRecord(id: $0.string("id") ?? "", kind: $0.string("kind") ?? "", title: $0.string("title") ?? "",
                         permissions: SourcePermissions(rawValue: $0.int("permissions") ?? 0),
                         createdAt: $0.date("created_at") ?? .distantPast)
        }
    }

    public func permissions(_ id: String) -> SourcePermissions {
        source(id)?.permissions ?? .none
    }

    public func isDeleted(_ id: String) -> Bool {
        ((try? db.scalarInt("SELECT COUNT(*) FROM deletion_markers WHERE source_id = ?", [id])) ?? 0) > 0
    }
}

public struct ActivityStore: Sendable {
    public static let retention: TimeInterval = 30 * 24 * 3600
    let db: Database
    public init(_ store: LocalStore) { db = store.db }

    public func append(kind: String, sourceID: String, text: String, now: Date = Date()) throws {
        try db.run("INSERT INTO activity(id, kind, source_id, text, created_at, expires_at) VALUES(?,?,?,?,?,?)",
                   [UUID().uuidString, kind, sourceID, text, now, now.addingTimeInterval(Self.retention)])
    }

    /// Expiry is not a deletion: derived memories keep their provenance and are not marked source-deleted.
    @discardableResult
    public func purgeExpired(now: Date = Date()) throws -> Int {
        try db.run("DELETE FROM activity WHERE expires_at < ?", [now])
    }

    public func count() -> Int { (try? db.scalarInt("SELECT COUNT(*) FROM activity")) ?? 0 }
}

// MARK: - Conversations & messages (display / search projection)

public struct ConversationSummary: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var runtimeSessionRef: String?
    public var updatedAt: Date
}

/// An explicitly selected excerpt or whole-message reply, retained with the user message.
public struct MessageQuote: Sendable, Hashable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable { case selection, reply }
    public var id: String
    public var sourceMessageID: String
    public var text: String
    public var kind: Kind
    /// Optional sub-target within `sourceMessageID` (e.g. `"link"`, `"result"`, `"file:<id>"`)
    /// so reply reveal jumps to and highlights the exact card that was replied to.
    public var sourceCardID: String?
    /// Optional structured context appended only to LLM prompt context (e.g. local file path/type),
    /// kept out of compact UI quote previews.
    public var contextDetail: String?

    public init(id: String = UUID().uuidString, sourceMessageID: String, text: String,
                kind: Kind = .selection, sourceCardID: String? = nil, contextDetail: String? = nil) {
        self.id = id
        self.sourceMessageID = sourceMessageID
        self.text = text
        self.kind = kind
        self.sourceCardID = sourceCardID
        self.contextDetail = contextDetail
    }

    private enum CodingKeys: String, CodingKey { case id, sourceMessageID, text, kind, sourceCardID, contextDetail }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        sourceMessageID = try values.decode(String.self, forKey: .sourceMessageID)
        text = try values.decode(String.self, forKey: .text)
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .selection
        sourceCardID = try values.decodeIfPresent(String.self, forKey: .sourceCardID)
        contextDetail = try values.decodeIfPresent(String.self, forKey: .contextDetail)
    }

    public static func contextText(_ quotes: [MessageQuote]) -> String {
        quotes.enumerated().map { index, quote in
            var body = quote.text
            if let detail = quote.contextDetail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                body += "\n" + detail
            }
            return "[\(quote.kind == .reply ? "回复" : "引用") \(index + 1)，来源消息 \(quote.sourceMessageID)]\n" + body
        }.joined(separator: "\n\n")
    }
}

/// A long pasted text snippet collapsed into an inline tag and retained with the user message.
public struct MessagePastedText: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var text: String

    public init(id: String = UUID().uuidString, text: String) {
        self.id = id
        self.text = text
    }

    public static func contextText(_ snippets: [MessagePastedText]) -> String {
        snippets.enumerated().map { index, snippet in
            "[粘贴文本 \(index + 1)，共 \(snippet.text.count) 字]\n" + snippet.text
        }.joined(separator: "\n\n")
    }
}

/// Ordered inline segments of a composed user message, keeping text and inline tags in exact position.
public enum MessageSegment: Sendable, Hashable, Codable {
    case text(String)
    case quote(id: String)
    case attachment(id: String)
    case pastedText(id: String)

    private enum CodingKeys: String, CodingKey { case type, value }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        let value = try container.decode(String.self, forKey: .value)
        switch type {
        case "text": self = .text(value)
        case "quote": self = .quote(id: value)
        case "attachment": self = .attachment(id: value)
        case "pastedText": self = .pastedText(id: value)
        default: self = .text(value)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value):
            try container.encode("text", forKey: .type)
            try container.encode(value, forKey: .value)
        case .quote(let id):
            try container.encode("quote", forKey: .type)
            try container.encode(id, forKey: .value)
        case .attachment(let id):
            try container.encode("attachment", forKey: .type)
            try container.encode(id, forKey: .value)
        case .pastedText(let id):
            try container.encode("pastedText", forKey: .type)
            try container.encode(id, forKey: .value)
        }
    }
}

/// Capability / module tag attached to a user message via `@` mention or Launcher handoff.
public struct MessageCapabilityTag: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var source: DataSourceID
    public var title: String
    public var pluginID: String?
    public var contextTitle: String?
    public var contextPayload: String?
    /// Insertion point in the plain message, excluding all mention glyphs. Older messages have no position.
    public var utf16Offset: Int?

    public init(
        id: String,
        source: DataSourceID,
        title: String,
        pluginID: String? = nil,
        contextTitle: String? = nil,
        contextPayload: String? = nil
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.pluginID = pluginID
        self.contextTitle = contextTitle
        self.contextPayload = contextPayload
    }

    public var badgeText: String {
        if let contextTitle, !contextTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(title) › \(contextTitle)"
        }
        return title
    }
}

/// Transcript presentation and user-selected context; no raw tool arguments or results.
public struct MessagePresentation: Sendable, Hashable, Codable {
    public var responseID: String?
    public var toolName: String?
    public var toolStatus: ExecutionStatus?
    public var toolError: String?
    public var needsPermissionSettings: Bool
    public var workSeconds: Int?
    public var completedAt: Date?
    /// Non-nil (including an empty dictionary) permanently marks a submitted form.
    public var submittedFormValues: [String: [String]]?
    public var quotes: [MessageQuote]?
    /// Long pasted text snippets collapsed into inline tags.
    public var pastedTexts: [MessagePastedText]?
    /// Ordered inline segments of a user message when composed with inline tags.
    public var segments: [MessageSegment]?
    /// The assistant's single emoji reaction, attached to the user message.
    public var agentReaction: String?
    /// The user's single emoji reaction, attached to an assistant message.
    public var userReaction: String?
    /// Per-card user emoji reactions keyed by card ID (e.g. `"link"`, `"result"`, `"file:<id>"`).
    public var cardReactions: [String: String]?
    /// Native capability result card derived from a completed tool execution.
    public var resultCard: ToolResultCard?
    /// Persisted file cards, including those from older conversations.
    public var generatedFiles: [GeneratedFileCard]?
    /// User-attached `@` capability / module tags for tool and context focus.
    public var capabilityTags: [MessageCapabilityTag]?

    public init(responseID: String? = nil, toolName: String? = nil, toolStatus: ExecutionStatus? = nil,
                toolError: String? = nil, needsPermissionSettings: Bool = false,
                workSeconds: Int? = nil, completedAt: Date? = nil,
                submittedFormValues: [String: [String]]? = nil, quotes: [MessageQuote]? = nil,
                pastedTexts: [MessagePastedText]? = nil, segments: [MessageSegment]? = nil,
                agentReaction: String? = nil, userReaction: String? = nil,
                cardReactions: [String: String]? = nil,
                resultCard: ToolResultCard? = nil,
                generatedFiles: [GeneratedFileCard]? = nil,
                capabilityTags: [MessageCapabilityTag]? = nil) {
        self.responseID = responseID
        self.toolName = toolName
        self.toolStatus = toolStatus
        self.toolError = toolError
        self.needsPermissionSettings = needsPermissionSettings
        self.workSeconds = workSeconds
        self.completedAt = completedAt
        self.submittedFormValues = submittedFormValues
        self.quotes = quotes
        self.pastedTexts = pastedTexts
        self.segments = segments
        self.agentReaction = agentReaction
        self.userReaction = userReaction
        self.cardReactions = cardReactions
        self.resultCard = resultCard
        self.generatedFiles = generatedFiles
        self.capabilityTags = capabilityTags
    }

    /// Serialize inline segments into prompt text with positional anchors matching attachments and context.
    public static func promptText(segments: [MessageSegment], quotes: [MessageQuote],
                                  attachments: [AttachmentRef], pastedTexts: [MessagePastedText]) -> String {
        let quoteIndex = Dictionary(uniqueKeysWithValues: quotes.enumerated().map { ($0.element.id, $0.offset + 1) })
        let quotesByID = Dictionary(uniqueKeysWithValues: quotes.map { ($0.id, $0) })
        let attachmentsByID = Dictionary(uniqueKeysWithValues: attachments.map { ($0.id, $0) })
        let pastedIndex = Dictionary(uniqueKeysWithValues: pastedTexts.enumerated().map { ($0.element.id, $0.offset + 1) })

        return segments.map { segment in
            switch segment {
            case .text(let value):
                return value
            case .quote(let id):
                guard let index = quoteIndex[id], let quote = quotesByID[id] else { return "" }
                return "[\(quote.kind == .reply ? "回复" : "引用") \(index)]"
            case .attachment(let id):
                guard let attachment = attachmentsByID[id] else { return "" }
                let name = URL(filePath: attachment.path).lastPathComponent
                let label = attachment.kind == .image ? "图片" : "附件"
                return "[\(label): \(name)]"
            case .pastedText(let id):
                guard let index = pastedIndex[id] else { return "" }
                return "[粘贴文本 \(index)]"
            }
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Plain text representation suitable for copying a sent user message.
    public static func copyableText(fallback: String, segments: [MessageSegment]?,
                                    quotes: [MessageQuote], attachments: [AttachmentRef],
                                    pastedTexts: [MessagePastedText]) -> String {
        guard let segments, !segments.isEmpty else { return fallback }
        let pastedByID = Dictionary(uniqueKeysWithValues: pastedTexts.map { ($0.id, $0) })
        let attachmentsByID = Dictionary(uniqueKeysWithValues: attachments.map { ($0.id, $0) })
        let quotesByID = Dictionary(uniqueKeysWithValues: quotes.map { ($0.id, $0) })
        let result = segments.map { segment in
            switch segment {
            case .text(let value):
                return value
            case .pastedText(let id):
                return pastedByID[id]?.text ?? ""
            case .attachment(let id):
                guard let attachment = attachmentsByID[id] else { return "" }
                return "[\(URL(filePath: attachment.path).lastPathComponent)]"
            case .quote(let id):
                guard let quote = quotesByID[id] else { return "" }
                let preview = quote.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return "「\(String(preview.prefix(40)))」"
            }
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? fallback : result
    }
}

public struct StoredMessage: Sendable, Hashable, Identifiable {
    public var id: String
    public var conversationID: String
    public var seq: Int
    public var role: String
    public var text: String
    public var createdAt: Date
    public var attachments: [AttachmentRef] = []
    public var presentation: MessagePresentation? = nil
}

/// Eligibility filters applied inside SQL, before `LIMIT`, so a bounded recall never spends its
/// rows on messages the caller would discard anyway (ineligible role, the current conversation,
/// or messages already present in the prompt). Filtering after `LIMIT` silently drops eligible
/// older history whenever newer rows happen to be ineligible.
public struct HistorySearchFilter: Sendable, Hashable {
    public var roles: Set<String>
    public var excludingConversationID: String?
    public var excludingMessageIDs: Set<String>

    public init(roles: Set<String> = [], excludingConversationID: String? = nil,
                excludingMessageIDs: Set<String> = []) {
        self.roles = roles
        self.excludingConversationID = excludingConversationID
        self.excludingMessageIDs = excludingMessageIDs
    }

    /// SQL predicates plus their bindings, in argument order. An empty filter keeps the original
    /// unfiltered search semantics.
    func predicates() -> (clauses: [String], args: [SQLBindable?]) {
        var clauses: [String] = []
        var args: [SQLBindable?] = []
        if !roles.isEmpty {
            clauses.append("m.role IN (SELECT value FROM json_each(?))")
            args.append(JSONText.encode(roles.sorted()))
        }
        if let excludingConversationID {
            clauses.append("m.conversation_id != ?")
            args.append(excludingConversationID)
        }
        if !excludingMessageIDs.isEmpty {
            // Splitting NOT IN clauses alone still counts every variable against one statement.
            // Bind one JSON array per batch, preserving exclusion before ORDER BY/LIMIT.
            let ids = Array(excludingMessageIDs)
            for start in stride(from: 0, to: ids.count, by: 400) {
                clauses.append("m.id NOT IN (SELECT value FROM json_each(?))")
                args.append(JSONText.encode(Array(ids[start...].prefix(400))))
            }
        }
        return (clauses, args)
    }
}

public struct ConversationStore: Sendable {
    let db: Database
    public init(_ store: LocalStore) { db = store.db }
    /// Reads through an already-open connection, e.g. an isolated background reader.
    public init(database: Database) { db = database }

    public func create(title: String, now: Date = Date()) throws -> String {
        let id = UUID().uuidString
        try db.run("INSERT INTO conversations(id, title, created_at, updated_at) VALUES(?,?,?,?)", [id, title, now, now])
        return id
    }

    public func setRuntimeSession(_ id: String, ref: String?) throws {
        try db.run("UPDATE conversations SET runtime_session_ref = ? WHERE id = ?", [ref, id])
    }

    @discardableResult
    public func append(conversationID: String, role: String, text: String, attachments: [AttachmentRef] = [], id: String = UUID().uuidString,
                       presentation: MessagePresentation? = nil, now: Date = Date()) throws -> StoredMessage {
        let attachmentJSON = String(decoding: try JSONEncoder().encode(attachments), as: UTF8.self)
        return try db.transaction {
            let seq = try db.scalarInt("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE conversation_id = ?", [conversationID])
            try db.run("INSERT INTO messages(id, conversation_id, seq, role, text, created_at, attachments_json, presentation_json) VALUES(?,?,?,?,?,?,?,?)",
                       [id, conversationID, seq, role, text, now, attachmentJSON, presentation.map(JSONText.encode)])
            try db.run("INSERT INTO messages_fts(rowid, id, conversation_id, text) SELECT rowid, id, conversation_id, text FROM messages WHERE id = ?", [id])
            try db.run("UPDATE conversations SET updated_at = ? WHERE id = ?", [now, conversationID])
            // Match the precision of the persisted Unix timestamp, including when this
            // message later reappears at a timeline page boundary.
            return StoredMessage(id: id, conversationID: conversationID, seq: seq, role: role, text: text,
                                 createdAt: Date(timeIntervalSince1970: now.timeIntervalSince1970),
                                 attachments: attachments, presentation: presentation)
        }
    }

    public func message(_ id: String, conversationID: String) -> StoredMessage? {
        (try? db.query("SELECT * FROM messages WHERE id = ? AND conversation_id = ?", [id, conversationID]))?
            .first.map(Self.decode)
    }

    /// Resolve a quoted message across the continuous timeline's storage segments.
    public func message(_ id: String) -> StoredMessage? {
        (try? db.query("SELECT * FROM messages WHERE id = ?", [id]))?.first.map(Self.decode)
    }

    public func messages(ids: Set<String>) throws -> [String: StoredMessage] {
        try messages(ids: ids, edge: [], conversationID: nil)
    }

    func messages(ids: Set<String>, edge: [String], conversationID: String?) throws -> [String: StoredMessage] {
        guard !ids.isEmpty || !edge.isEmpty else { return [:] }
        let rows = try db.query("""
            SELECT * FROM messages WHERE id IN (SELECT value FROM json_each(?))
            OR id = (
                SELECT e.value FROM json_each(?) e JOIN messages m ON m.id = e.value
                WHERE (? IS NULL OR m.conversation_id = ?) ORDER BY e.key LIMIT 1
            )
            """, [JSONText.encode(ids), JSONText.encode(edge), conversationID, conversationID])
        return Dictionary(uniqueKeysWithValues: rows.map(Self.decode).map { ($0.id, $0) })
    }

    public enum FormReplyError: Error { case unavailable, alreadySubmitted }

    /// Save the answer and consume its source form together, even across timeline segments.
    /// A failed append leaves the form available; deleting the reply never unlocks the source.
    public func appendFormReply(sourceID: String, sourceConversationID: String,
                                conversationID: String, text: String,
                                values: [String: [String]], quote: MessageQuote? = nil) throws -> StoredMessage {
        try db.transaction {
            guard let source = message(sourceID, conversationID: sourceConversationID),
                  source.role == "assistant" else { throw FormReplyError.unavailable }
            var presentation = source.presentation ?? MessagePresentation()
            guard presentation.submittedFormValues == nil else { throw FormReplyError.alreadySubmitted }
            presentation.submittedFormValues = values
            let reply = try append(conversationID: conversationID, role: "user", text: text,
                                   presentation: quote.map { MessagePresentation(quotes: [$0]) })
            try db.run("UPDATE messages SET presentation_json = ? WHERE id = ? AND conversation_id = ?",
                       [JSONText.encode(presentation), sourceID, sourceConversationID])
            return reply
        }
    }

    /// Update a recorded step without changing its ordering or duplicating its search entry.
    public func updateMessage(_ id: String, conversationID: String, text: String, presentation: MessagePresentation,
                              attachments: [AttachmentRef]? = nil) throws {
        try updateMessages([MessageUpdate(id: id, text: text, presentation: presentation, attachments: attachments)],
                           conversationID: conversationID)
    }

    public struct MessageUpdate: Sendable {
        let id: String
        let text: String?
        let presentation: MessagePresentation
        let attachments: [AttachmentRef]?

        /// nil leaves the original stored body (including protocol tags) or attachments intact.
        public init(id: String, text: String? = nil, presentation: MessagePresentation, attachments: [AttachmentRef]? = nil) {
            self.id = id
            self.text = text
            self.presentation = presentation
            self.attachments = attachments
        }
    }

    public func updateMessages(_ updates: [MessageUpdate], conversationID: String) throws {
        guard !updates.isEmpty else { return }
        let encoder = JSONEncoder()
        let encoded = try updates.map { update in
            let presentation = String(decoding: try encoder.encode(update.presentation), as: UTF8.self)
            let attachments = try update.attachments.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
            return (update, presentation, attachments)
        }
        try db.transaction {
            for (update, presentation, attachments) in encoded {
                try db.run("""
                    UPDATE messages SET presentation_json = ?, attachments_json = COALESCE(?, attachments_json)
                    WHERE id = ? AND conversation_id = ?
                    """, [presentation, attachments, update.id, conversationID])
                if let text = update.text,
                   try db.run("UPDATE messages SET text = ? WHERE id = ? AND conversation_id = ? AND text <> ?",
                              [text, update.id, conversationID, text]) > 0 {
                    try db.run("""
                        UPDATE messages_fts SET text = ?
                        WHERE rowid = (SELECT rowid FROM messages WHERE id = ? AND conversation_id = ?)
                        """, [text, update.id, conversationID])
                }
            }
        }
    }

    public func list(limit: Int, before: Date? = nil) -> [ConversationSummary] {
        let rows = (try? db.query("""
            SELECT id, title, runtime_session_ref, updated_at FROM conversations
            WHERE updated_at < ? ORDER BY updated_at DESC LIMIT ?
            """, [before ?? .distantFuture, limit])) ?? []
        return rows.map {
            ConversationSummary(id: $0.string("id") ?? "", title: $0.string("title") ?? "",
                                runtimeSessionRef: $0.string("runtime_session_ref"), updatedAt: $0.date("updated_at") ?? .distantPast)
        }
    }

    public func responseMessages(conversationID: String, responseID: String) -> [StoredMessage] {
        let rows = (try? db.query("""
            SELECT * FROM messages WHERE conversation_id = ? AND role IN ('tool','notice','assistant')
              AND json_extract(presentation_json, '$.responseID') = ? ORDER BY seq
            """, [conversationID, responseID])) ?? []
        return rows.map(Self.decode)
    }

    /// Page of messages ending before `beforeSeq` (newest page when nil), returned in ascending order.
    public func messages(conversationID: String, limit: Int, beforeSeq: Int? = nil, dialogueOnly: Bool = false) -> [StoredMessage] {
        (try? readMessages(conversationID: conversationID, limit: limit, beforeSeq: beforeSeq, dialogueOnly: dialogueOnly)) ?? []
    }

    func readMessages(conversationID: String, limit: Int, beforeSeq: Int? = nil, dialogueOnly: Bool = false) throws -> [StoredMessage] {
        let roleFilter = dialogueOnly ? "AND role IN ('user', 'assistant')" : ""
        let rows = try db.query("""
            SELECT * FROM messages WHERE conversation_id = ? AND seq < ? \(roleFilter) ORDER BY seq DESC LIMIT ?
            """, [conversationID, beforeSeq ?? Int.max, limit])
        return rows.reversed().map(Self.decode)
    }

    /// Keyword recall, newest first. Tokens shorter than 3 characters cannot use the trigram index
    /// and fall back to a full `LIKE` scan; callers that must stay responsive run this off the main
    /// actor. `filter` is applied before `LIMIT`, so ineligible rows never consume the result budget.
    public func search(_ text: String, limit: Int = 20,
                       filter: HistorySearchFilter = HistorySearchFilter()) -> [StoredMessage] {
        let tokens = FTSQuery.tokens(text)
        guard !tokens.isEmpty, limit > 0 else { return [] }
        var args: [SQLBindable?] = []
        var conditions: [String] = []
        let indexed = FTSQuery.canUseIndex(tokens)
        if indexed {
            conditions.append("messages_fts MATCH ?")
            args.append(FTSQuery.match(tokens))
        } else {
            for token in tokens {
                conditions.append("m.text LIKE ? ESCAPE '\\'")
                args.append(FTSQuery.likePattern(token))
            }
        }
        let (clauses, filterArgs) = filter.predicates()
        conditions.append(contentsOf: clauses)
        args.append(contentsOf: filterArgs)
        args.append(limit)
        let source = indexed ? "messages_fts f JOIN messages m ON m.rowid = f.rowid" : "messages m"
        let rows = (try? db.query("""
            SELECT m.* FROM \(source) WHERE \(conditions.joined(separator: " AND "))
            ORDER BY m.created_at DESC LIMIT ?
            """, args)) ?? []
        return rows.map(Self.decode)
    }

    /// Keyword recall through an isolated read connection when the store is file-backed, so a long
    /// short-token `LIKE` scan never holds the lock the main thread needs for its own reads and
    /// writes. In-memory stores have no second connection and fall back to the shared one.
    public func searchIsolated(_ text: String, limit: Int = 20,
                               filter: HistorySearchFilter = HistorySearchFilter()) -> [StoredMessage] {
        guard let reader = db.isolatedReader() else {
            return search(text, limit: limit, filter: filter)
        }
        return ConversationStore(database: reader).search(text, limit: limit, filter: filter)
    }

    /// Subset of `ids` that still exists, so a recall computed on an isolated snapshot never
    /// resurrects rows deleted while the background read was running.
    public func existingMessageIDs(_ ids: [String]) -> Set<String> {
        var found = Set<String>()
        for start in stride(from: 0, to: ids.count, by: 400) {
            let batch = ids[start...].prefix(400)
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let rows = (try? db.query("SELECT id FROM messages WHERE id IN (\(placeholders))",
                                      batch.map { $0 as SQLBindable? })) ?? []
            found.formUnion(rows.compactMap { $0.string("id") })
        }
        return found
    }

    /// Global transcript projection; IDs remain owned by their original storage segment.
    public func timeline(limit: Int = 40, before: StoredMessage? = nil) -> [StoredMessage] {
        (try? readTimeline(limit: limit, before: before)) ?? []
    }

    func readTimeline(limit: Int = 40, before: StoredMessage? = nil) throws -> [StoredMessage] {
        let rows = try db.query("""
            SELECT * FROM messages WHERE created_at < ? OR
              (created_at = ? AND id < ?) ORDER BY created_at DESC, id DESC LIMIT ?
            """, [before?.createdAt ?? .distantFuture, before?.createdAt ?? .distantFuture,
                   before?.id ?? "", limit])
        return rows.reversed().map(Self.decode)
    }

    public static let historyAnchorSettingKey = "agent.historyAnchorMessageID"
    public static let historyRolloverSummarySettingKey = "agent.historyRolloverSummary"
    public static let historyRolloverPendingFromKey = "agent.historyRolloverPendingFromMessageID"
    public static let historyRolloverSummarizedAnchorKey = "agent.historyRolloverSummarizedAnchorID"

    /// Clears any cached rolling summary state (e.g. after deleting history).
    public static func clearRollingSummary(in store: LocalStore) {
        store.setSetting(historyRolloverSummarySettingKey, nil)
        store.setSetting(summarySourcesKey, nil)
        store.setSetting(historyRolloverPendingFromKey, nil)
        store.setSetting(historyRolloverSummarizedAnchorKey, nil)
    }

    /// UTF-8 byte cost used to bound history context snippets.
    public static func contextByteCount(_ message: StoredMessage) -> Int {
        message.text.utf8.count + MessageQuote.contextText(message.presentation?.quotes ?? []).utf8.count
    }

    /// Most recent user/assistant messages across the global timeline in chronological order.
    public func recentDialogue(limit: Int = 80) -> [StoredMessage] {
        let rows = (try? db.query("""
            SELECT * FROM messages WHERE role IN ('user', 'assistant')
            ORDER BY created_at DESC, id DESC LIMIT ?
            """, [limit])) ?? []
        return rows.reversed().map(Self.decode)
    }

    /// Chronological user/assistant messages starting at and including `anchor`.
    public func dialogue(from anchor: StoredMessage, limit: Int = 200) -> [StoredMessage] {
        let rows = (try? db.query("""
            SELECT * FROM messages WHERE role IN ('user', 'assistant')
              AND (created_at > ? OR (created_at = ? AND id >= ?))
            ORDER BY created_at ASC, id ASC LIMIT ?
            """, [anchor.createdAt, anchor.createdAt, anchor.id, limit])) ?? []
        return rows.map(Self.decode)
    }

    /// Chronological user/assistant messages from `start` (inclusive) up to `end` (exclusive).
    public func dialogue(from start: StoredMessage, before end: StoredMessage, limit: Int = 200) -> [StoredMessage] {
        let rows = (try? db.query("""
            SELECT * FROM messages WHERE role IN ('user', 'assistant')
              AND (created_at > ? OR (created_at = ? AND id >= ?))
              AND (created_at < ? OR (created_at = ? AND id < ?))
            ORDER BY created_at ASC, id ASC LIMIT ?
            """, [start.createdAt, start.createdAt, start.id, end.createdAt, end.createdAt, end.id, limit])) ?? []
        return rows.map(Self.decode)
    }

    /// Append-only history window for prompt prefix caching.
    /// Keeps the starting anchor fixed across consecutive turns until the window exceeds `maxBytes`
    /// or `maxMessages`, then rolls the anchor forward in one batch to leave headroom for future appends.
    public func anchoredDialogue(
        in store: LocalStore,
        maxBytes: Int = 40_000,
        rolloverBytes: Int = 20_000,
        maxMessages: Int = 80,
        rolloverMessages: Int = 40
    ) -> [StoredMessage] {
        let previousAnchorID = store.setting(Self.historyAnchorSettingKey)
        if let anchorID = previousAnchorID,
           let anchor = message(anchorID),
           anchor.role == "user" || anchor.role == "assistant" {
            let current = dialogue(from: anchor, limit: maxMessages + 1)
            let bytes = current.reduce(0) { $0 + Self.contextByteCount($1) }
            if !current.isEmpty, current.count <= maxMessages, bytes <= maxBytes {
                return current
            }
        }
        let recent = recentDialogue(limit: maxMessages)
        var selected: [StoredMessage] = []
        var bytes = 0
        for item in recent.reversed() {
            let size = Self.contextByteCount(item)
            if selected.isEmpty {
                guard size <= maxBytes else { continue }
                selected.append(item)
                bytes += size
            } else if selected.count < rolloverMessages, bytes + size <= rolloverBytes {
                selected.append(item)
                bytes += size
            } else {
                break
            }
        }
        selected.reverse()
        let newAnchorID = selected.first?.id
        store.setSetting(Self.historyAnchorSettingKey, newAnchorID)
        if let newAnchorID {
            if let previousAnchorID, previousAnchorID != newAnchorID,
               store.setting(Self.historyRolloverPendingFromKey) == nil {
                store.setSetting(Self.historyRolloverPendingFromKey, previousAnchorID)
            }
        } else {
            Self.clearRollingSummary(in: store)
        }
        return selected
    }

    /// Adjacent newer page, including presentation-only records, in transcript order.
    public func newerMessages(conversationID: String, afterSeq: Int, limit: Int) -> [StoredMessage] {
        (try? readNewerMessages(conversationID: conversationID, afterSeq: afterSeq, limit: limit)) ?? []
    }

    func readNewerMessages(conversationID: String, afterSeq: Int, limit: Int) throws -> [StoredMessage] {
        try db.query("SELECT * FROM messages WHERE conversation_id = ? AND seq > ? ORDER BY seq ASC LIMIT ?",
                       [conversationID, afterSeq, limit]).map(Self.decode)
    }

    public func newerTimeline(after: StoredMessage, limit: Int = 40) -> [StoredMessage] {
        (try? readNewerTimeline(after: after, limit: limit)) ?? []
    }

    func readNewerTimeline(after: StoredMessage, limit: Int = 40) throws -> [StoredMessage] {
        try db.query("""
            SELECT * FROM messages WHERE created_at > ? OR
              (created_at = ? AND id > ?) ORDER BY created_at ASC, id ASC LIMIT ?
            """, [after.createdAt, after.createdAt, after.id, limit]).map(Self.decode)
    }

    public func after(conversationID: String, seq: Int, limit: Int) -> [StoredMessage] {
        ((try? db.query("SELECT * FROM messages WHERE conversation_id = ? AND seq > ? AND role IN ('user','assistant','tool') ORDER BY seq LIMIT ?",
                       [conversationID, seq, limit])) ?? []).map(Self.decode)
    }

    public func delete(_ id: String) throws {
        try db.transaction {
            try db.run("DELETE FROM messages_fts WHERE rowid IN (SELECT rowid FROM messages WHERE conversation_id = ?)", [id])
            try db.run("DELETE FROM conversations WHERE id = ?", [id])
        }
    }

    static func decode(_ r: Row) -> StoredMessage {
        let rawAttachments = r.string("attachments_json") ?? "[]"
        let attachments: [AttachmentRef] = (rawAttachments == "[]" || rawAttachments.isEmpty)
            ? []
            : ((try? JSONDecoder().decode([AttachmentRef].self, from: Data(rawAttachments.utf8))) ?? [])
        return StoredMessage(id: r.string("id") ?? "", conversationID: r.string("conversation_id") ?? "", seq: r.int("seq") ?? 0,
                             role: r.string("role") ?? "", text: r.string("text") ?? "", createdAt: r.date("created_at") ?? .distantPast,
                             attachments: attachments,
                             presentation: JSONText.decode(r.string("presentation_json"), as: MessagePresentation.self))
    }
}

// MARK: - Clipboard history

public enum ClipboardKind: String, Sendable, Codable {
    case text, image, file
}

public struct ClipboardItem: Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: ClipboardKind
    public var text: String?
    /// Locally recognized text extracted from image records for search (`nil` = pending, `""` = none found).
    public var ocrText: String?
    public var filePath: String?
    /// Original file references; never owned or deleted by clipboard history.
    public var filePaths: [String]
    public var thumbPath: String?
    public var byteSize: Int
    public var sourceApp: String?
    public var sourceBundleID: String?
    public var pinned: Bool
    public var contentHash: String
    public var createdAt: Date

    /// A list projection must never be used as a copy, paste, or drag payload.
    public private(set) var isTextPreview = false

    public func previewingText(_ preview: String) -> Self {
        guard kind == .text else { return self }
        var result = self
        result.text = preview
        result.isTextPreview = true
        return result
    }

    public func original(in store: ClipboardStore) -> Self? {
        guard isTextPreview else { return self }
        guard let value = store.item(id: id), value.kind == kind, value.contentHash == contentHash,
              value.createdAt > Date().addingTimeInterval(-store.retentionInterval) else { return nil }
        return value
    }

    private static let imageTitleFormatter: OSAllocatedUnfairLock<DateFormatter> = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy_MM_dd_HH_mm_ss"
        return OSAllocatedUnfairLock(initialState: formatter)
    }()

    /// Image display name based on the record's copy time in the current time zone.
    public var imageTitle: String {
        Self.imageTitleFormatter.withLock { formatter in
            formatter.timeZone = .autoupdatingCurrent
            return formatter.string(from: createdAt)
        }
    }

    public init(id: String = UUID().uuidString, kind: ClipboardKind, text: String? = nil, ocrText: String? = nil,
                filePath: String? = nil, thumbPath: String? = nil, filePaths: [String] = [], byteSize: Int,
                sourceApp: String? = nil, sourceBundleID: String? = nil,
                pinned: Bool = false, contentHash: String, createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.text = text
        self.ocrText = ocrText
        self.filePath = filePath
        self.thumbPath = thumbPath
        self.filePaths = filePaths.isEmpty && kind == .file ? filePath.map { [$0] } ?? [] : filePaths
        self.byteSize = byteSize
        self.sourceApp = sourceApp
        self.sourceBundleID = sourceBundleID
        self.pinned = pinned
        self.contentHash = contentHash
        self.createdAt = createdAt
    }
}

public enum ClipboardRetention: Int, Codable, CaseIterable, Sendable {
    case eightHours = 8, oneDay = 24, threeDays = 72, sevenDays = 168, thirtyDays = 720
    public var interval: TimeInterval { TimeInterval(rawValue) * 3600 }
}

/// What `ClipboardStore.insert` did with the item, so callers that already wrote owned files
/// (clipboard image originals and thumbnails) know whether the database adopted them.
public enum ClipboardInsertOutcome: Sendable, Equatable {
    /// A new row was created; the item's own `id` and owned paths are now referenced by the database.
    case inserted
    /// An existing row with the same content hash was bumped instead; its `id` and owned paths stay authoritative.
    case deduplicated(existingID: String)
}

/// What `ClipboardStore.adoptImageAssets` did with the assets a duplicate copy just wrote.
public enum ClipboardAssetAdoption: Sendable, Equatable {
    /// Nothing from that write was adopted: the row is gone, is not an image, or already points at
    /// usable assets. The caller must release every file it wrote.
    case none
    /// The row now points at the reported paths. The caller must release any other file it wrote and
    /// remove the superseded paths.
    case adopted(filePath: String, thumbPath: String?, superseded: [String])
}

public struct ClipboardStore: Sendable {
    public static let retention: TimeInterval = 3 * 24 * 3600
    public static let byteBudget = 200 * 1024 * 1024
    let db: Database
    public let retentionInterval: TimeInterval
    public init(_ store: LocalStore, retention: ClipboardRetention = .threeDays) {
        db = store.db
        retentionInterval = retention.interval
    }

    private func bump(_ existing: String, with item: ClipboardItem) throws {
        if !item.filePaths.isEmpty {
            try db.run("UPDATE clipboard SET created_at = ?, source_app = ?, source_bundle_id = ?, file_paths_json = ? WHERE id = ?",
                       [item.createdAt, item.sourceApp, item.sourceBundleID, JSONText.encode(item.filePaths), existing])
        } else {
            try db.run("UPDATE clipboard SET created_at = ?, source_app = ?, source_bundle_id = ? WHERE id = ?",
                       [item.createdAt, item.sourceApp, item.sourceBundleID, existing])
        }
    }

    /// A hit owns both the original and any recorded thumbnail. A miss must still go
    /// through insert/adoption to repair missing assets or handle a racing writer.
    public func touchImageIfAvailable(_ item: ClipboardItem) throws -> Bool {
        guard item.kind == .image else { return false }
        return try db.transaction {
            guard let row = try db.query("""
                SELECT id, kind, file_path, thumb_path FROM clipboard
                WHERE content_hash = ? ORDER BY created_at DESC, id DESC LIMIT 1
                """, [item.contentHash]).first,
                row.string("kind") == ClipboardKind.image.rawValue,
                let id = row.string("id"), let path = row.string("file_path"),
                FileManager.default.isReadableFile(atPath: path) else { return false }
            if let thumb = row.string("thumb_path"), !FileManager.default.isReadableFile(atPath: thumb) {
                return false
            }
            try bump(id, with: item)
            return true
        }
    }

    /// Import only text. Replacement leaves file and image records and their owned assets intact.
    public func importText(_ items: [ClipboardItem], replacing: Bool) throws -> Int {
        try db.transaction {
            if replacing {
                let rows = try db.query("SELECT id FROM clipboard WHERE kind = ?", [ClipboardKind.text.rawValue])
                try delete(ids: rows.compactMap { $0.string("id") })
            }
            var count = 0
            for item in items where item.kind == .text {
                if !replacing, try db.scalarInt("SELECT COUNT(*) FROM clipboard WHERE content_hash = ?", [item.contentHash]) > 0 {
                    continue
                }
                try insert(item)
                count += 1
            }
            return count
        }
    }

    /// Inserts, or bumps the existing row with the same content hash to the top.
    /// Reports which row survived so callers can release owned files the database did not adopt.
    @discardableResult
    public func insert(_ item: ClipboardItem) throws -> ClipboardInsertOutcome {
        try db.transaction {
            // Newest row wins deterministically, so a re-copy never bumps a stale duplicate that lost its assets.
            if let existingRow = try db.query("SELECT id, text, ocr_text FROM clipboard WHERE content_hash = ? ORDER BY created_at DESC, id DESC LIMIT 1", [item.contentHash]).first,
               let existing = existingRow.string("id") {
                try bump(existing, with: item)
                if existingRow.string("ocr_text") == nil, let ocrText = item.ocrText {
                    try db.run("UPDATE clipboard SET ocr_text = ? WHERE id = ?", [ocrText, existing])
                    try rebuildFTS(id: existing, text: existingRow.string("text"), ocrText: ocrText)
                }
                return .deduplicated(existingID: existing)
            }
            try db.run("""
                INSERT INTO clipboard(id, kind, text, ocr_text, file_path, thumb_path, byte_size, source_app, source_bundle_id, pinned, content_hash, created_at, file_paths_json)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, [item.id, item.kind.rawValue, item.text, item.ocrText, item.filePath, item.thumbPath, item.byteSize, item.sourceApp,
                      item.sourceBundleID, item.pinned, item.contentHash, item.createdAt, JSONText.encode(item.filePaths)])
            if let indexed = Self.indexedText(text: item.text, ocrText: item.ocrText) {
                try db.run("INSERT INTO clipboard_fts(rowid, id, text) SELECT rowid, id, ? FROM clipboard WHERE id = ?", [indexed, item.id])
            }
            return .inserted
        }
    }

    /// Decides which freshly written assets a deduplicated image row should keep and repoints it in a
    /// single transaction. Reading and updating cannot be split by a concurrent clear, expiry or
    /// re-copy, so a row that disappeared reports `.none` instead of leaving the caller's files
    /// orphaned, and a row that was repointed meanwhile is never sent back to a path it no longer has.
    /// Superseded paths another row still references are never reported for removal.
    @discardableResult
    public func adoptImageAssets(id: String, original: String, thumb: String?, byteSize: Int) throws -> ClipboardAssetAdoption {
        try db.transaction {
            guard let row = try db.query("SELECT kind, file_path, thumb_path FROM clipboard WHERE id = ? LIMIT 1", [id]).first,
                  row.string("kind") == ClipboardKind.image.rawValue else { return .none }
            let storedOriginal = row.string("file_path")
            let storedThumb = row.string("thumb_path")
            let originalUsable = storedOriginal.map { FileManager.default.isReadableFile(atPath: $0) } ?? false
            let thumbUsable = storedThumb.map { FileManager.default.isReadableFile(atPath: $0) } ?? false
            let filePath = originalUsable ? (storedOriginal ?? original) : original
            let thumbPath = thumbUsable ? storedThumb : thumb
            guard filePath != storedOriginal || thumbPath != storedThumb else { return .none }
            let adopted = Set([filePath, thumbPath].compactMap { $0 })
            let candidates = [storedOriginal, storedThumb].compactMap { $0 }.filter { !adopted.contains($0) }
            try db.run("UPDATE clipboard SET file_path = ?, thumb_path = ?, byte_size = ? WHERE id = ?",
                       [filePath, thumbPath, byteSize, id])
            let superseded = try candidates.filter { path in
                try db.query("SELECT 1 FROM clipboard WHERE id != ? AND (file_path = ? OR thumb_path = ?) LIMIT 1",
                             [id, path, path]).isEmpty
            }
            return .adopted(filePath: filePath, thumbPath: thumbPath, superseded: superseded)
        }
    }

    /// Saves recognized OCR text for an image record and refreshes its full-text search entry.
    public func updateOCRText(_ ocrText: String, for id: String) throws {
        try db.transaction {
            guard let row = try db.query("SELECT text FROM clipboard WHERE id = ? LIMIT 1", [id]).first else { return }
            try db.run("UPDATE clipboard SET ocr_text = ? WHERE id = ?", [ocrText, id])
            try rebuildFTS(id: id, text: row.string("text"), ocrText: ocrText)
        }
    }

    /// Non-expired image records that have not yet been processed by local OCR, newest first.
    public func imagesNeedingOCR(limit: Int = 50, now: Date = Date()) -> [ClipboardItem] {
        guard limit > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-retentionInterval)
        return ((try? db.query("""
            SELECT * FROM clipboard
            WHERE kind = 'image' AND ocr_text IS NULL AND created_at > ?
            ORDER BY created_at DESC, id DESC LIMIT ?
            """, [cutoff, limit])) ?? []).map(Self.decode)
    }

    private func rebuildFTS(id: String, text: String?, ocrText: String?) throws {
        try db.run("DELETE FROM clipboard_fts WHERE rowid IN (SELECT rowid FROM clipboard WHERE id = ?)", [id])
        if let indexed = Self.indexedText(text: text, ocrText: ocrText) {
            try db.run("INSERT INTO clipboard_fts(rowid, id, text) SELECT rowid, id, ? FROM clipboard WHERE id = ?", [indexed, id])
        }
    }

    private static let maxFTSIndexedCharacters = 65_536

    private static func indexedText(text: String?, ocrText: String?) -> String? {
        let parts = [text, ocrText].compactMap { $0 }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        let joined = parts.joined(separator: "\n")
        return joined.count > maxFTSIndexedCharacters ? String(joined.prefix(maxFTSIndexedCharacters)) : joined
    }

    public func item(id: String) -> ClipboardItem? {
        (try? db.query("SELECT * FROM clipboard WHERE id = ? LIMIT 1", [id]).first).map(Self.decode)
    }

    public func recent(limit: Int, before: Date? = nil, offset: Int = 0) -> [ClipboardItem] {
        ((try? db.query("SELECT * FROM clipboard WHERE created_at < ? ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
                        [before ?? .distantFuture, limit, max(0, offset)])) ?? []).map(Self.decode)
    }

    public var changeRevision: Int { (try? db.query("SELECT total_changes() AS revision"))?.first?.int("revision") ?? 0 }

    /// Text offsets ignore images and files. Avoid loading every intervening clip for a deep lookup.
    public func textClip(at offset: Int) -> String? {
        guard offset >= 0 else { return nil }
        let cutoff = Date().addingTimeInterval(-retentionInterval)
        let rows = try? db.query("""
            SELECT text FROM clipboard WHERE kind = ? AND text IS NOT NULL AND created_at > ?
            ORDER BY created_at DESC, id DESC LIMIT 1 OFFSET ?
            """, [ClipboardKind.text.rawValue, cutoff, offset])
        return rows?.first?.string("text")
    }

    /// Stable keyset pages; new captures do not shift an older page's boundary.
    public func page(limit: Int, before: ClipboardItem? = nil) -> [ClipboardItem] {
        page(limit: limit, before: before, using: db)
    }

    /// Keyset paging over an isolated WAL reader so background scans never contend on the primary write lock.
    public func pageIsolated(limit: Int, before: ClipboardItem? = nil) -> [ClipboardItem] {
        page(limit: limit, before: before, using: db.isolatedReader() ?? db)
    }

    private func page(limit: Int, before: ClipboardItem? = nil, using connection: Database) -> [ClipboardItem] {
        let cutoff = Date().addingTimeInterval(-retentionInterval)
        let boundary = before == nil ? "" : " AND (created_at, id) < (?, ?)"
        var arguments: [any SQLBindable] = [cutoff]
        if let before { arguments += [before.createdAt, before.id] }
        arguments.append(limit)
        let sql = """
            SELECT id, kind, text, ocr_text, file_path, thumb_path, file_paths_json,
                   byte_size, source_app, source_bundle_id, pinned, content_hash, created_at
            FROM clipboard WHERE created_at > ?
            """ + boundary + " ORDER BY created_at DESC, id DESC LIMIT ?"
        return (try? connection.mapRows(sql, arguments) { stmt in
            func string(_ index: Int32) -> String? {
                Database.columnText(stmt, index)
            }
            return ClipboardItem(id: string(0) ?? "", kind: ClipboardKind(rawValue: string(1) ?? "") ?? .text,
                                 text: string(2), ocrText: string(3), filePath: string(4), thumbPath: string(5),
                                 filePaths: Self.decodePaths(string(6)), byteSize: Int(sqlite3_column_int64(stmt, 7)),
                                 sourceApp: string(8), sourceBundleID: string(9), pinned: sqlite3_column_int(stmt, 10) == 1,
                                 contentHash: string(11) ?? "", createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12)))
        }) ?? []
    }

    public func search(_ text: String, limit: Int = 20) -> [ClipboardItem] {
        search(text, limit: limit, using: db)
    }

    /// Runs clipboard search (including 1-2 char LIKE fallback scans) on an isolated WAL reader
    /// so background searches never hold the primary SQLite connection lock.
    public func searchIsolated(_ text: String, limit: Int = 20) -> [ClipboardItem] {
        search(text, limit: limit, using: db.isolatedReader() ?? db)
    }

    private func search(_ text: String, limit: Int, using connection: Database) -> [ClipboardItem] {
        guard limit > 0 else { return [] }
        let limit = min(limit, 1000)
        let cutoff = Date().addingTimeInterval(-retentionInterval)
        let tokens = FTSQuery.tokens(text)
        guard !tokens.isEmpty else { return page(limit: limit, using: connection) }
        // Match image names before limiting results, including records without stored text.
        // Keep the existing localized type keywords searchable as well.
        let matchesImageTitle = ["图片", "Image"].contains { title in
            tokens.allSatisfy { title.localizedCaseInsensitiveContains($0) }
        }
        let imageNameClause = tokens.map { _ in
            "strftime('%Y_%m_%d_%H_%M_%S', CAST(c.created_at AS INTEGER), 'unixepoch', 'localtime') LIKE ? ESCAPE '\\'"
        }.joined(separator: " AND ")
        let imageNameArguments = tokens.map { FTSQuery.likePattern($0) }
        let rows: [Row]
        if FTSQuery.canUseIndex(tokens) {
            rows = (try? connection.query("""
                SELECT * FROM (
                    SELECT c.* FROM clipboard c
                    INNER JOIN clipboard_fts f ON f.rowid = c.rowid
                    WHERE clipboard_fts MATCH ? AND c.created_at > ?
                    UNION
                    SELECT c.* FROM clipboard c
                    WHERE c.created_at > ? AND c.kind = 'image' AND (? OR (\(imageNameClause)))
                )
                ORDER BY created_at DESC LIMIT ?
                """, [FTSQuery.match(tokens), cutoff, cutoff, matchesImageTitle] + imageNameArguments + [limit])) ?? []
        } else {
            let clause = tokens.map { _ in "(text LIKE ? ESCAPE '\\' OR ocr_text LIKE ? ESCAPE '\\')" }.joined(separator: " AND ")
            let likeArgs = tokens.flatMap { token -> [String] in
                let pattern = FTSQuery.likePattern(token)
                return [pattern, pattern]
            }
            rows = (try? connection.query("""
                SELECT c.* FROM clipboard c WHERE c.created_at > ? AND ((\(clause))
                    OR (c.kind = 'image' AND (? OR (\(imageNameClause))))
                ) ORDER BY created_at DESC, id DESC LIMIT ?
                """, [cutoff] + likeArgs + [matchesImageTitle] + imageNameArguments + [limit])) ?? []
        }
        return rows.map(Self.decode)
    }

    /// Read only the identity and revision of each row for a confirmed clear.
    package struct ClearCandidate: Equatable, Sendable {
        let id: String
        let hash: String
        let date: Date
        let pinned: Bool
    }

    package func clearCandidates() throws -> [ClearCandidate] {
        try db.query("SELECT id, content_hash, created_at, pinned FROM clipboard ORDER BY id").map {
            ClearCandidate(id: $0.string("id") ?? "", hash: $0.string("content_hash") ?? "",
                           date: $0.date("created_at") ?? .distantPast, pinned: $0.bool("pinned"))
        }
    }

    package func deleteMatching(_ expected: [ClearCandidate]) throws -> [String]? {
        try db.transaction {
            guard try clearCandidates() == expected else { return nil }
            return try delete(ids: expected.map(\.id))
        }
    }

    /// Deletes rows and returns the file paths the caller must remove from disk.
    @discardableResult
    public func delete(ids: [String]) throws -> [String] {
        guard !ids.isEmpty else { return [] }
        return try db.transaction {
            var paths: [String] = []
            // SQLite binds up to 999+ host parameters per statement; chunk at 256 to stay bounded.
            let chunkSize = 256
            var start = 0
            while start < ids.count {
                let end = min(start + chunkSize, ids.count)
                let slice = Array(ids[start..<end])
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let bindings: [(any SQLBindable)?] = slice
                let rows = try db.query(
                    "SELECT file_path, thumb_path FROM clipboard WHERE kind = 'image' AND id IN (\(placeholders))",
                    bindings
                )
                var candidatePaths: [String] = []
                for r in rows {
                    if let file = r.string("file_path") { candidatePaths.append(file) }
                    if let thumb = r.string("thumb_path") { candidatePaths.append(thumb) }
                }
                try db.run("DELETE FROM clipboard_fts WHERE rowid IN (SELECT rowid FROM clipboard WHERE id IN (\(placeholders)))", bindings)
                try db.run("DELETE FROM clipboard WHERE id IN (\(placeholders))", bindings)
                for path in candidatePaths {
                    let stillReferenced = try db.scalarInt(
                        "SELECT COUNT(*) FROM clipboard WHERE file_path = ? OR thumb_path = ? LIMIT 1",
                        [path, path]
                    ) > 0
                    if !stillReferenced {
                        paths.append(path)
                    }
                }
                start = end
            }
            return paths
        }
    }

    /// Clears the entire history and the search index.
    /// Only owned image assets are returned; original file references are preserved.
    @discardableResult
    public func clearAll() throws -> [String] {
        try db.transaction {
            let paths = try db.query("SELECT file_path, thumb_path FROM clipboard WHERE kind = ?", [ClipboardKind.image.rawValue])
                .flatMap { [$0.string("file_path"), $0.string("thumb_path")].compactMap { $0 } }
            try db.run("DELETE FROM clipboard_fts")
            try db.run("DELETE FROM clipboard")
            return paths
        }
    }

    /// Removes all expired items, then oldest items over budget.
    /// Returns file paths to remove.
    public func cleanup(now: Date = Date(), budget: Int = ClipboardStore.byteBudget) throws -> [String] {
        let expired = try db.query("SELECT id FROM clipboard WHERE created_at <= ?",
                                   [now.addingTimeInterval(-retentionInterval)]).compactMap { $0.string("id") }
        var paths = try delete(ids: expired)
        var total = try db.scalarInt("SELECT COALESCE(SUM(byte_size), 0) FROM clipboard")
        while total > budget {
            let rows = try db.query("SELECT id, byte_size FROM clipboard ORDER BY created_at ASC LIMIT 1000")
            guard !rows.isEmpty else { break }
            var victims: [String] = []
            for r in rows where total > budget {
                if let id = r.string("id"), !id.isEmpty {
                    victims.append(id)
                }
                total -= r.int("byte_size") ?? 0
            }
            guard !victims.isEmpty else { break }
            paths += try delete(ids: victims)
        }
        _ = try db.reclaimFreePages()
        return paths
    }

    public func totalBytes() -> Int { (try? db.scalarInt("SELECT COALESCE(SUM(byte_size), 0) FROM clipboard")) ?? 0 }

    private static func decodePaths(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty, raw != "[]" else { return [] }
        return JSONText.decode(raw, as: [String].self) ?? []
    }

    static func decode(_ r: Row) -> ClipboardItem {
        let filePaths = decodePaths(r.string("file_paths_json"))
        return ClipboardItem(id: r.string("id") ?? "", kind: ClipboardKind(rawValue: r.string("kind") ?? "") ?? .text,
                             text: r.string("text"), ocrText: r.string("ocr_text"), filePath: r.string("file_path"), thumbPath: r.string("thumb_path"),
                             filePaths: filePaths,
                             byteSize: r.int("byte_size") ?? 0, sourceApp: r.string("source_app"),
                             sourceBundleID: r.string("source_bundle_id"), pinned: r.bool("pinned"),
                             contentHash: r.string("content_hash") ?? "", createdAt: r.date("created_at") ?? .distantPast)
    }
}

// MARK: - Reminder plans

public struct ReminderStore: Sendable {
    let db: Database
    public init(_ store: LocalStore) { db = store.db }

    public func upsert(_ p: ReminderPlan, now: Date = Date()) throws {
        try db.run("""
            INSERT INTO reminder_plans(id, event_id, reason, title, body, evidence, fire_date, status, fingerprint,
              user_requested, dedupe_key, updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, body = excluded.body, evidence = excluded.evidence,
              fire_date = excluded.fire_date, status = excluded.status, fingerprint = excluded.fingerprint,
              updated_at = excluded.updated_at
            """, [p.id, p.eventID, p.reason.rawValue, p.title, p.body, JSONText.encode(p.evidence), p.fireDate,
                  p.status.rawValue, p.eventFingerprint, p.userRequested, p.dedupeKey, now])
    }

    public func plan(dedupeKey: String) -> ReminderPlan? {
        (try? db.query("SELECT * FROM reminder_plans WHERE dedupe_key = ? ORDER BY updated_at DESC LIMIT 1", [dedupeKey]))?
            .first.map(Self.decode)
    }

    public func plans(status: [ReminderPlanStatus], limit: Int = 200) -> [ReminderPlan] {
        let marks = status.map { _ in "?" }.joined(separator: ",")
        let args: [SQLBindable?] = status.map(\.rawValue) + [limit]
        return ((try? db.query("SELECT * FROM reminder_plans WHERE status IN (\(marks)) ORDER BY fire_date LIMIT ?", args)) ?? [])
            .map(Self.decode)
    }

    public func setStatus(_ id: String, _ status: ReminderPlanStatus, fireDate: Date? = nil, now: Date = Date()) throws {
        if let fireDate {
            try db.run("UPDATE reminder_plans SET status = ?, fire_date = ?, updated_at = ? WHERE id = ?",
                       [status.rawValue, fireDate, now, id])
        } else {
            try db.run("UPDATE reminder_plans SET status = ?, updated_at = ? WHERE id = ?", [status.rawValue, now, id])
        }
    }

    /// Delivered non-user-requested suggestions within [start, end).
    public func deliveredSuggestions(from start: Date, to end: Date) -> Int {
        (try? db.scalarInt("""
            SELECT COUNT(*) FROM reminder_plans WHERE user_requested = 0 AND status IN ('delivered','handled')
              AND fire_date >= ? AND fire_date < ?
            """, [start, end])) ?? 0
    }

    public func isCategoryEnabled(_ reason: ReminderReason) -> Bool {
        let rows = (try? db.query("SELECT enabled FROM reminder_category_state WHERE reason = ?", [reason.rawValue])) ?? []
        return rows.first.map { $0.bool("enabled") } ?? true
    }

    public func setCategory(_ reason: ReminderReason, enabled: Bool) throws {
        try db.run("""
            INSERT INTO reminder_category_state(reason, enabled) VALUES(?,?)
            ON CONFLICT(reason) DO UPDATE SET enabled = excluded.enabled
            """, [reason.rawValue, enabled])
    }

    static func decode(_ r: Row) -> ReminderPlan {
        ReminderPlan(id: r.string("id") ?? "", eventID: r.string("event_id") ?? "",
                     reason: ReminderReason(rawValue: r.string("reason") ?? "") ?? .conflict,
                     title: r.string("title") ?? "", body: r.string("body") ?? "",
                     evidence: JSONText.decode(r.string("evidence"), as: [String].self) ?? [],
                     fireDate: r.date("fire_date") ?? .distantPast,
                     status: ReminderPlanStatus(rawValue: r.string("status") ?? "") ?? .cancelled,
                     eventFingerprint: r.string("fingerprint") ?? "", userRequested: r.bool("user_requested"))
    }
}

// MARK: - MCP instances

public struct MCPInstance: Sendable, Hashable, Identifiable, Codable {
    public var id: String
    public var name: String
    public var appPath: String?
    public var bundleIdentifier: String?
    public var enabled: Bool
    public var readOnly: Bool
    public var sources: [DataSourceID]
    public var createdAt: Date
    public init(id: String = UUID().uuidString, name: String, enabled: Bool = false, readOnly: Bool = true,
                sources: [DataSourceID] = [], createdAt: Date = Date(),
                appPath: String? = nil, bundleIdentifier: String? = nil) {
        self.id = id
        self.name = name
        self.appPath = appPath
        self.bundleIdentifier = bundleIdentifier
        self.enabled = enabled
        self.readOnly = readOnly
        self.sources = sources
        self.createdAt = createdAt
    }
}

public struct MCPInstanceStore: Sendable {
    let db: Database
    public init(_ store: LocalStore) { db = store.db }

    /// Stores only the credential hash; the credential itself lives in Keychain / the client config.
    public func save(_ i: MCPInstance, credentialHash: String) throws {
        try db.run("""
            INSERT INTO mcp_instances(id, name, enabled, read_only, sources, credential_hash, created_at, app_path, bundle_identifier)
            VALUES(?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, enabled = excluded.enabled, read_only = excluded.read_only,
              sources = excluded.sources, credential_hash = excluded.credential_hash,
              app_path = excluded.app_path, bundle_identifier = excluded.bundle_identifier
            """, [i.id, i.name, i.enabled, i.readOnly, JSONText.encode(i.sources), credentialHash, i.createdAt,
                  i.appPath, i.bundleIdentifier])
    }

    public func update(_ i: MCPInstance) throws {
        try db.run("""
            UPDATE mcp_instances SET name = ?, enabled = ?, read_only = ?, sources = ?,
              app_path = ?, bundle_identifier = ? WHERE id = ?
            """, [i.name, i.enabled, i.readOnly, JSONText.encode(i.sources), i.appPath, i.bundleIdentifier, i.id])
    }

    public func all() -> [MCPInstance] {
        ((try? db.query("SELECT * FROM mcp_instances ORDER BY created_at")) ?? []).map(Self.decode)
    }

    public func instance(credentialHash: String) -> MCPInstance? {
        (try? db.query("SELECT * FROM mcp_instances WHERE credential_hash = ?", [credentialHash]))?.first.map(Self.decode)
    }

    public func delete(_ id: String) throws { try db.run("DELETE FROM mcp_instances WHERE id = ?", [id]) }

    static func decode(_ r: Row) -> MCPInstance {
        MCPInstance(id: r.string("id") ?? "", name: r.string("name") ?? "", enabled: r.bool("enabled"),
                    readOnly: r.bool("read_only"), sources: JSONText.decode(r.string("sources"), as: [DataSourceID].self) ?? [],
                    createdAt: r.date("created_at") ?? .distantPast,
                    appPath: r.string("app_path"), bundleIdentifier: r.string("bundle_identifier"))
    }
}
