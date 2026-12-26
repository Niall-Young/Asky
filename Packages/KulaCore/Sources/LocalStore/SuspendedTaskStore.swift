import Foundation
import Contracts

public struct SuspendedAgentTaskSnapshot: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case suspended, resumed }
    public static let defaultTTL: TimeInterval = 48 * 3600
    public var formMessageID: String
    public var conversationID: String
    public var originalTaskID: String
    public var runtimeSessionRef: String?
    public var originalPrompt: String
    public var formMarkdown: String
    public var contextDelta: [JSONValue]
    public var draftAnswers: [String: [String]]?
    public var status: Status
    public var createdAt: Date
    public var expiresAt: Date

    public init(formMessageID: String, conversationID: String, originalTaskID: String,
                runtimeSessionRef: String? = nil, originalPrompt: String, formMarkdown: String,
                contextDelta: [JSONValue], draftAnswers: [String: [String]]? = nil, createdAt: Date = Date()) {
        self.formMessageID = formMessageID
        self.conversationID = conversationID
        self.originalTaskID = originalTaskID
        self.runtimeSessionRef = runtimeSessionRef
        self.originalPrompt = originalPrompt
        self.formMarkdown = formMarkdown
        self.contextDelta = contextDelta
        self.draftAnswers = draftAnswers
        self.status = .suspended
        self.createdAt = createdAt
        self.expiresAt = createdAt.addingTimeInterval(Self.defaultTTL)
    }

    /// Never copy the entire injected history, file bodies or image paths into a suspended turn.
    /// Keep assistant calls and all their tool receipts together. Prefer identifier lookups over prose.
    public static func boundedDelta(_ contextDelta: [JSONValue], byteBudget: Int = 64 * 1024) -> [JSONValue] {
        let lookups: Set<String> = ["calendar_list_calendars", "contacts_search", "notes_list_folders"]
        var groups: [(index: Int, priority: Bool, messages: [JSONValue])] = []
        for (index, message) in contextDelta.enumerated() {
            if message["role"] == "assistant", let calls = message["tool_calls"]?.arrayValue {
                let priority = calls.contains { lookups.contains($0["function"]?["name"]?.stringValue ?? "") }
                groups.append((index, priority, [message]))
            } else if message["role"] == "tool", let last = groups.indices.last {
                groups[last].messages.append(message)
            }
        }
        var result: [(Int, [JSONValue])] = []
        var remaining = byteBudget - 2
        for group in groups.sorted(by: { $0.priority == $1.priority ? $0.index > $1.index : $0.priority }) {
            var messages = group.messages
            let calls = messages[0]["tool_calls"]?.arrayValue ?? []
            guard calls.count == messages.count - 1 else { continue }
            for index in messages.indices.dropFirst() {
                guard let content = messages[index]["content"]?.stringValue, content.utf8.count > 8192,
                      let id = messages[index]["tool_call_id"],
                      let call = calls.first(where: { $0["id"] == id }),
                      !lookups.contains(call["function"]?["name"]?.stringValue ?? ""),
                      var object = messages[index].objectValue else { continue }
                object["content"] = .string(String(content.prefix(1024)) + "…")
                messages[index] = .object(object)
            }
            let cost = JSONText.encode(messages).utf8.count
            if cost <= remaining {
                result.append((group.index, messages))
                remaining -= cost
            }
        }
        return result.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
    }
}

public struct SuspendedTaskStore: Sendable {
    private let db: Database
    public init(_ store: LocalStore) { db = store.db }

