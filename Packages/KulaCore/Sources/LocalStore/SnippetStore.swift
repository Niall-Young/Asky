import Foundation
import Contracts

/// Persists user Snippets as individual rows in the `snippets` table, automatically migrating
/// legacy `settings('snippets.v1')` JSON payloads on first access without data loss.
public final class SnippetStore: Sendable {
    public static let storageKey = "snippets.v1"

    private let store: LocalStore

    public init(_ store: LocalStore) {
        self.store = store
    }

    public func all() -> [Snippet] {
        migrateIfNeeded()
        let rows = (try? store.db.query("""
            SELECT id, name, content, keyword, enabled, created_at, updated_at, attributes_json, text_styles_json
            FROM snippets
            ORDER BY sort_order ASC, updated_at DESC, id ASC
            """)) ?? []
        return rows.compactMap(Self.decode)
    }

    public func snippet(id: String) -> Snippet? {
        migrateIfNeeded()
        let rows = (try? store.db.query("""
            SELECT id, name, content, keyword, enabled, created_at, updated_at, attributes_json, text_styles_json
            FROM snippets
            WHERE id = ?
            LIMIT 1
            """, [id])) ?? []
        return rows.first.flatMap(Self.decode)
    }

    public func saveAll(_ snippets: [Snippet]) {
        migrateIfNeeded()
        try? replaceAll(snippets)
    }

    /// Atomically replaces all rows in the `snippets` table and removes any legacy
    /// `settings('snippets.v1')` payload inside a single database transaction.
    public func replaceAll(_ snippets: [Snippet]) throws {
        try store.db.transaction {
            try store.db.run("DELETE FROM snippets")
            for (index, item) in snippets.enumerated() {
                try insert(item, sortOrder: index)
            }
            try store.replaceSettings([(Self.storageKey, nil)])
        }
    }

    public func upsert(_ snippet: Snippet) {
        migrateIfNeeded()
        let now = Date()
        try? store.db.transaction {
            if let existing = try store.db.query(
                "SELECT created_at, sort_order FROM snippets WHERE id = ? LIMIT 1",
                [snippet.id]
            ).first {
                let createdAt = existing.double("created_at") ?? snippet.createdAt.timeIntervalSinceReferenceDate
                let attributesJSON = snippet.attributes.map(JSONText.encode)
                let textStylesJSON = snippet.textStyles.map(JSONText.encode)
                try store.db.run("""
                    UPDATE snippets
                    SET name = ?, content = ?, keyword = ?, enabled = ?, created_at = ?, updated_at = ?,
                        attributes_json = ?, text_styles_json = ?
                    WHERE id = ?
                    """, [
                        snippet.name,
                        snippet.content,
                        snippet.keyword,
                        snippet.enabled,
                        createdAt,
                        now.timeIntervalSinceReferenceDate,
                        attributesJSON,
                        textStylesJSON,
                        snippet.id
                    ])
            } else {
                var inserted = snippet
                inserted.updatedAt = now
                let minOrder = try store.db.query("SELECT MIN(sort_order) AS min_order FROM snippets")
                    .first?.int("min_order")
                let nextOrder = minOrder.map { $0 - 1 } ?? 0
                try insert(inserted, sortOrder: nextOrder)
            }
        }
    }

    public func delete(id: String) {
        migrateIfNeeded()
        _ = try? store.db.run("DELETE FROM snippets WHERE id = ?", [id])
    }

    public func setEnabled(id: String, enabled: Bool) {
        migrateIfNeeded()
        let now = Date()
        _ = try? store.db.run(
            "UPDATE snippets SET enabled = ?, updated_at = ? WHERE id = ? AND enabled != ?",
            [enabled, now.timeIntervalSinceReferenceDate, id, enabled]
        )
    }

    private func migrateIfNeeded() {
        guard (try? store.db.scalarInt("SELECT EXISTS(SELECT 1 FROM settings WHERE key = ?)", [Self.storageKey])) == 1 else {
            return
        }
        try? store.db.transaction {
            guard let raw = store.setting(Self.storageKey) else { return }
            let decoded: [Snippet]
            do {
                decoded = try JSONDecoder().decode([Snippet].self, from: Data(raw.utf8))
            } catch {
                let unixMs = Int64((Date().timeIntervalSince1970 * 1000).rounded(.towardZero))
                let baseKey = "\(Self.storageKey).corrupt.\(unixMs)"
                var backupKey = baseKey
                var suffix = 1
                while store.setting(backupKey) != nil {
                    backupKey = "\(baseKey).\(suffix)"
                    suffix += 1
                }
                try store.replaceSettings([(backupKey, raw), (Self.storageKey, nil)])
                return
            }
            for (index, item) in decoded.enumerated() {
                try insertOrIgnore(item, sortOrder: index)
            }
            try store.replaceSettings([(Self.storageKey, nil)])
        }
    }

    private func insert(_ snippet: Snippet, sortOrder: Int) throws {
        let attributesJSON = snippet.attributes.map(JSONText.encode)
        let textStylesJSON = snippet.textStyles.map(JSONText.encode)
        try store.db.run("""
            INSERT INTO snippets(id, name, content, keyword, enabled, created_at, updated_at, sort_order, attributes_json, text_styles_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                snippet.id,
                snippet.name,
                snippet.content,
                snippet.keyword,
                snippet.enabled,
                snippet.createdAt.timeIntervalSinceReferenceDate,
                snippet.updatedAt.timeIntervalSinceReferenceDate,
                sortOrder,
                attributesJSON,
                textStylesJSON
            ])
    }

    private func insertOrIgnore(_ snippet: Snippet, sortOrder: Int) throws {
        let attributesJSON = snippet.attributes.map(JSONText.encode)
        let textStylesJSON = snippet.textStyles.map(JSONText.encode)
        try store.db.run("""
            INSERT OR IGNORE INTO snippets(id, name, content, keyword, enabled, created_at, updated_at, sort_order, attributes_json, text_styles_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                snippet.id,
                snippet.name,
                snippet.content,
                snippet.keyword,
                snippet.enabled,
                snippet.createdAt.timeIntervalSinceReferenceDate,
                snippet.updatedAt.timeIntervalSinceReferenceDate,
                sortOrder,
                attributesJSON,
                textStylesJSON
            ])
    }

    private static func decode(_ row: Row) -> Snippet? {
        guard let id = row.string("id"),
              let name = row.string("name"),
              let content = row.string("content"),
              let created = row.double("created_at"),
              let updated = row.double("updated_at") else {
            return nil
        }
        var snippet = Snippet(
            id: id,
            name: name,
            content: content,
            keyword: row.string("keyword") ?? "",
            enabled: row.bool("enabled"),
            createdAt: Date(timeIntervalSinceReferenceDate: created),
            updatedAt: Date(timeIntervalSinceReferenceDate: updated),
            textStyles: JSONText.decode(row.string("text_styles_json"), as: [SnippetTextStyleRun].self)
        )
        snippet.attributes = JSONText.decode(row.string("attributes_json"), as: [String: String].self)
        return snippet
    }
}
