import Foundation
import Testing
import LocalStore
import ToolService

@Test func suspendedTasksExpireWithManagedStorage() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LocalStore(root: root)
    let cid = try ConversationStore(store).create(title: "test")
    let now = Date()
    let snapshots = SuspendedTaskStore(store)
    try snapshots.save(.init(formMessageID: "form", conversationID: cid, originalTaskID: "t",
        originalPrompt: "plan", formMarkdown: "asky-form", contextDelta: [], createdAt: now))
    #expect(ManagedStorageSweeper.sweepStoreDirectories(store: store, now: now).expiredSuspendedTasks == 0)
    #expect(ManagedStorageSweeper.sweepStoreDirectories(store: store, now: now.addingTimeInterval(49 * 3600)).expiredSuspendedTasks == 1)
    #expect(snapshots.snapshot(formMessageID: "form", now: now) == nil)
}
