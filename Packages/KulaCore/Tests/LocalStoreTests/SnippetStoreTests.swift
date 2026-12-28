import Foundation
import Testing
@testable import Contracts
@testable import LocalStore

@Suite
struct SnippetStoreTests {
    @Test
    func persistsCrudAndReactivatesLegacyRowsAcrossStoreReload() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "asky-snippet-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try LocalStore(root: root)
        let snippets = SnippetStore(store)
        #expect(snippets.all().isEmpty)

        let first = Snippet(id: "s1", name: "签名", content: "Best,\nAsky", keyword: ";sig", enabled: true)
        snippets.upsert(first)
        #expect(snippets.all().count == 1)
        #expect(snippets.snippet(id: "s1")?.keyword == ";sig")

        // Edit existing snippet keeps original createdAt and updates content/keyword.
        var edited = first
        edited.content = "Cheers,\nAsky"
        edited.keyword = ";cheers"
        snippets.upsert(edited)
        #expect(snippets.all().count == 1)
        #expect(snippets.snippet(id: "s1")?.content == "Cheers,\nAsky")
        #expect(snippets.snippet(id: "s1")?.keyword == ";cheers")

        // Simulate a database written before per-snippet switches were retired.
        try store.db.run("UPDATE snippets SET enabled = 0 WHERE id = ?", ["s1"])
        #expect(snippets.snippet(id: "s1")?.enabled == true)

        // Add second snippet and reopen store from disk to verify restart persistence.
        let second = Snippet(id: "s2", name: "今日日期", content: "{date}", keyword: ";d", enabled: true)
        snippets.upsert(second)

        let reopened = SnippetStore(try LocalStore(root: root))
        #expect(reopened.all().count == 2)
        #expect(reopened.snippet(id: "s1")?.enabled == true)
        #expect(reopened.snippet(id: "s2")?.content == "{date}")

        // Delete removes only the targeted snippet.
        reopened.delete(id: "s1")
        #expect(reopened.all().map(\.id) == ["s2"])
    }

    @Test
    func migratesLegacySettingsPayloadAndPerformsRowLevelUpdates() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "asky-snippet-migration-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try LocalStore(root: root)
        var legacyA = Snippet(
            id: "legacy-a",
            name: "First",
            content: "Hello\0World",
            keyword: ";first",
            enabled: true,
            createdAt: Date(timeIntervalSinceReferenceDate: 1000),
            updatedAt: Date(timeIntervalSinceReferenceDate: 1100),
            textStyles: [SnippetTextStyleRun(location: 0, length: 5, style: SnippetTextStyle(bold: true))]
        )
        legacyA.attributes = ["category": "work"]
        var legacyB = Snippet(
            id: "legacy-b",
            name: "Second",
            content: "Body B",
            keyword: ";second",
            enabled: false,
            createdAt: Date(timeIntervalSinceReferenceDate: 2000),
            updatedAt: Date(timeIntervalSinceReferenceDate: 2100)
        )
        store.setCodableSetting(SnippetStore.storageKey, [legacyA, legacyB])

        let snippets = SnippetStore(store)
        let migrated = snippets.all()
        legacyB.enabled = true
        #expect(migrated == [legacyA, legacyB])
        #expect(store.setting(SnippetStore.storageKey) == nil)
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM snippets") == 2)

        // Track row-level writes to confirm upsert/delete never rewrite untouched rows.
        try store.db.execute("""
            CREATE TEMP TABLE snippet_writes (id TEXT);
            CREATE TEMP TRIGGER sn_ins AFTER INSERT ON snippets BEGIN INSERT INTO snippet_writes VALUES(NEW.id); END;
            CREATE TEMP TRIGGER sn_upd AFTER UPDATE ON snippets BEGIN INSERT INTO snippet_writes VALUES(NEW.id); END;
            CREATE TEMP TRIGGER sn_del AFTER DELETE ON snippets BEGIN INSERT INTO snippet_writes VALUES(OLD.id); END;
            """)

        let added = Snippet(id: "s3", name: "Third", content: "Body 3", keyword: ";3", enabled: true)
        snippets.upsert(added)
        var modified = added
        modified.content = "Body 3 Updated"
        snippets.upsert(modified)
        snippets.delete(id: "s3")

        let touchedIDs = try store.db.query("SELECT id FROM snippet_writes").compactMap { $0.string("id") }
        #expect(touchedIDs == ["s3", "s3", "s3"])
        #expect(snippets.all().map(\.id) == ["legacy-a", "legacy-b"])
        #expect(snippets.snippet(id: "legacy-a")?.textStyles == legacyA.textStyles)
        #expect(snippets.snippet(id: "legacy-a")?.attributes == legacyA.attributes)
    }

    @Test
    func replaceAllReplacesExistingRowsOverwritesSameIDAndClearsLegacyKey() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "asky-snippet-replace-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try LocalStore(root: root)
        let snippets = SnippetStore(store)
        let oldKeep = Snippet(id: "same-id", name: "Old Name", content: "Old Body", keyword: ";old", enabled: true)
        let oldDrop = Snippet(id: "drop-id", name: "Dropped", content: "Should disappear", keyword: ";drop", enabled: true)
        snippets.saveAll([oldKeep, oldDrop])
        store.setCodableSetting(SnippetStore.storageKey, [oldDrop])

        let updatedSame = Snippet(id: "same-id", name: "New Name", content: "New Body", keyword: ";new", enabled: false)
        let importedNew = Snippet(id: "new-id", name: "Imported", content: "Fresh", keyword: ";fresh", enabled: true)
        try snippets.replaceAll([importedNew, updatedSame])

        let afterReplace = snippets.all()
        #expect(afterReplace.map(\.id) == ["new-id", "same-id"])
        #expect(afterReplace[1].name == "New Name")
        #expect(afterReplace[1].content == "New Body")
        #expect(afterReplace[1].keyword == ";new")
        #expect(afterReplace[1].enabled)
        #expect(snippets.snippet(id: "drop-id") == nil)
        #expect(store.setting(SnippetStore.storageKey) == nil)

        try snippets.replaceAll([])
        #expect(snippets.all().isEmpty)
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM snippets") == 0)
    }
}