    public func save(_ snapshot: SuspendedAgentTaskSnapshot) throws {
        let prompt = String(decoding: snapshot.originalPrompt.utf8.prefix(8192), as: UTF8.self)
        let markdown = String(decoding: snapshot.formMarkdown.utf8.prefix(16384), as: UTF8.self)
        let draft = snapshot.draftAnswers.map(JSONText.encode)
        let budget = 63 * 1024 - prompt.utf8.count - markdown.utf8.count - (draft?.utf8.count ?? 0)
        guard budget >= 2 else { throw SnapshotError.draftTooLarge }
        let delta = SuspendedAgentTaskSnapshot.boundedDelta(snapshot.contextDelta, byteBudget: budget)
        try db.run("""
            INSERT INTO suspended_agent_tasks
            (form_message_id, conversation_id, original_task_id, runtime_session_ref, original_prompt,
             form_markdown, context_delta_json, draft_answers_json, created_at, expires_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(form_message_id) DO NOTHING
            """, [snapshot.formMessageID, snapshot.conversationID, snapshot.originalTaskID,
                  snapshot.runtimeSessionRef, prompt, markdown, JSONText.encode(delta),
                  draft, snapshot.createdAt, snapshot.expiresAt])
    }

    public func snapshot(formMessageID: String, now: Date = Date()) -> SuspendedAgentTaskSnapshot? {
        try? read(formMessageID, now: now)
    }

    private func read(_ id: String, now: Date) throws -> SuspendedAgentTaskSnapshot? {
        guard let row = try db.query("""
            SELECT * FROM suspended_agent_tasks WHERE form_message_id = ? AND status = 'suspended' AND expires_at > ?
            """, [id, now]).first, let cid = row.string("conversation_id"),
              let task = row.string("original_task_id"), let created = row.date("created_at") else { return nil }
        return .init(formMessageID: id, conversationID: cid, originalTaskID: task,
                     runtimeSessionRef: row.string("runtime_session_ref"),
                     originalPrompt: row.string("original_prompt") ?? "", formMarkdown: row.string("form_markdown") ?? "",
                     contextDelta: JSONText.decode(row.string("context_delta_json"), as: [JSONValue].self) ?? [],
                     draftAnswers: JSONText.decode(row.string("draft_answers_json"), as: [String: [String]].self),
                     createdAt: created)
    }

    public func draftAnswers(for id: String, now: Date = Date()) -> [String: [String]]? {
        guard let row = try? db.query("""
            SELECT draft_answers_json FROM suspended_agent_tasks
            WHERE form_message_id = ? AND status = 'suspended' AND expires_at > ?
            """, [id, now]).first else { return nil }
        return JSONText.decode(row.string("draft_answers_json"), as: [String: [String]].self)
    }

    private enum SnapshotError: Error { case draftTooLarge }

    public func updateDraftAnswers(_ answers: [String: [String]]?, for id: String) throws {
        let draft = answers.map(JSONText.encode)
        try db.transaction {
            guard let current = try read(id, now: Date()) else { return }
            let available = 63 * 1024 - current.originalPrompt.utf8.count - current.formMarkdown.utf8.count
                - (draft?.utf8.count ?? 0)
            guard available >= 2 else { throw SnapshotError.draftTooLarge }
            let delta = SuspendedAgentTaskSnapshot.boundedDelta(current.contextDelta, byteBudget: available)
            try db.run("""
                UPDATE suspended_agent_tasks SET draft_answers_json = ?, context_delta_json = ?
                WHERE form_message_id = ? AND status = 'suspended'
                """, [draft, JSONText.encode(delta), id])
        }
    }

    public func consumeForResume(formMessageID: String, now: Date = Date()) throws -> SuspendedAgentTaskSnapshot? {
        try db.transaction {
            guard let snapshot = try read(formMessageID, now: now) else { return nil }
            try db.run("""
                UPDATE suspended_agent_tasks SET status = 'resumed', draft_answers_json = NULL, expires_at = ?
                WHERE form_message_id = ? AND status = 'suspended'
                """, [now.addingTimeInterval(86400), formMessageID])
            return snapshot
        }
    }

    public func delete(forConversationIDs ids: [String]) throws {
        try db.transaction {
            for id in ids { try db.run("DELETE FROM suspended_agent_tasks WHERE conversation_id = ?", [id]) }
        }
    }

    @discardableResult
    public func purgeExpired(now: Date = Date()) throws -> Int {
        try db.run("DELETE FROM suspended_agent_tasks WHERE status IN ('suspended','resumed') AND expires_at <= ?", [now])
    }
}
