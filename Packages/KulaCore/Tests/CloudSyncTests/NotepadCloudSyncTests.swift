import Foundation
import Testing
import CloudSync
import Contracts
import LocalStore

@Suite("Notepad CloudSync tests")
struct NotepadCloudSyncTests {
    private func makePair(
        debounceNanoseconds: UInt64 = 20_000_000
    ) async throws -> (
        base: URL,
        server: InMemoryCloudServer,
        storeA: LocalStore,
        storeB: LocalStore,
        coordA: CloudSyncCoordinator,
        coordB: CloudSyncCoordinator
    ) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudsync-notepad-\(UUID().uuidString)", isDirectory: true)
        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let server = InMemoryCloudServer()

        let coordA = CloudSyncCoordinator(
            store: storeA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacA"),
            debounceNanoseconds: debounceNanoseconds
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacB"),
            debounceNanoseconds: debounceNanoseconds
        )

        let prefs = CloudSyncPreferences(
            isEnabled: true,
            syncNotepad: true,
            syncSnippets: false,
            syncMemory: false,
            syncSettings: false
        )
        await coordA.updatePreferences(prefs)
        await coordB.updatePreferences(prefs)
        return (base, server, storeA, storeB, coordA, coordB)
    }

    @Test("Note with NotepadImages asset and pin state syncs atomically to peer")
    func noteWithImageAssetSyncsToPeer() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let notesA = NotepadStore(store: pair.storeA)
        let notesB = NotepadStore(store: pair.storeB)

        let imageName = "\(UUID().uuidString).png"
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01, 0x02, 0x03])
        let imagesDirA = pair.storeA.root.appendingPathComponent(NotepadSyncAdapter.imagesDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDirA, withIntermediateDirectories: true)
        try pngBytes.write(to: imagesDirA.appendingPathComponent(imageName), options: .atomic)

        let body = "# Architecture Diagram\n\n![diagram](NotepadImages/\(imageName))\n\nSynced from Mac A."
        let created = try notesA.createNote(content: body)
        try notesA.setPinned(true, id: created.id)

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let synced = try #require(notesB.note(id: created.id))
        #expect(synced.content == body)
        #expect(synced.isPinned == true)

        let imagePathB = pair.storeB.root
            .appendingPathComponent(NotepadSyncAdapter.imagesDirectoryName, isDirectory: true)
            .appendingPathComponent(imageName)
        #expect(FileManager.default.fileExists(atPath: imagePathB.path))
        let receivedBytes = try Data(contentsOf: imagePathB)
        #expect(receivedBytes == pngBytes)
    }

    @Test("Peer edits and pin state changes sync back to originating Mac")
    func peerEditAndPinSyncBack() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let notesA = NotepadStore(store: pair.storeA)
        let notesB = NotepadStore(store: pair.storeB)

        let created = try notesA.createNote(content: "# Draft\nOriginal content", now: Date(timeIntervalSince1970: 1_700_000_000))
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let editedContent = "# Final\nUpdated by Mac B"
        _ = try notesB.updateNote(id: created.id, content: editedContent, now: Date(timeIntervalSince1970: 1_700_000_100))
        try notesB.setPinned(true, id: created.id)

        await pair.coordB.syncNow()
        await pair.coordA.syncNow()

        let onA = try #require(notesA.note(id: created.id))
        #expect(onA.content == editedContent)
        #expect(onA.isPinned == true)

        try notesA.setPinned(false, id: created.id)
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        #expect(notesB.note(id: created.id)?.isPinned == false)
    }

    @Test("Soft deletion propagates tombstone and does not resurrect")
    func softDeletePropagatesWithoutResurrection() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let notesA = NotepadStore(store: pair.storeA)
        let notesB = NotepadStore(store: pair.storeB)

        let created = try notesA.createNote(content: "# Ephemeral\nWill be deleted")
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()
        #expect(notesB.note(id: created.id) != nil)

        try notesA.removeNote(id: created.id)
        let metadataA = CloudSyncMetadataStore(store: pair.storeA)
        #expect(try metadataA.pendingTombstones(entityType: CloudSyncDomain.notepad.rawValue).count == 1)

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        #expect(notesA.note(id: created.id) == nil)
        #expect(notesB.note(id: created.id) == nil)

        // Additional sync rounds must never resurrect the deleted note.
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()
        #expect(notesA.notes().isEmpty)
        #expect(notesB.notes().isEmpty)
    }

    @Test("Concurrent divergent edits keep newer primary and create zero-loss conflict copy")
    func concurrentDivergentEditsCreateConflictCopy() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let notesA = NotepadStore(store: pair.storeA)
        let notesB = NotepadStore(store: pair.storeB)

        let t0 = Date(timeIntervalSince1970: 1_700_001_000)
        let t1 = Date(timeIntervalSince1970: 1_700_001_010)
        let t2 = Date(timeIntervalSince1970: 1_700_001_020)

        let created = try notesA.createNote(content: "# Roadmap\nInitial line", now: t0)
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let editA = "# Roadmap\nOffline edit from Mac A (older)"
        let editB = "# Roadmap\nOffline edit from Mac B (newer)"
        _ = try notesA.updateNote(id: created.id, content: editA, now: t1)
        _ = try notesB.updateNote(id: created.id, content: editB, now: t2)

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()
        await pair.coordA.syncNow()

        let allA = notesA.notes()
        let allB = notesB.notes()
        #expect(allA.count == 2)
        #expect(allB.count == 2)

        // Newer updatedAt becomes primary on both devices.
        let primaryA = try #require(notesA.note(id: created.id))
        let primaryB = try #require(notesB.note(id: created.id))
        #expect(primaryA.content == editB)
        #expect(primaryB.content == editB)

        // Losing version is preserved in full as a separate conflict copy with conflict marker + timestamp.
        let copyA = try #require(allA.first { $0.id != created.id })
        let copyB = try #require(allB.first { $0.id != created.id })
        #expect(copyA.id == copyB.id)
        #expect(copyA.content == copyB.content)
        #expect(copyA.content.contains(editA))

        let conflictLabel = CoreLocalization.text("冲突副本")
        let headerLine = copyA.content.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        #expect(headerLine.contains(conflictLabel))
        #expect(headerLine.contains("Roadmap"))
        let timestampPattern = /\d{4}-\d{2}-\d{2} \d{2}:\d{2}/
        #expect(headerLine.firstMatch(of: timestampPattern) != nil)
    }

    @Test("Concurrent divergent edits when newer pushes first also preserve older local content")
    func concurrentDivergentEditsNewerPushesFirst() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let notesA = NotepadStore(store: pair.storeA)
        let notesB = NotepadStore(store: pair.storeB)

        let t0 = Date(timeIntervalSince1970: 1_700_002_000)
        let t1 = Date(timeIntervalSince1970: 1_700_002_010)
        let t2 = Date(timeIntervalSince1970: 1_700_002_020)

        let created = try notesA.createNote(content: "# Spec\nBase", now: t0)
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let editA = "# Spec\nOlder local edit on A"
        let editB = "# Spec\nNewer remote edit on B"
        _ = try notesA.updateNote(id: created.id, content: editA, now: t1)
        _ = try notesB.updateNote(id: created.id, content: editB, now: t2)

        // B pushes newer edit first; A then syncs and must archive its older local edit as a conflict copy.
        await pair.coordB.syncNow()
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let allA = notesA.notes()
        let allB = notesB.notes()
        #expect(allA.count == 2)
        #expect(allB.count == 2)
        #expect(notesA.note(id: created.id)?.content == editB)
        #expect(notesB.note(id: created.id)?.content == editB)
        #expect(allA.contains { $0.id != created.id && $0.content.contains(editA) })
        #expect(allB.contains { $0.id != created.id && $0.content.contains(editA) })
    }

    @Test("Concurrent identical edits do not generate spurious conflict copies")
    func concurrentIdenticalEditsProduceNoConflictCopy() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let notesA = NotepadStore(store: pair.storeA)
        let notesB = NotepadStore(store: pair.storeB)

        let t0 = Date(timeIntervalSince1970: 1_700_003_000)
        let t1 = Date(timeIntervalSince1970: 1_700_003_010)
        let t2 = Date(timeIntervalSince1970: 1_700_003_020)

        let created = try notesA.createNote(content: "# Checklist\n- [ ] Item 1", now: t0)
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let identical = "# Checklist\n- [x] Item 1"
        _ = try notesA.updateNote(id: created.id, content: identical, now: t1)
        _ = try notesB.updateNote(id: created.id, content: identical, now: t2)

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()
        await pair.coordA.syncNow()

        #expect(notesA.notes().count == 1)
        #expect(notesB.notes().count == 1)
        #expect(notesA.note(id: created.id)?.content == identical)
        #expect(notesB.note(id: created.id)?.content == identical)
    }
}
