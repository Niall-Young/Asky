import Foundation
import Testing
import CloudSync
import LocalStore
import ToolService

@Suite("Memory CloudSync tests")
struct MemoryCloudSyncTests {
    private func makePair() async throws -> (
        base: URL,
        server: InMemoryCloudServer,
        storeA: LocalStore,
        storeB: LocalStore,
        memoryA: MarkdownMemoryFolder,
        memoryB: MarkdownMemoryFolder,
        coordA: CloudSyncCoordinator,
        coordB: CloudSyncCoordinator
    ) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudsync-memory-\(UUID().uuidString)", isDirectory: true)
        let storeA = try LocalStore(root: base.appendingPathComponent("MacA", isDirectory: true))
        let storeB = try LocalStore(root: base.appendingPathComponent("MacB", isDirectory: true))
        let memoryA = MarkdownMemoryFolder(storeA)
        let memoryB = MarkdownMemoryFolder(storeB)
        let server = InMemoryCloudServer()

        let coordA = CloudSyncCoordinator(
            store: storeA,
            memoryFolder: memoryA,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacA"),
            debounceNanoseconds: 20_000_000
        )
        let coordB = CloudSyncCoordinator(
            store: storeB,
            memoryFolder: memoryB,
            entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
            transport: await server.makeTransport(deviceID: "MacB"),
            debounceNanoseconds: 20_000_000
        )

