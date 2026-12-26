import CloudSync
import Contracts
import Foundation
import LocalStore
import ToolService

private actor StressSettings: CloudSyncSettingsBridge {
    var value: SyncedGeneralSettingsPayload?
    func exportWhitelistedSettings() async -> SyncedGeneralSettingsPayload? { value }
    func applyWhitelistedSettings(_ payload: SyncedGeneralSettingsPayload) async throws { value = payload }
}

extension StressRun {
    func syncStorage() async throws {
        let repairRoot = root.appending(path: "repair")
        let store = try LocalStore(root: repairRoot)
        try await engine("sync.repair", count: full ? 40 : 8) { _ in
            try store.db.execute("""
                DROP TABLE cloud_sync_records;
                DROP TABLE cloud_sync_tombstones;
                DROP TABLE cloud_sync_engine_state;
                PRAGMA user_version = 999;
                """)
            let reopened = try LocalStore(root: repairRoot)
            guard try reopened.db.scalarInt("PRAGMA user_version") == 999,
                  try reopened.db.scalarInt("""
                      SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN
                      ('cloud_sync_records','cloud_sync_tombstones','cloud_sync_engine_state')
                      """) == 3 else { throw StressFailure("Incomplete cloud schema repair") }
            return 3
        }

        let a = try LocalStore(root: root.appending(path: "MacA"))
        let b = try LocalStore(root: root.appending(path: "MacB"))
        let server = InMemoryCloudServer()
        let sa = StressSettings(), sb = StressSettings()
        func device(_ store: LocalStore, _ bridge: StressSettings) async -> CloudSyncCoordinator {
            let coordinator = CloudSyncCoordinator(store: store, settingsBridge: bridge,
                entitlementChecker: StubCloudSyncEntitlementChecker(isEntitled: true),
                transport: await server.makeTransport(deviceID: store.root.lastPathComponent))
            await coordinator.updatePreferences(.init(isEnabled: true, syncNotepad: true, syncSnippets: true,
                                                      syncMemory: true, syncSettings: true))
            return coordinator
        }
        let push = await device(a, sa), pull = await device(b, sb)
        let notes = NotepadStore(store: a), remote = NotepadStore(store: b)
        let memory = MarkdownMemoryFolder(a), replica = MarkdownMemoryFolder(b)
        let batch = full ? 64 : 16
        let probe = StressProbe(ping: false)
        var writes = [Double](), exports = [Double](), imports = [Double](), conflicts = [Double]()
        for i in 0..<(full ? 12 : 4) {
            let now = Date(timeIntervalSince1970: 1_700_000_000 + Double(i * 100))
            let start = Tick.now
            let ids = try await background {
                try (0..<batch).map { j in
                    let key = "item-\(i)-\(j)"
                    SnippetStore(a).upsert(Snippet(id: key, name: key, content: "body \(key)"))
                    try memory.add("Remember \(key)", file: "\(key).md", description: key)
                    return try notes.createNote(content: "# \(key)\nfixture", now: now).id
                }
            }
            let appearance = i.isMultiple(of: 2) ? "dark" : "light"
            try await sa.applyWhitelistedSettings(.init(appearance: appearance, updatedAt: now))
            writes.append(elapsed(start))
            let export = Tick.now
            await push.syncNow()
            exports.append(elapsed(export))
            let fetch = Tick.now
            await pull.syncNow()
            imports.append(elapsed(fetch))
            guard await sb.value?.appearance == appearance else { throw StressFailure("Settings mismatch") }
            for (j, id) in ids.enumerated() {
                let key = "item-\(i)-\(j)"
                guard remote.note(id: id)?.content == "# \(key)\nfixture",
                      SnippetStore(b).snippet(id: key)?.content == "body \(key)",
                      replica.read("\(key).md").contains("Remember \(key)") else {
                    throw StressFailure("Incomplete sync for \(key)")
                }
            }
            let conflict = Tick.now
            let older = "Offline Mac A \(i)", newer = "Offline Mac B \(i)"
            _ = try notes.updateNote(id: ids[0], content: older, now: now.addingTimeInterval(10))
            _ = try remote.updateNote(id: ids[0], content: newer, now: now.addingTimeInterval(20))
            await push.syncNow()
            await pull.syncNow()
            await push.syncNow()
            conflicts.append(elapsed(conflict))
            guard notes.note(id: ids[0])?.content == newer, remote.note(id: ids[0])?.content == newer,
                  let copy = remote.notes().first(where: { $0.content.contains(older) }),
                  notes.note(id: copy.id)?.content == copy.content,
                  await push.currentStatus().lastErrorMessage == nil,
                  await pull.currentStatus().lastErrorMessage == nil else {
                throw StressFailure("Conflict failed to converge")
            }
        }
        await push.stop()
        await pull.stop()
        let row = try await probe.finish("sync.write", writes, ["batchPerDomain": Double(batch)])
        rows.append(row)
        for (name, values) in [("export", exports), ("pull", imports), ("conflict", conflicts)] {
            rows.append(StressRow(name: "sync." + name, latency: StressMetrics(values), startMB: row.startMB,
                                  peakMB: row.peakMB, endMB: row.endMB, deltaMB: row.deltaMB,
                                  hitch: nil, details: row.details))
        }
    }
}
