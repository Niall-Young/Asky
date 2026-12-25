import Foundation
import Testing
import CloudSync
import Contracts
import LocalStore
import ToolService

@Suite("CloudSync smoke tests")
struct CloudSyncSmokeTests {
    @Test("Metadata store tracks dirty records, tombstones, and engine state")
    func metadataRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cloudsync-smoke-\(UUID().uuidString)")
        let store = try LocalStore(inMemoryWithRoot: root)
        let metadata = CloudSyncMetadataStore(store: store)

        try metadata.markDirty(entityType: "notepad", entityID: "note-1", contentHash: "abc")
        #expect(try metadata.pendingUploadCount() == 1)
        #expect(try metadata.dirtyRecords(entityType: "notepad").count == 1)

        try metadata.markClean(entityType: "notepad", entityID: "note-1", systemFields: Data("sf".utf8), contentHash: "abc")
        #expect(try metadata.pendingUploadCount() == 0)

        try metadata.recordDeletion(entityType: "notepad", entityID: "note-1")
        #expect(try metadata.pendingUploadCount() == 1)
        #expect(try metadata.pendingTombstones(entityType: "notepad").count == 1)

        try metadata.markTombstoneSynced(entityType: "notepad", entityID: "note-1")
        #expect(try metadata.pendingUploadCount() == 0)

        try metadata.setEngineState(Data("token".utf8), forKey: "k1")
        #expect(try metadata.engineState(forKey: "k1") == Data("token".utf8))
    }

    @Test("Two-device Notepad sync and zero-data-loss conflict copy")
    func twoDeviceNotepadSyncAndConflict() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("cloudsync-2dev-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }

        let storeA = try LocalStore(root: base.appendingPathComponent("A", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("B", isDirectory: true))
        let server = InMemoryCloudServer()

        let coordA = CloudSyncCoordinator(
            store: storeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "A"),
            debounceNanoseconds: 20_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "B"),
            debounceNanoseconds: 20_000_000
        )

        let prefs = CloudSyncPreferences(isEnabled: true)
        await coordA.updatePreferences(prefs)
        await coordB.updatePreferences(prefs)

        let notesA = NotepadStore(store: storeA)
        let notesB = NotepadStore(store: storeB)

        let created = try notesA.createNote(content: "# Shared\nHello from A")
        await coordA.syncNow()
        await coordB.syncNow()

        #expect(notesB.note(id: created.id)?.content == "# Shared\nHello from A")

        // Concurrent edits on A and B while offline from each other.
        let t1 = Date().addingTimeInterval(10)
        let t2 = Date().addingTimeInterval(20)
        _ = try notesA.updateNote(id: created.id, content: "# Shared\nEdit A", now: t1)
        _ = try notesB.updateNote(id: created.id, content: "# Shared\nEdit B", now: t2)

        await coordA.syncNow()
        await coordB.syncNow()
        await coordA.syncNow()

        // Both devices converge to 2 notes (primary + conflict copy) with zero lost edits.
        let allA = notesA.notes()
        let allB = notesB.notes()
        #expect(allA.count == 2)
        #expect(allB.count == 2)
        #expect(allA.contains { $0.content.contains("Edit A") })
        #expect(allA.contains { $0.content.contains("Edit B") })
        #expect(allB.contains { $0.content.contains("Edit A") })
        #expect(allB.contains { $0.content.contains("Edit B") })
    }

    @Test("Unavailable entitlement stays silently in local mode")
    func unavailableEntitlementStaysLocal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cloudsync-noent-\(UUID().uuidString)")
        let store = try LocalStore(inMemoryWithRoot: root)
        let server = InMemoryCloudServer()
        let coord = CloudSyncCoordinator(
            store: store,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: false),
            transport: await server.makeTransport(deviceID: "unentitled")
        )
        await coord.updatePreferences(CloudSyncPreferences(isEnabled: true))
        await coord.syncNow()
        let status = await coord.currentStatus()
        #expect(status.availability == .entitlementUnavailable)
        #expect(status.phase == .unavailable(.entitlementUnavailable))
        #expect(await server.pushCallCount == 0)
        #expect(await server.fetchCallCount == 0)
    }
}