        let prefs = CloudSyncPreferences(
            isEnabled: true,
            syncNotepad: false,
            syncSnippets: false,
            syncMemory: true,
            syncSettings: false
        )
        await coordA.updatePreferences(prefs)
        await coordB.updatePreferences(prefs)
        return (base, server, storeA, storeB, memoryA, memoryB, coordA, coordB)
    }

    @Test func journalStaysLocal() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try LocalStore(root: base)
        let folder = MarkdownMemoryFolder(store)
        try folder.add("WIP PR #42")
        try folder.evictEphemeralProgressToJournal(in: store)
        let adapter = MemorySyncAdapter(memoryFolder: folder, metadata: CloudSyncMetadataStore(store))
        try adapter.scanLocalChanges()
        let outbound = try adapter.collectOutboundChanges()
        #expect(outbound.saves.count == 1)
        #expect(outbound.saves.first?.entityID == "MEMORY.md")
        #expect(outbound.deletions.isEmpty)
        #expect(folder.topicFiles().isEmpty)
    }

    private func setMTime(_ date: Date, at url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    @Test("SOUL.md, MEMORY.md, and topic files sync creation, edits, and topic deletion")
    func soulMemoryAndTopicSync() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        try pair.memoryA.writeSoul("# Asky Soul\nSpeak concisely and directly.\n")
        try pair.memoryA.add("Prefers Swift 6 strict concurrency", section: "Preferences")
        try pair.memoryA.add("Uses SQLite with WAL mode", file: "architecture.md", description: "System architecture")

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        #expect(pair.memoryB.readSoul() == pair.memoryA.readSoul())
        #expect(pair.memoryB.read() == pair.memoryA.read())
        #expect(pair.memoryB.read("architecture.md") == pair.memoryA.read("architecture.md"))

        // Mac B edits SOUL.md and topic file with a newer modification timestamp.
        let future = Date().addingTimeInterval(60)
        try pair.memoryB.writeSoul("# Asky Soul\nUpdated persona on Mac B.\n")
        try pair.memoryB.add("Prefers Swift Testing over XCTest", file: "architecture.md")
        try setMTime(future, at: pair.memoryB.soulURL)
        try setMTime(future, at: pair.memoryB.root.appendingPathComponent("architecture.md"))

        await pair.coordB.syncNow()
        await pair.coordA.syncNow()

        #expect(pair.memoryA.readSoul().contains("Updated persona on Mac B."))
        #expect(pair.memoryA.read("architecture.md").contains("Prefers Swift Testing over XCTest"))

        // Mac A deletes topic file; deletion propagates to Mac B.
        try pair.memoryA.deleteTopicFile("architecture.md")
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        #expect(!FileManager.default.fileExists(atPath: pair.memoryB.root.appendingPathComponent("architecture.md").path))
        #expect(pair.memoryB.topicFiles().isEmpty)
    }

    @Test(".previous/ directory is strictly excluded from cloud upload and peer sync")
    func previousDirectoryStrictlyExcluded() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        try pair.memoryA.add("Normal memory entry", section: "About Me")
        let previousDirA = pair.memoryA.root.appendingPathComponent(".previous", isDirectory: true)
        try FileManager.default.createDirectory(at: previousDirA, withIntermediateDirectories: true)
        try "Local backup only - never upload".write(
            to: previousDirA.appendingPathComponent("MEMORY.md"),
            atomically: true,
            encoding: .utf8
        )
        try "Secret historical snapshot".write(
            to: previousDirA.appendingPathComponent("old-topic.md"),
            atomically: true,
            encoding: .utf8
        )

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let serverRecords = await pair.server.snapshotRecords()
        #expect(serverRecords.values.allSatisfy { !$0.entityID.contains(".previous") && $0.entityID != "old-topic.md" })
        for record in serverRecords.values {
            let text = String(decoding: record.payload, as: UTF8.self)
            #expect(!text.contains("Local backup only"))
            #expect(!text.contains("Secret historical snapshot"))
        }

        let previousDirB = pair.memoryB.root.appendingPathComponent(".previous", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: previousDirB.appendingPathComponent("old-topic.md").path))
        #expect(!FileManager.default.fileExists(atPath: previousDirB.appendingPathComponent("MEMORY.md").path))
    }

    @Test("Overwriting local MEMORY.md and topic file archives old content to .previous/")
    func remoteOverwriteArchivesLocalToPrevious() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        let past = Date().addingTimeInterval(-120)
        let future = Date().addingTimeInterval(60)

        let localMemoryB = "# Asky Memory\n\n## About Me\n- Mac B older local note\n"
        let localTopicB = "# project\n\n- Mac B older local topic\n"
        try FileManager.default.createDirectory(at: pair.memoryB.root, withIntermediateDirectories: true)
        try localMemoryB.write(to: pair.memoryB.indexURL, atomically: true, encoding: .utf8)
        let topicURLB = pair.memoryB.root.appendingPathComponent("project.md")
        try localTopicB.write(to: topicURLB, atomically: true, encoding: .utf8)
        try setMTime(past, at: pair.memoryB.indexURL)
        try setMTime(past, at: topicURLB)

        let remoteMemoryA = "# Asky Memory\n\n## About Me\n- Mac A newer authoritative note\n"
        let remoteTopicA = "# project\n\n- Mac A newer authoritative topic\n"
        try FileManager.default.createDirectory(at: pair.memoryA.root, withIntermediateDirectories: true)
        try remoteMemoryA.write(to: pair.memoryA.indexURL, atomically: true, encoding: .utf8)
        let topicURLA = pair.memoryA.root.appendingPathComponent("project.md")
        try remoteTopicA.write(to: topicURLA, atomically: true, encoding: .utf8)
        try setMTime(future, at: pair.memoryA.indexURL)
        try setMTime(future, at: topicURLA)

        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        // Active files on Mac B now match Mac A.
        #expect(pair.memoryB.read() == remoteMemoryA)
        #expect(pair.memoryB.read("project.md") == remoteTopicA)

        // Previous local contents were atomically archived to Mac B's Memory/.previous/.
        let previousDirB = pair.memoryB.root.appendingPathComponent(".previous", isDirectory: true)
        let archivedMemory = try String(contentsOf: previousDirB.appendingPathComponent("MEMORY.md"), encoding: .utf8)
        let archivedTopic = try String(contentsOf: previousDirB.appendingPathComponent("project.md"), encoding: .utf8)
        #expect(archivedMemory == localMemoryB)
        #expect(archivedTopic == localTopicB)
    }

    @Test("Core files SOUL.md and MEMORY.md are never deleted by remote tombstones")
    func coreFilesProtectedAgainstRemoteDeletionTombstones() async throws {
        let pair = try await makePair()
        defer { try? FileManager.default.removeItem(at: pair.base) }

        try pair.memoryA.writeSoul("# Asky Soul\nCore identity.\n")
        try pair.memoryA.add("Core index fact", section: "About Me")
        await pair.coordA.syncNow()
        await pair.coordB.syncNow()

        let soulBefore = pair.memoryB.readSoul()
        let memoryBefore = pair.memoryB.read()
        #expect(!soulBefore.isEmpty)
        #expect(!memoryBefore.isEmpty)

        // Inject remote deletion tombstones targeting SOUL.md and MEMORY.md from a rogue peer.
        let rogueTransport = await pair.server.makeTransport(deviceID: "RoguePeer")
        let futureDelete = Date().addingTimeInterval(300)
        _ = try await rogueTransport.pushChanges(CloudSyncBatchPush(deletions: [
            CloudSyncRecordDeletion(
                recordName: CloudSyncMetadataStore.recordName(entityType: CloudSyncDomain.memory.rawValue, entityID: MarkdownMemoryFolder.soulName),
                domain: .memory,
                entityID: MarkdownMemoryFolder.soulName,
                deletedAt: futureDelete
            ),
            CloudSyncRecordDeletion(
                recordName: CloudSyncMetadataStore.recordName(entityType: CloudSyncDomain.memory.rawValue, entityID: MarkdownMemoryFolder.indexName),
                domain: .memory,
                entityID: MarkdownMemoryFolder.indexName,
                deletedAt: futureDelete
            ),
        ]))

        await pair.coordB.syncNow()

        #expect(FileManager.default.fileExists(atPath: pair.memoryB.soulURL.path))
        #expect(FileManager.default.fileExists(atPath: pair.memoryB.indexURL.path))
        #expect(pair.memoryB.readSoul() == soulBefore)
        #expect(pair.memoryB.read() == memoryBefore)
    }
}
