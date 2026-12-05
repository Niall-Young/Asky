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
}
