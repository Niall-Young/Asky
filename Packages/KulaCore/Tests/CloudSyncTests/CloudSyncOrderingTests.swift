import Contracts
import Foundation
import LocalStore
import Testing
@testable import CloudSync

@Suite("Reordered cloud deliveries")
struct CloudSyncOrderingTests {
    private actor Bridge: CloudSyncSettingsBridge {
        var current: SyncedGeneralSettingsPayload?
        func exportWhitelistedSettings() async -> SyncedGeneralSettingsPayload? { current }
        func applyWhitelistedSettings(_ payload: SyncedGeneralSettingsPayload) async throws { current = payload }
    }

    @Test func staleReplaysAndMismatchedIDs() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let metadata = CloudSyncMetadataStore(store)
        let notes = NotepadSyncAdapter(store: store, metadata: metadata)
        let snippets = SnippetSyncAdapter(store: store, metadata: metadata)
        let bridge = Bridge()
        let settings = SettingsSyncAdapter(metadata: metadata, bridge: bridge)
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        let last = first.addingTimeInterval(100)
        func record(_ domain: CloudSyncDomain, _ time: Date, id: String = "item", corrupt: Bool = false) throws -> CloudSyncRecord {
            let text = time == last ? "latest" : "stale"
            let payload: Data
            switch domain {
            case .notepad:
                payload = try JSONEncoder().encode(NotepadSyncPayload(note:
                    NoteItem(id: "item", content: text, createdAt: first, updatedAt: time)))
            case .snippets:
                payload = try JSONEncoder().encode(SnippetSyncPayload(snippet:
                    Snippet(id: "item", name: text, content: text, createdAt: first, updatedAt: time)))
            default:
                payload = try JSONEncoder().encode(SyncedGeneralSettingsPayload(appearance: text, updatedAt: time))
            }
            return CloudSyncRecord(recordName: domain.rawValue, recordType: domain.recordType, domain: domain,
                entityID: domain == .settings ? SettingsSyncAdapter.entityID : id, updatedAt: time,
                payload: corrupt ? Data([0xff]) : payload)
        }
        func burst(_ domain: CloudSyncDomain) throws -> [CloudSyncRecord] {
            try [record(domain, last), record(domain, last, corrupt: true)] +
                (0..<100).map { try record(domain, first.addingTimeInterval(Double($0))) }
        }
        func deletion(_ domain: CloudSyncDomain, _ time: Date) -> CloudSyncRecordDeletion {
            CloudSyncRecordDeletion(recordName: domain.rawValue, domain: domain, entityID: "item", deletedAt: time)
        }
        try notes.applyRemoteChanges(changed: burst(.notepad), deleted: [deletion(.notepad, first)])
        try snippets.applyRemoteChanges(changed: burst(.snippets), deleted: [deletion(.snippets, first)])
        try await settings.applyRemoteChanges(changed: burst(.settings))
        #expect(NotepadStore(store).note(id: "item")?.content == "latest")
        #expect(SnippetStore(store).snippet(id: "item")?.content == "latest")
        #expect(await bridge.current?.appearance == "latest")

        try notes.applyRemoteChanges(changed: [], deleted: [deletion(.notepad, last)])
        try snippets.applyRemoteChanges(changed: [], deleted: [deletion(.snippets, last)])
        let later = last.addingTimeInterval(1)
        try notes.applyRemoteChanges(changed: [record(.notepad, first), record(.notepad, later, id: "wrong")], deleted: [])
        try snippets.applyRemoteChanges(changed: [record(.snippets, first), record(.snippets, later, id: "wrong")], deleted: [])
        #expect(NotepadStore(store).note(id: "item") == nil)
        #expect(SnippetStore(store).snippet(id: "item") == nil)
        #expect(try metadata.pendingTombstones().isEmpty)
        try notes.applyRemoteChanges(changed: [record(.notepad, later)], deleted: [])
        try snippets.applyRemoteChanges(changed: [record(.snippets, later)], deleted: [])
        #expect(NotepadStore(store).note(id: "item") != nil)
        #expect(SnippetStore(store).snippet(id: "item") != nil)
    }
}
