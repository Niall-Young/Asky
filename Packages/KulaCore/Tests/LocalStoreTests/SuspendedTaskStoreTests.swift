import Foundation
import Testing
import Contracts
@testable import LocalStore

@Suite struct SuspendedTaskStoreTests {
    @Test func migrationAndHighVersionRepair() throws {
        let db = try Database(path: ":memory:")
        for migration in Schema.migrations.prefix(19) { try db.execute(migration) }
        try db.execute("PRAGMA user_version = 19")
        try Schema.migrate(db)
        #expect(try db.scalarInt("PRAGMA user_version") == Schema.migrations.count)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM suspended_agent_tasks") == 0)
        try db.execute("DROP TABLE suspended_agent_tasks; PRAGMA user_version = 999")
        try Schema.migrate(db)
        try Schema.ensureRequiredTables(db)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE name LIKE 'suspended_agent_tasks%'") == 4)
    }

    @Test func protectedToolReceiptsSurviveReopenAndAtomicConsumption() async throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let cid = try ConversationStore(store).create(title: "test")
        let snapshots = SuspendedTaskStore(store)
        let now = Date()
        let calls: [JSONValue] = [
            ["id": "page", "function": ["name": "web_read_page"]],
            ["id": "lookup", "function": ["name": "calendar_list_calendars"]]
        ]
        let receipt = "{\"id\":\"real-calendar-id\"}"
        let delta: [JSONValue] = [
            ["role": "assistant", "tool_calls": .array(calls)],
            ["role": "tool", "tool_call_id": "page", "content": .string(String(repeating: "long", count: 80000))],
            ["role": "tool", "tool_call_id": "lookup", "content": .string(receipt)]
        ]
        let value = SuspendedAgentTaskSnapshot(formMessageID: "form", conversationID: cid, originalTaskID: "t",
            originalPrompt: "plan", formMarkdown: "asky-form", contextDelta: delta, createdAt: now)
        try snapshots.save(value)
        try snapshots.updateDraftAnswers(["name": ["Alice"]], for: "form")
        let reopened = SuspendedTaskStore(try LocalStore(root: root))
        let restored = try #require(reopened.snapshot(formMessageID: "form"))
        #expect(restored.contextDelta.last?["content"]?.stringValue == receipt)
        #expect(restored.draftAnswers == ["name": ["Alice"]])
        #expect(try JSONEncoder().encode(restored).count <= 65536)
        let resumeTime = now.addingTimeInterval(47 * 3600)
        async let first = snapshots.consumeForResume(formMessageID: "form", now: resumeTime)
        async let second = reopened.consumeForResume(formMessageID: "form", now: resumeTime)
        let consumed = try await [first, second].compactMap { $0 }
        #expect(consumed.count == 1)
        try snapshots.save(value)
        #expect(snapshots.snapshot(formMessageID: "form") == nil)
        #expect(try snapshots.purgeExpired(now: resumeTime.addingTimeInterval(86399)) == 0)
        #expect(try snapshots.purgeExpired(now: resumeTime.addingTimeInterval(86400)) == 1)
        try snapshots.save(value)
        try ConversationStore(store).delete(cid)
        #expect(try store.db.scalarInt("SELECT COUNT(*) FROM suspended_agent_tasks") == 0)
    }
}
