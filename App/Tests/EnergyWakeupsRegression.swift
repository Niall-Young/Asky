import Foundation
import LocalStore
import Memory
import ToolService
@testable import Asky

@main @MainActor
enum EnergyWakeupsRegression {
    static func main() async throws {
        let idle = AppUpdater.wakeDelay(ready: false, remaining: 21_600)
        let ready = AppUpdater.wakeDelay(ready: true, remaining: 21_600)
        precondition(idle == (.seconds(21_600), .seconds(300)))
        precondition(ready == (.seconds(60), .seconds(15)))
        precondition(AppUpdater.wakeDelay(ready: false, remaining: 900).delay == .seconds(900))
        precondition(AppUpdater.wakeDelay(ready: false, remaining: 90_000).delay == idle.delay)
        precondition(AppUpdater.wakeDelay(ready: false, remaining: -1).delay == .zero)
        precondition(AppUpdater.wakeDelay(ready: true, remaining: 30).delay == .seconds(30))
        print("Updater passed (idle 21600s, ready 60s, bounded remaining delay)")

        let animate = EmptyComposerDitherBackdrop.shouldAnimate
        precondition(animate(true, false, false))
        precondition(!animate(false, false, false))
        precondition(!animate(true, true, false))
        precondition(!animate(true, false, true))
        print("Backdrop passed (inactive, reduced motion and settled states paused)")

        var reads: [SystemPermission] = []
        let permissions = PermissionSettingsModel(readState: { reads.append($0); return .denied })
        await permissions.refresh()
        precondition(reads.contains(.fullDiskAccess))
        reads.removeAll()
        await permissions.poll()
        precondition(reads == PermissionSettingsModel.permissions.filter { $0 != .fullDiskAccess })
        print("Permissions passed (full disk access excluded from periodic reads)")

        try await checkMaintenance()
    }

    private static func checkMaintenance() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(inMemoryWithRoot: root)
        let memory = MemoryFolder(store)
        try FileManager.default.createDirectory(at: memory.root, withIntermediateDirectories: true)
        let maintenance = MemoryMaintenance()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func expectCredentialRead(_ expected: Bool, after seconds: TimeInterval = 0,
                                  enabled: Bool = true, line: UInt = #line) async {
            var count = 0
            await maintenance.run(store: store, memory: memory, memoryEnabled: enabled,
                                  now: now.addingTimeInterval(seconds)) {
                count += 1
                return nil
            }
            precondition(count == (expected ? 1 : 0), "Expected credential read \(expected), got \(count)", line: line)
        }

        await expectCredentialRead(false)
        try String(repeating: "文", count: 2500).write(to: memory.indexURL, atomically: true, encoding: .utf8)
        await expectCredentialRead(false)
        await expectCredentialRead(false, after: 300)
        try String(repeating: "x", count: MemoryFolder.maxIndexCharacters + 1)
            .write(to: memory.indexURL, atomically: true, encoding: .utf8)
        store.setSetting("memory.consolidate.last", String(now.timeIntervalSince1970))
        await expectCredentialRead(false, after: 300)
        await expectCredentialRead(true, after: 21_600)
        store.setSetting("memory.consolidate.last", nil)
        await expectCredentialRead(true)
        try FileManager.default.removeItem(at: memory.indexURL)

        let id = "conversation:queued"
        try SourceStore(store).upsert(SourceRecord(id: id, kind: "conversation", title: "", permissions: [.extraction]))
        try ExtractionQueue(store).enqueue(id, now: now)
        await expectCredentialRead(false, after: 179)
        await expectCredentialRead(true, after: 180)
        precondition(ExtractionQueue(store).count == 1)
        try SourceStore(store).upsert(SourceRecord(id: id, kind: "conversation", title: "", permissions: .none))
        await expectCredentialRead(false, after: 300)
        _ = try ExtractionQueue(store).takeBatch(max: 1)

        MemoryConsolidator.markDirty(store)
        await expectCredentialRead(true)
        store.setSetting("memory.consolidate.last", String(now.timeIntervalSince1970))
        await expectCredentialRead(false, after: 300)
        await expectCredentialRead(true, after: 21_600)
        await expectCredentialRead(false, after: 21_600, enabled: false)
        store.setSetting(ConversationStore.historyRolloverPendingFromKey, "previous")
        store.setSetting(ConversationStore.historyAnchorSettingKey, "current")
        await expectCredentialRead(true, enabled: false)
        print("Maintenance passed (zero idle credential reads, extraction, consolidation and rollover checked)")
    }
}
