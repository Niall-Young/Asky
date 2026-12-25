import Foundation
import Testing
import CloudSync
import Contracts
import LocalStore

@Suite("Snippet CloudSync tests")
struct SnippetCloudSyncTests {
    private func makePair() async throws -> (
        base: URL,
        server: InMemoryCloudServer,
        storeA: LocalStore,
        storeB: LocalStore,
        coordA: CloudSyncCoordinator,
        coordB: CloudSyncCoordinator
    ) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudsync-snippet-\(UUID().uuidString)", isDirectory: true)
        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let server = InMemoryCloudServer()

        let coordA = CloudSyncCoordinator(
            store: storeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacA"),
            debounceNanoseconds: 20_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacB"),
            debounceNanoseconds: 20_000_000
        )

        let prefs = CloudSyncPreferences(
            isEnabled: true,
            syncNotepad: false,
            syncSnippets: true,
            syncMemory: false,
            syncSettings: false
        )
        await coordA.updatePreferences(prefs)
        await coordB.updatePreferences(prefs)
        return (base, server, storeA, storeB, coordA, coordB)
    }

    @Test("Create, edit, disable, and delete Snippet with attributes and textStyles syncs across Macs")
    func incrementalCrudAndTombstoneSync() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let snippetsA = SnippetStore(pair.storeA)
        let snippetsB = SnippetStore(pair.storeB)

        let styleRuns = [
            SnippetTextStyleRun(
                location: 0,
                length: 5,
                style: SnippetTextStyle(bold: true, italic: true, underline: false, strikethrough: false, link: "https://asky.app")
            )
        ]
        var created = Snippet(
            id: "snip-1",
            name: "Email Sign-off",
            content: "Hello team, best regards!",
            keyword: ";sign",
            enabled: true,
            textStyles: styleRuns
        )
        created.attributes = ["category": "work", "locale": "en"]
        snippetsA.upsert(created)

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let onB = try #require(snippetsB.snippet(id: "snip-1"))
        #expect(onB.name == "Email Sign-off")
        #expect(onB.content == "Hello team, best regards!")
        #expect(onB.keyword == ";sign")
        #expect(onB.enabled == true)
        #expect(onB.attributes == ["category": "work", "locale": "en"])
        #expect(onB.textStyles == styleRuns)

        // Modify content, attributes, textStyles, and disable on Mac A.
        var edited = onB
        edited.name = "Formal Sign-off"
        edited.content = "Kind regards, Engineering"
        edited.keyword = ";formal"
        edited.attributes = ["category": "formal"]
        edited.textStyles = [
            SnippetTextStyleRun(location: 0, length: 4, style: SnippetTextStyle(underline: true))
        ]
        snippetsA.upsert(edited)
        snippetsA.setEnabled(id: "snip-1", enabled: false)

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let updatedB = try #require(snippetsB.snippet(id: "snip-1"))
        #expect(updatedB.name == "Formal Sign-off")
        #expect(updatedB.content == "Kind regards, Engineering")
        #expect(updatedB.keyword == ";formal")
        #expect(updatedB.enabled == false)
        #expect(updatedB.attributes == ["category": "formal"])
        #expect(updatedB.textStyles == edited.textStyles)

        // Delete on Mac A and ensure tombstone removes it on Mac B without resurrection.
        snippetsA.delete(id: "snip-1")
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        #expect(snippetsA.snippet(id: "snip-1") == nil)
        #expect(snippetsB.snippet(id: "snip-1") == nil)

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()
        #expect(snippetsA.all().isEmpty)
        #expect(snippetsB.all().isEmpty)
    }

    @Test("Concurrent edits converge to newer updatedAt")
    func concurrentEditsConvergeByNewerUpdatedAt() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let snippetsA = SnippetStore(pair.storeA)
        let snippetsB = SnippetStore(pair.storeB)

        let t0 = Date(timeIntervalSince1970: 1_700_010_000)
        let t1 = Date(timeIntervalSince1970: 1_700_010_010)
        let t2 = Date(timeIntervalSince1970: 1_700_010_020)

        let base = Snippet(id: "shared-snip", name: "Greeting", content: "Hi", keyword: ";hi", createdAt: t0, updatedAt: t0)
        try snippetsA.replaceAll([base])
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        // Concurrent edits with explicit timestamps via replaceAll.
        let editA = Snippet(id: "shared-snip", name: "Greeting A", content: "Hello from A", keyword: ";hi", createdAt: t0, updatedAt: t1)
        let editB = Snippet(id: "shared-snip", name: "Greeting B", content: "Hello from B", keyword: ";hi", createdAt: t0, updatedAt: t2)
        try snippetsA.replaceAll([editA])
        try snippetsB.replaceAll([editB])

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()
        await pair.coordA.syncNow()

        let finalA = try #require(snippetsA.snippet(id: "shared-snip"))
        let finalB = try #require(snippetsB.snippet(id: "shared-snip"))
        #expect(finalA.name == "Greeting B")
        #expect(finalA.content == "Hello from B")
        #expect(finalB.name == "Greeting B")
        #expect(finalB.content == "Hello from B")
    }

    @Test("Concurrent edits with identical updatedAt converge deterministically")
    func concurrentEditsSameTimestampTieBreakDeterministically() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let snippetsA = SnippetStore(pair.storeA)
        let snippetsB = SnippetStore(pair.storeB)

        let t0 = Date(timeIntervalSince1970: 1_700_011_000)
        let tSame = Date(timeIntervalSince1970: 1_700_011_050)

        let base = Snippet(id: "tie-snip", name: "Tie", content: "Base", keyword: ";tie", createdAt: t0, updatedAt: t0)
        try snippetsA.replaceAll([base])
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let editA = Snippet(id: "tie-snip", name: "Tie", content: "Variant Alpha", keyword: ";tie", createdAt: t0, updatedAt: tSame)
        let editB = Snippet(id: "tie-snip", name: "Tie", content: "Variant Beta", keyword: ";tie", createdAt: t0, updatedAt: tSame)
        try snippetsA.replaceAll([editA])
        try snippetsB.replaceAll([editB])

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let finalA = try #require(snippetsA.snippet(id: "tie-snip"))
        let finalB = try #require(snippetsB.snippet(id: "tie-snip"))
        #expect(finalA.content == finalB.content)
        #expect(finalA.name == finalB.name)
        #expect(finalA.content == "Variant Alpha" || finalA.content == "Variant Beta")
    }

    @Test("SnippetStore.replaceAll backup restore reconciles removals, replacements, and additions")
    func replaceAllFullReconciliation() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let snippetsA = SnippetStore(pair.storeA)
        let snippetsB = SnippetStore(pair.storeB)

        let t0 = Date(timeIntervalSince1970: 1_700_012_000)
        let t1 = Date(timeIntervalSince1970: 1_700_012_100)

        let s1 = Snippet(id: "old-1", name: "Old One", content: "To be removed", keyword: ";o1", createdAt: t0, updatedAt: t0)
        let s2 = Snippet(id: "keep-2", name: "Replaceable", content: "Old body", keyword: ";r2", createdAt: t0, updatedAt: t0)
        let s3 = Snippet(id: "keep-3", name: "Unchanged", content: "Stable body", keyword: ";s3", createdAt: t0, updatedAt: t0)

        try snippetsA.replaceAll([s1, s2, s3])
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()
        #expect(Set(snippetsB.all().map(\.id)) == Set(["old-1", "keep-2", "keep-3"]))

        // Restore backup on Mac A: remove old-1, replace keep-2, retain keep-3, add new-4.
        let s2Replaced = Snippet(id: "keep-2", name: "Replaced", content: "Restored body", keyword: ";r2new", createdAt: t0, updatedAt: t1)
        let s4New = Snippet(id: "new-4", name: "Brand New", content: "Added from backup", keyword: ";n4", createdAt: t1, updatedAt: t1)
        try snippetsA.replaceAll([s2Replaced, s3, s4New])

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        #expect(snippetsB.snippet(id: "old-1") == nil)
        #expect(Set(snippetsB.all().map(\.id)) == Set(["keep-2", "keep-3", "new-4"]))
        #expect(snippetsB.snippet(id: "keep-2")?.content == "Restored body")
        #expect(snippetsB.snippet(id: "keep-2")?.keyword == ";r2new")
        #expect(snippetsB.snippet(id: "keep-3")?.content == "Stable body")
        #expect(snippetsB.snippet(id: "new-4")?.content == "Added from backup")
    }
}
