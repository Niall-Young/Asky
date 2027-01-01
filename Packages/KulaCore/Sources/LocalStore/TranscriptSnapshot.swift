import Foundation

public struct TranscriptSnapshot: Sendable {
    public enum Page: Sendable {
        case latest
        case older([String])
        case newer([String])
    }

    public let messages: [StoredMessage]
    public let records: [String: ExecutionRecord]
    public let drafts: [String: [String: [String]]]
    public let validated: [String: StoredMessage]
}

extension ConversationStore {
    /// Resolve the edge, page, tool outputs and draft state in one consistent WAL snapshot.
    /// Edge IDs are ordered nearest first and may include transient, unpersisted rows.
    public func transcriptSnapshot(conversationID: String?, page: TranscriptSnapshot.Page,
                                   limit: Int, draftIDs: Set<String>) throws -> TranscriptSnapshot {
        let reader = db.isolatedReader() ?? db
        let store = ConversationStore(database: reader)
        return try reader.readSnapshot {
            let ids: [String]
            switch page {
            case .latest: ids = []
            case .older(let edge), .newer(let edge): ids = edge
            }
            // Read at most one edge row (and the drafts), never decode the entire visible
            // window again just to find its first persisted message.
            let validated = try store.messages(ids: draftIDs, edge: ids, conversationID: conversationID)
            let cursor = ids.lazy.compactMap { validated[$0] }.first {
                conversationID == nil || $0.conversationID == conversationID
            }
            let messages: [StoredMessage]
            switch page {
            case .latest, .older:
                if case .older = page, cursor == nil { throw SnapshotError.missingCursor }
                if let conversationID {
                    messages = try store.readMessages(conversationID: conversationID, limit: limit, beforeSeq: cursor?.seq)
                } else {
                    messages = try store.readTimeline(limit: limit, before: cursor)
                }
            case .newer:
                guard let cursor else { throw SnapshotError.missingCursor }
                if let conversationID {
                    messages = try store.readNewerMessages(conversationID: conversationID, afterSeq: cursor.seq, limit: limit)
                } else {
                    messages = try store.readNewerTimeline(after: cursor, limit: limit)
                }
            }
            let tools = Set(messages.filter { $0.role == "tool" && $0.presentation?.toolStatus == .completed }.map(\.id))
            let records = try ExecutionStore(database: reader).records(requestIDs: tools)
            let drafts = try store.draftAnswers(in: messages)
            return TranscriptSnapshot(messages: messages, records: records, drafts: drafts, validated: validated)
        }
    }

    private enum SnapshotError: Error { case missingCursor }

    public func draftAnswers(in messages: [StoredMessage]) throws -> [String: [String: [String]]] {
        let ids = messages.filter {
            $0.role == "assistant" && $0.presentation?.submittedFormValues == nil && $0.text.contains("asky-form")
        }.map(\.id)
        guard !ids.isEmpty else { return [:] }
        let rows = try db.query("""
            SELECT form_message_id, draft_answers_json FROM suspended_agent_tasks
            WHERE form_message_id IN (SELECT value FROM json_each(?)) AND status = 'suspended' AND expires_at > ?
            """, [JSONText.encode(ids), Date()])
        var drafts: [String: [String: [String]]] = [:]
        for row in rows {
            guard let id = row.string("form_message_id"), let json = row.string("draft_answers_json") else { continue }
            drafts[id] = try JSONDecoder().decode([String: [String]].self, from: Data(json.utf8))
        }
        return drafts
    }
}
