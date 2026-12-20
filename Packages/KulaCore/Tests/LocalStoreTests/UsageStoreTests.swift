import Foundation
import Testing
@testable import LocalStore

@Suite struct UsageStoreTests {
    @Test func migrationBackfillsOnlyRetainedUserMessagesOnce() throws {
        let db = try Database(path: ":memory:")
        try db.execute(Schema.migrations[0])
        try db.execute("PRAGMA user_version = 1")
        try db.run("INSERT INTO conversations(id,title,created_at,updated_at) VALUES('c','',0,0)")
        for (seq, role) in ["user", "assistant", "tool", "user"].enumerated() {
            try db.run("INSERT INTO messages(id,conversation_id,seq,role,text,created_at) VALUES(?, 'c', ?, ?, '', 1000)",
                       [String(seq), seq, role])
        }
        try Schema.migrate(db)
        try Schema.migrate(db)
        let usage = UsageStore(db)
        let days = try usage.days()
        #expect(days.count == 1)
        #expect(days.first?.launcher == 0)
        #expect(days.first?.questions == 2)
        try db.run("DELETE FROM messages")
        #expect(try usage.days() == days)
    }

    @Test func promptsAndOpensShareLocalDaysAndRollbackWithMessages() throws {
        let db = try Database(path: ":memory:")
        try Schema.migrate(db)
        let usage = UsageStore(db)
        #expect(try usage.days().isEmpty)
        let store = ConversationStore(database: db)
        let id = try store.create(title: "Test")
        let now = Date()
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        try usage.recordLauncherOpen(at: yesterday)
        try usage.recordLauncherOpen(at: now)
        try usage.recordLauncherOpen(at: now)
        try store.append(conversationID: id, role: "user", text: "Hello", now: now)
        let source = try store.append(conversationID: id, role: "assistant", text: "Form", now: now)
        _ = try store.appendFormReply(sourceID: source.id, sourceConversationID: id, conversationID: id,
                                      text: "Answer", values: [:])
        enum Aborted: Error { case cancelled }
        do {
            try db.transaction {
                try store.append(conversationID: id, role: "user", text: "Failed")
                throw Aborted.cancelled
            }
        } catch Aborted.cancelled {}
        let days = try usage.days()
        #expect(days.map(\.launcher) == [1, 2])
        #expect(days.map(\.questions) == [0, 2])
        #expect(Calendar.current.isDate(try #require(days.first?.date), inSameDayAs: yesterday))
    }
}
