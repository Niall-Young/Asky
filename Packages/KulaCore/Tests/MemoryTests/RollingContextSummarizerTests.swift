import Foundation
import Testing
import LocalStore
import ToolService
@testable import Memory

private actor PromptCapture {
    var value = ""
    func set(_ text: String) { value = text }
}

@Suite(.timeLimit(.minutes(1))) struct RollingContextSummarizerTests {
    private func makeStore() throws -> (LocalStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "Asky-rolling-\(UUID())")
        let store = try LocalStore(root: dir)
        return (store, dir)
    }

    @Test func summarizesRolledOutDialogueAndClearsPendingMarker() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let conversations = ConversationStore(store)
        let cid = try conversations.create(title: "Trip")
        for i in 1...6 {
            _ = try conversations.append(conversationID: cid, role: "user", text: "第\(i)轮约束：预算 \(i * 1000) 元")
            _ = try conversations.append(conversationID: cid, role: "assistant", text: "已记录第\(i)轮方案")
        }

        // Establish initial anchor with a generous limit, then force rollover with a tight limit.
        let initial = conversations.anchoredDialogue(in: store, maxBytes: 40_000, rolloverBytes: 20_000, maxMessages: 80, rolloverMessages: 40)
        #expect(initial.count == 12)
        #expect(store.setting(ConversationStore.historyRolloverPendingFromKey) == nil)

        let rolled = conversations.anchoredDialogue(in: store, maxBytes: 40_000, rolloverBytes: 20_000, maxMessages: 6, rolloverMessages: 4)
        #expect(rolled.count == 4)
        #expect(store.setting(ConversationStore.historyRolloverPendingFromKey) == initial.first?.id)

        let captured = PromptCapture()
        let summarizer = RollingContextSummarizer(store: store) { _, user in
            await captured.set(user)
            return "<think>整理中</think>\n- [旅行规划] 预算逐步调整，需继续确认最终行程"
        }
        #expect(summarizer.isDue)
        let updated = await summarizer.run()
        #expect(updated)
        let folder = MarkdownMemoryFolder(store)
        let summary = try #require(folder.search("旅行规划").first { $0.file == "history/summary" })
        #expect(summary.title == "Trip" && summary.day.count == 10)
        #expect(folder.search("旅行规划", excludingConversationID: cid).isEmpty)
        let capturedUserPrompt = await captured.value
        #expect(capturedUserPrompt.contains("第1轮约束"))
        #expect(!capturedUserPrompt.contains("第6轮约束")) // Still inside the active window.
        #expect(store.setting(ConversationStore.historyRolloverSummarySettingKey) == "- [旅行规划] 预算逐步调整，需继续确认最终行程")
        #expect(store.setting(ConversationStore.historyRolloverPendingFromKey) == nil)
        #expect(store.setting(ConversationStore.historyRolloverSummarizedAnchorKey) == rolled.first?.id)
    }

    @Test func noneReplyClearsSummaryAndDeletionPreventsResurrection() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let conversations = ConversationStore(store)
        let cid = try conversations.create(title: "Chat")
        for i in 1...5 {
            _ = try conversations.append(conversationID: cid, role: "user", text: "闲聊 \(i)")
            _ = try conversations.append(conversationID: cid, role: "assistant", text: "回复 \(i)")
        }

        _ = conversations.anchoredDialogue(in: store, maxBytes: 40_000, rolloverBytes: 20_000, maxMessages: 80, rolloverMessages: 40)
        _ = conversations.anchoredDialogue(in: store, maxBytes: 40_000, rolloverBytes: 20_000, maxMessages: 4, rolloverMessages: 2)
        store.setSetting(ConversationStore.historyRolloverSummarySettingKey, "旧摘要")

        let noneSummarizer = RollingContextSummarizer(store: store) { _, _ in "NONE" }
        #expect(await noneSummarizer.run())
        #expect(store.setting(ConversationStore.historyRolloverSummarySettingKey) == nil)

        // Re-trigger rollover and simulate user deleting history while summarization is in flight.
        _ = try conversations.append(conversationID: cid, role: "user", text: "新消息 A")
        _ = try conversations.append(conversationID: cid, role: "assistant", text: "新回复 A")
        _ = try conversations.append(conversationID: cid, role: "user", text: "新消息 B")
        _ = try conversations.append(conversationID: cid, role: "assistant", text: "新回复 B")
        _ = conversations.anchoredDialogue(in: store, maxBytes: 40_000, rolloverBytes: 20_000, maxMessages: 4, rolloverMessages: 2)
        #expect(store.setting(ConversationStore.historyRolloverPendingFromKey) != nil)

        let historyService = ConversationHistoryService(store: store)
        let racingSummarizer = RollingContextSummarizer(store: store) { _, _ in
            // User deletes conversation before summary completes.
            _ = try? await historyService.delete(cid)
            return "- [已删除话题] 不应复活"
        }
        let wrote = await racingSummarizer.run()
        #expect(!wrote)
        #expect(store.setting(ConversationStore.historyRolloverSummarySettingKey) == nil)
    }
}
