import Contracts
import Foundation
import Testing
import os
@testable import LocalStore

@Suite struct TranscriptSnapshotTests {
    #if DEBUG
    @Test(arguments: [1, 16])
    func constantQueryCount(cards: Int) throws {
        let local = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let store = ConversationStore(local)
        let cid = try store.create(title: "Snapshot")
        let tasks = SuspendedTaskStore(local)
        var ids = Set<String>()
        for n in 0..<cards {
            let id = "tool-\(n)"
            let card = ToolResultCard(id: id, kind: .note, source: .notes, categoryTitle: "Note", headline: id)
            try store.append(conversationID: cid, role: "tool", text: id, id: id,
                             presentation: .init(toolName: "notes_append", toolStatus: .completed, resultCard: card))
            try ExecutionStore(local).upsert(.init(requestID: id, tool: "notes_append", argumentsDigest: id,
                origin: cid, taskID: "turn", status: .completed,
                result: .init(requestID: id, status: .completed, output: .object(["before": .string("old"), "after": .string(id)])),
                createdAt: Date(), updatedAt: Date()))
            let form = try store.append(conversationID: cid, role: "assistant", text: "asky-form")
            ids.insert(form.id)
            try tasks.save(.init(formMessageID: form.id, conversationID: cid, originalTaskID: "task-\(n)",
                originalPrompt: "p", formMarkdown: form.text, contextDelta: [], draftAnswers: ["field": [id]]))
        }
        let edge = try store.append(conversationID: cid, role: "user", text: "edge")
        let trace = OSAllocatedUnfairLock(initialState: [String]())
        local.db.statementObserver = { sql in trace.withLock { $0.append(sql) } }
        for page in [TranscriptSnapshot.Page.latest, .older(["transient", edge.id])] {
            trace.withLock { $0.removeAll() }
            let snapshot = try store.transcriptSnapshot(conversationID: cid, page: page, limit: 40,
                                                        draftIDs: ids.union(["missing"]))
            #expect(snapshot.records.count == cards)
            #expect(snapshot.drafts.count == cards)
            #expect(snapshot.validated["missing"] == nil)
            #expect(ids.isSubset(of: Set(snapshot.validated.keys)))
            let sql = trace.withLock { $0 }
            #expect(sql.filter { $0.hasPrefix("SELECT") }.count == 4)
            #expect(sql.first == "BEGIN DEFERRED")
            #expect(sql.last == "COMMIT")
        }
    }

    @Test func orderedTurnUpdatesAndFTSRollback() throws {
        let local = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let store = ConversationStore(local)
        let cid = try store.create(title: "Turn")
        let updates: [ConversationStore.MessageUpdate] = try (0..<12).map { index in
            let message = try store.append(conversationID: cid, role: "tool", text: "originaltoken \(index)…")
            return .init(id: message.id, presentation: .init(responseID: "turn", workSeconds: index))
        }
        let trace = OSAllocatedUnfairLock(initialState: [String]())
        local.db.statementObserver = { sql in trace.withLock { $0.append(sql) } }
        try store.updateMessages(updates, conversationID: cid)
        let sql = trace.withLock { $0 }
        #expect(sql.filter { $0 == "BEGIN IMMEDIATE" }.count == 1)
        #expect(sql.filter { $0 == "COMMIT" }.count == 1)
        #expect(sql.filter { $0.contains("messages_fts") }.isEmpty)
        #expect(store.responseMessages(conversationID: cid, responseID: "turn").compactMap { $0.presentation?.workSeconds } == Array(0..<12))
        let id = updates[0].id
        let cancelled = ConversationStore.MessageUpdate(id: id, text: "cancelledtoken", presentation: .init(toolStatus: .cancelled))
        try store.updateMessages([updates[1], cancelled, cancelled], conversationID: cid)
        #expect(trace.withLock { $0.filter { $0.contains("UPDATE messages_fts") }.count } == 1)
        #expect(store.search("cancelledtoken").map(\.id) == [id])
        #expect(store.search("originaltoken").count == 11)
        try local.db.execute("""
            CREATE TEMP TRIGGER fail_turn BEFORE UPDATE ON messages WHEN OLD.seq = 2
            BEGIN SELECT RAISE(ABORT, 'injected'); END
            """)
        #expect(throws: SQLiteError.self) {
            try store.updateMessages([.init(id: id, text: "rolledbacktoken", presentation: .init()), updates[1]], conversationID: cid)
        }
        #expect(trace.withLock { $0.contains("ROLLBACK") })
        #expect(store.message(id)?.presentation?.toolStatus == .cancelled)
        #expect(store.search("rolledbacktoken").isEmpty)
        #expect(store.search("cancelledtoken").map(\.id) == [id])
    }
    #endif

    @Test func walReaderDoesNotWaitForUncommittedWrite() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = try LocalStore(root: root)
        let store = ConversationStore(local)
        let cid = try store.create(title: "Lock")
        let message = try store.append(conversationID: cid, role: "assistant", text: "committed")
        #expect(store.message(message.id) == message)
        let writer = try Database(path: local.db.path)
        try writer.transaction {
            try writer.run("UPDATE messages SET text = 'uncommitted' WHERE id = ?", [message.id])
            let page = try store.transcriptSnapshot(conversationID: nil, page: .latest, limit: 40, draftIDs: [message.id])
            #expect(page.messages.first?.text == "committed")
            #expect(page.validated[message.id]?.text == "committed")
        }
        #expect(store.message(message.id)?.text == "uncommitted")
    }
}
