import Foundation
import Testing
import LocalStore

/// Regression: eligibility filters must be applied inside SQL, before `LIMIT`. Filtering after the
/// limit lets newer ineligible rows (tool rows, the current conversation, messages already present in
/// the prompt) consume the bounded recall, so eligible older history is silently never returned.
@Suite struct HistorySearchFilterTests {
    private func makeHistory() throws -> (LocalStore, ConversationStore) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let local = try LocalStore(inMemoryWithRoot: root)
        return (local, ConversationStore(local))
    }

    @Test func ineligibleRowsNeverConsumeTheResultLimit() throws {
        let (_, history) = try makeHistory()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let current = try history.create(title: "current", now: base)
        let older = try history.create(title: "older", now: base)

        // Eligible older history that must survive the bounded recall.
        let oldUser = try history.append(conversationID: older, role: "user",
                                         text: "千岛湖照片整理", now: base.addingTimeInterval(1))
        let oldAssistant = try history.append(conversationID: older, role: "assistant",
                                              text: "千岛湖照片已整理", now: base.addingTimeInterval(2))
        // Already in the prompt, so it must be excluded by ID as well.
        let alreadyUsed = try history.append(conversationID: older, role: "user",
                                             text: "千岛湖照片已用", now: base.addingTimeInterval(3))

        // Newer rows that are all ineligible for this turn: wrong role, or the current conversation.
        for index in 0..<30 {
            let isTool = index.isMultiple(of: 2)
            try history.append(conversationID: isTool ? older : current, role: isTool ? "tool" : "user",
                               text: "千岛湖照片 \(index)", now: base.addingTimeInterval(10 + Double(index)))
        }

        let filter = HistorySearchFilter(roles: ["user", "assistant"], excludingConversationID: current)
        // Trigram index path: filters run before LIMIT, newest eligible first.
        #expect(history.search("千岛湖", limit: 5, filter: filter).map(\.id) == [alreadyUsed.id, oldAssistant.id, oldUser.id])
        #expect(history.search("千岛湖", limit: 1, filter: filter).map(\.id) == [alreadyUsed.id])
        // Short tokens cannot use the index and fall back to LIKE; the same filters must still apply.
        #expect(history.search("照片", limit: 5, filter: filter).map(\.id) == [alreadyUsed.id, oldAssistant.id, oldUser.id])
        #expect(history.search("湖", limit: 5, filter: filter).map(\.id) == [alreadyUsed.id, oldAssistant.id, oldUser.id])

        // Messages already used by the prompt are excluded before LIMIT too.
        let used = HistorySearchFilter(roles: ["user", "assistant"], excludingConversationID: current,
                                       excludingMessageIDs: [alreadyUsed.id])
        #expect(history.search("千岛湖", limit: 5, filter: used).map(\.id) == [oldAssistant.id, oldUser.id])
        #expect(history.search("照片", limit: 5, filter: used).map(\.id) == [oldAssistant.id, oldUser.id])
    }

    @Test func largeFiltersApplyBeforeLimit() throws {
        let (_, history) = try makeHistory()
        let cid = try history.create(title: "history")
        let kept = try history.append(conversationID: cid, role: "user", text: "needle")
        let hidden = try history.append(conversationID: cid, role: "user", text: "needle")
        let ids = [hidden.id] + (0..<2000).map(String.init)
        #expect(history.existingMessageIDs(ids + [kept.id]) == [kept.id, hidden.id])
        let filter = HistorySearchFilter(excludingMessageIDs: Set(ids))
        #expect(history.search("needle", limit: 1, filter: filter).map(\.id) == [kept.id])
    }

    @Test func unfilteredSearchKeepsOriginalSemantics() throws {
        let (_, history) = try makeHistory()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let cid = try history.create(title: "all", now: base)
        for index in 0..<6 {
            try history.append(conversationID: cid, role: index.isMultiple(of: 2) ? "tool" : "user",
                               text: "会议纪要 \(index)", now: base.addingTimeInterval(Double(index)))
        }
        // Default filter: every role, newest first, bounded by LIMIT only.
        #expect(history.search("会议纪要", limit: 3).map(\.text) == ["会议纪要 5", "会议纪要 4", "会议纪要 3"])
        #expect(history.search("会议", limit: 3).map(\.text) == ["会议纪要 5", "会议纪要 4", "会议纪要 3"])
        #expect(history.search("会议纪要", limit: 0).isEmpty)
        #expect(history.search("   ").isEmpty)
        #expect(history.search("100%").isEmpty)
    }

    /// Regression: background recall must not share the primary connection's lock. An isolated reader
    /// keeps its own connection, so a long scan there cannot stall appends on the main thread.
    @Test func isolatedReaderKeepsItsOwnConnectionAndWritesStillProceed() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = try LocalStore(root: root)
        let history = ConversationStore(local)
        let cid = try history.create(title: "isolated")
        for index in 0..<20 {
            try history.append(conversationID: cid, role: "user", text: "会议纪要 \(index)")
        }

        let reader = try #require(local.db.isolatedReader(), "file-backed stores must expose an isolated reader")
        // Hold a read transaction open on the reader for the whole test.
        try reader.execute("BEGIN")
        #expect(try reader.scalarInt("SELECT COUNT(*) FROM messages") == 20)

        // A write on the primary connection must still succeed while the reader holds its snapshot.
        // Sharing one handle would fail here with "cannot start a transaction within a transaction".
        let appended = try history.append(conversationID: cid, role: "user", text: "会议纪要 新增")
        #expect(history.message(appended.id, conversationID: cid)?.text == "会议纪要 新增")
        #expect(try reader.scalarInt("SELECT COUNT(*) FROM messages") == 20)
        try reader.execute("ROLLBACK")

        // Isolated recall must return exactly what the shared connection returns.
        let filter = HistorySearchFilter(roles: ["user", "assistant"])
        #expect(history.searchIsolated("会议", limit: 5, filter: filter).map(\.id)
                == history.search("会议", limit: 5, filter: filter).map(\.id))
    }

    @Test func inMemoryStoresFallBackToTheSharedConnection() throws {
        let (local, history) = try makeHistory()
        #expect(local.db.isolatedReader() == nil, "in-memory data lives only in the original handle")
        let cid = try history.create(title: "memory")
        let message = try history.append(conversationID: cid, role: "user", text: "会议纪要")
        #expect(history.searchIsolated("会议", limit: 5).map(\.id) == [message.id])
        #expect(history.existingMessageIDs([message.id, "missing"]) == [message.id])
    }

    @Test func existingMessageIDsDropsRowsDeletedDuringAnIsolatedRead() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = try LocalStore(root: root)
        let history = ConversationStore(local)
        let cid = try history.create(title: "deleted")
        let kept = try history.append(conversationID: cid, role: "user", text: "会议纪要 保留")
        let removed = try history.append(conversationID: cid, role: "user", text: "会议纪要 删除")

        // The isolated snapshot still contains both rows; the revalidation must drop the deleted one.
        let recalled = history.searchIsolated("会议", limit: 5).map(\.id)
        #expect(recalled == [removed.id, kept.id])
        try local.db.run("DELETE FROM messages WHERE id = ?", [removed.id])
        #expect(history.existingMessageIDs(recalled) == [kept.id])
        #expect(history.existingMessageIDs([]).isEmpty)
    }
}
