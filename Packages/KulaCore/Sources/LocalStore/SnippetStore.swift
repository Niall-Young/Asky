import Foundation
import Contracts

/// Persists user Snippets inside the existing LocalStore `settings` table without schema migrations.
public final class SnippetStore: Sendable {
    public static let storageKey = "snippets.v1"

    private let store: LocalStore

    public init(_ store: LocalStore) {
        self.store = store
    }

    public func all() -> [Snippet] {
        store.codableSetting(Self.storageKey, as: [Snippet].self) ?? []
    }

    public func snippet(id: String) -> Snippet? {
        all().first { $0.id == id }
    }

    public func saveAll(_ snippets: [Snippet]) {
        store.setCodableSetting(Self.storageKey, snippets)
    }

    public func upsert(_ snippet: Snippet) {
        var items = all()
        var updated = snippet
        updated.updatedAt = Date()
        if let index = items.firstIndex(where: { $0.id == snippet.id }) {
            updated.createdAt = items[index].createdAt
            items[index] = updated
        } else {
            items.insert(updated, at: 0)
        }
        saveAll(items)
    }

    public func delete(id: String) {
        var items = all()
        let before = items.count
        items.removeAll { $0.id == id }
        guard items.count != before else { return }
        saveAll(items)
    }

    public func setEnabled(id: String, enabled: Bool) {
        var items = all()
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].enabled != enabled else { return }
        items[index].enabled = enabled
        items[index].updatedAt = Date()
        saveAll(items)
    }
}
