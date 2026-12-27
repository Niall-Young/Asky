import Foundation

extension ConversationStore {
    public struct Recall: Sendable {
        public let message: StoredMessage
        public let title: String
    }

    /// Filter before LIMIT. Trigram FTS cannot serve two-character CJK terms.
    public func recall(terms: [String], filter: HistorySearchFilter, limit: Int) -> [Recall] {
        let reader = db.isolatedReader() ?? db
        let (predicates, bindings) = filter.predicates()
        var matches = [Recall]()
        var seen = Set<String>()
        for indexed in [true, false] {
            let words = terms.filter { ($0.count >= 3) == indexed }
            guard !words.isEmpty else { continue }
            let condition = indexed ? "messages_fts MATCH ?" :
                "(" + words.map { _ in "m.text LIKE ? ESCAPE '\\'" }.joined(separator: " OR ") + ")"
            var args: [SQLBindable?] = []
            if indexed { args.append(words.map { FTSQuery.match([$0]) }.joined(separator: " OR ")) }
            else { for word in words { args.append(FTSQuery.likePattern(word)) } }
            args.append(contentsOf: bindings)
            args.append(limit)
            let table = indexed ? "messages_fts f JOIN messages m ON m.rowid = f.rowid" : "messages m"
            let clauses = [condition] + predicates + [
                "NOT EXISTS (SELECT 1 FROM deletion_markers WHERE source_id = 'conversation:' || m.conversation_id)",
                "(s.id IS NULL OR (s.permissions & 3) = 3)"
            ]
            let rows = (try? reader.query("""
                SELECT m.*, c.title AS conversation_title FROM \(table)
                JOIN conversations c ON c.id = m.conversation_id
                LEFT JOIN sources s ON s.id = 'conversation:' || c.id
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY \(indexed ? "rank, " : "")m.created_at DESC LIMIT ?
                """, args)) ?? []
            for row in rows {
                let message = Self.decode(row)
                if seen.insert(message.id).inserted {
                    matches.append(Recall(message: message, title: row.string("conversation_title") ?? ""))
                }
            }
        }
        return matches
    }

    /// A mixed summary cannot be partially redacted. Omit it if any contributing chat is unavailable.
    public func summaryTitle(for info: SummarySources) -> String? {
        guard !info.conversations.isEmpty else { return nil }
        let ids = info.conversations.sorted()
        let reader = db.isolatedReader() ?? db
        var titles = [String]()
        for start in stride(from: 0, to: ids.count, by: 400) {
            let batch = Array(ids[start...].prefix(400))
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            guard let rows = try? reader.query("""
                SELECT c.title FROM conversations c LEFT JOIN sources s ON s.id = 'conversation:' || c.id
                WHERE c.id IN (\(placeholders)) AND (s.id IS NULL OR (s.permissions & 3) = 3)
                AND NOT EXISTS (SELECT 1 FROM deletion_markers WHERE source_id = 'conversation:' || c.id)
                ORDER BY c.id
                """, batch.map { $0 as SQLBindable? }), rows.count == batch.count else { return nil }
            titles += rows.compactMap { $0.string("title") }
        }
        return titles.prefix(3).joined(separator: ", ")
    }

    public static let summarySourcesKey = "agent.historyRolloverSources"

    public struct SummarySources: Codable, Sendable {
        public var conversations: Set<String>
        public var date: Date

        public init(conversations: Set<String>, date: Date) {
            self.conversations = conversations
            self.date = date
        }
    }
}
