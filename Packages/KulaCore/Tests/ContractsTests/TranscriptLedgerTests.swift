import Foundation
import Testing
@testable import Contracts

@Suite(.timeLimit(.minutes(1)))
struct TranscriptLedgerTests {
    @Test func coalescedSnapshotsMatchEagerToolAndFormTranscript() {
        let time = Date(timeIntervalSince1970: 100)
        let narration = "正在查找 Swift 🧑🏽‍💻<asky-split/>checking"
        let reply = """
        已找到 result
        ```swift
        let marker = "<asky-split/>"
        ```
        <asky-split/>
        <asky-form>
        {"id":"title","type":"text","label":"标题"}
        </asky-form>
        """
        func replay(stride: Int) -> [TranscriptLedger.Entry] {
            var ledger = TranscriptLedger(conversationID: "chat")
            ledger.beginTask("t")
            for text in [narration, reply] {
                var raw = ""
                for character in text {
                    raw.append(character)
                    if raw.count.isMultiple(of: stride) {
                        ledger.applyStreamingSnapshot(taskID: "t", fullText: raw)
                    }
                }
                let draft = ledger.applyStreamingSnapshot(taskID: "t", fullText: raw)
                #expect(draft.map(\.text) == AgentMessageSplit.preview(text))
                if text == narration {
                    ledger.recordToolCall(taskID: "t", callID: "call", toolName: "lookup", createdAt: time)
                    ledger.applyToolResult(taskID: "t", callID: "call", status: .completed)
                } else {
                    ledger.commitFinalReply(taskID: "t", fullText: raw, createdAt: time)
                }
            }
            // Draft entries retain their first snapshot's wall-clock timestamp.
            // Independent replays must agree on every other field and the order.
            return ledger.entries.map { entry in
                var comparable = entry
                if entry.kind == .assistant {
                    #expect(entry.createdAt != nil)
                    comparable.createdAt = nil
                }
                return comparable
            }
        }
        let eager = replay(stride: 1)
        #expect(eager.map(\.kind) == [.toolNarration, .tool(.completed), .assistant])
        #expect(replay(stride: 7) == eager)
        #expect(replay(stride: 1024) == eager)
    }

    @Test func optimisticSendKeySurvivesPersistenceIDReplacementAndSnapshotRaces() {
        var ledger = TranscriptLedger(conversationID: "conv-1")
        let optimistic = ledger.appendOptimisticUserMessage(sendKey: "sk-1", text: "你好，查一下明天日程")
        #expect(optimistic.id == "sk-1")
        #expect(optimistic.stableID == "sk-1")
        #expect(optimistic.isOptimistic == true)
        #expect(ledger.entries.count == 1)

        // Persistence assigns a database row ID: `id` updates, `stableID` stays immutable (no list flicker).
        let confirmed = ledger.confirmPersistedUserMessage(sendKey: "sk-1", persistedID: "db-100", sequence: 1)
        #expect(confirmed?.id == "db-100")
        #expect(confirmed?.stableID == "sk-1")
        #expect(confirmed?.isOptimistic == false)
        #expect(ledger.entries.count == 1)
        #expect(ledger.entries[0].stableID == "sk-1")

        // Reverse race: snapshot with DB row arrives BEFORE `confirmPersistedUserMessage`.
        _ = ledger.appendOptimisticUserMessage(sendKey: "sk-2", text: "第二条消息")
        #expect(ledger.entries.count == 2)
        ledger.mergeHistorySnapshot([
            TranscriptLedger.Entry(id: "db-100", sendKey: "sk-1", conversationID: "conv-1", kind: .user, text: "你好，查一下明天日程", sequence: 1),
            TranscriptLedger.Entry(id: "db-101", sendKey: "sk-2", conversationID: "conv-1", kind: .user, text: "第二条消息", sequence: 2)
        ], mode: .refreshWindow)
        #expect(ledger.entries.count == 2)
        #expect(ledger.entries[1].id == "db-101")
        #expect(ledger.entries[1].stableID == "sk-2")
        #expect(ledger.entries[1].isOptimistic == false)

        // Late confirmation after snapshot merge remains idempotent.
        let lateConfirm = ledger.confirmPersistedUserMessage(sendKey: "sk-2", persistedID: "db-101", sequence: 2)
        #expect(lateConfirm?.stableID == "sk-2")
        #expect(ledger.entries.count == 2)
    }

    @Test func streamingAskySplitMaintainsStableBubbleIDsAcrossDeltasAndFinalCommit() {
        var ledger = TranscriptLedger(conversationID: "conv-split")
        let started = ledger.beginTask("task-1")
        #expect(started)

        let wave1 = ledger.applyStreamingDelta(taskID: "task-1", delta: "第一条气泡内容")
        #expect(wave1.count == 1)
        let bubble0ID = wave1[0].stableID
        #expect(wave1[0].isStreaming == true)

        // Crossing `<asky-split/>` mid-stream allocates bubble 1 without mutating bubble 0's stable ID.
        let wave2 = ledger.applyStreamingDelta(taskID: "task-1", delta: "<asky-split/>第二条")
        #expect(wave2.count == 2)
        #expect(wave2[0].stableID == bubble0ID)
        let bubble1ID = wave2[1].stableID
        #expect(bubble1ID != bubble0ID)

        let wave3 = ledger.applyStreamingDelta(taskID: "task-1", delta: "气泡补充<asky-split/>第三条")
        #expect(wave3.count == 3)
        #expect(wave3[0].stableID == bubble0ID)
        #expect(wave3[1].stableID == bubble1ID)
        let bubble2ID = wave3[2].stableID

        // Final commit preserves every bubble's exact stable ID and clears streaming flag.
        let committed = ledger.commitFinalReply(
            taskID: "task-1",
            fullText: "第一条气泡内容<asky-split/>第二条气泡补充<asky-split/>第三条",
            autoSplitLongProse: true
        )
        #expect(committed.count == 3)
        #expect(committed.map(\.stableID) == [bubble0ID, bubble1ID, bubble2ID])
        #expect(committed.allSatisfy { !$0.isStreaming })
        #expect(ledger.taskStates["task-1"] == .completed)
        #expect(ledger.activeTaskID == nil)
    }

    @Test func toolNarrationSolidifiesWithoutCollidingWithSubsequentAssistantBubbles() {
        var ledger = TranscriptLedger(conversationID: "conv-narr")
        let started = ledger.beginTask("t-narr")
        #expect(started)

        let draft = ledger.applyStreamingDelta(taskID: "t-narr", delta: "我先帮你查一下日历")
        #expect(draft.count == 1)
        let draftID = draft[0].stableID

        let toolEntry = ledger.recordToolCall(taskID: "t-narr", callID: "call-1", toolName: "calendar_search")
        #expect(toolEntry?.id == "call-1")

        // The streaming draft solidified in place into `.toolNarration` with the same `stableID`.
        let narrations = ledger.entries.filter { $0.kind == .toolNarration }
        #expect(narrations.count == 1)
        #expect(narrations[0].stableID == draftID)
        #expect(narrations[0].text == "我先帮你查一下日历")
        #expect(narrations[0].isStreaming == false)

        // Calling commitToolNarration again with empty buffer is a safe no-op.
        let secondNarration = ledger.commitToolNarration(taskID: "t-narr")
        #expect(secondNarration == nil)
        #expect(ledger.entries.filter { $0.kind == .toolNarration }.count == 1)

        // Subsequent tool result + final reply must get brand-new non-colliding bubble IDs.
        let applied = ledger.applyToolResult(taskID: "t-narr", callID: "call-1", status: .completed)
        #expect(applied)
        let reply = ledger.commitFinalReply(taskID: "t-narr", fullText: "明天下午 3 点有产品评审。<asky-split/>需要我设置提醒吗？")
        #expect(reply.count == 2)
        let allIDs = Set(ledger.entries.map(\.stableID))
        #expect(allIDs.count == ledger.entries.count)
        #expect(!reply.map(\.stableID).contains(draftID))
    }

    @Test func stopTerminalProtectionIsIrreversibleAgainstLateEvents() {
        var ledger = TranscriptLedger(conversationID: "conv-stop")
        let started = ledger.beginTask("t-stop")
        #expect(started)
        _ = ledger.applyStreamingDelta(taskID: "t-stop", delta: "正在查询")
        _ = ledger.recordToolCall(taskID: "t-stop", callID: "c-write", toolName: "calendar_create_event")
        let markedPending = ledger.applyToolResult(taskID: "t-stop", callID: "c-write", status: .pendingVerification)
        #expect(markedPending)
        _ = ledger.applyStreamingDelta(taskID: "t-stop", delta: "即将完成的草稿内容")

        let outcome = ledger.stop(taskID: "t-stop")
        #expect(outcome.stoppedTaskID == "t-stop")
        #expect(outcome.shouldRefillComposer == false)
        #expect(ledger.taskStates["t-stop"] == .cancelled)
        #expect(ledger.stoppedTaskIDs.contains("t-stop"))
        // Unpersisted streaming draft was discarded; solidified narration and tool call remain.
        #expect(ledger.entries.contains { $0.kind == .toolNarration })
        #expect(ledger.entries.contains { $0.id == "c-write" })
        #expect(!ledger.entries.contains { $0.isStreaming })
        let countAfterStop = ledger.entries.count

        // Late events after Stop must NEVER resurrect bubbles or revert state.
        let lateDelta = ledger.applyStreamingDelta(taskID: "t-stop", delta: "延迟到达的字")
        let lateSnapshot = ledger.applyStreamingSnapshot(taskID: "t-stop", fullText: "延迟快照")
        let lateCommit = ledger.commitFinalReply(taskID: "t-stop", fullText: "延迟终稿")
        let lateNarration = ledger.commitToolNarration(taskID: "t-stop")
        let lateCall = ledger.recordToolCall(taskID: "t-stop", callID: "c-late", toolName: "web_search")
        let lateRun = ledger.updateTaskState(taskID: "t-stop", state: .running)
        let lateComplete = ledger.updateTaskState(taskID: "t-stop", state: .completed)
        let lateRestart = ledger.beginTask("t-stop")
        #expect(lateDelta.isEmpty)
        #expect(lateSnapshot.isEmpty)
        #expect(lateCommit.isEmpty)
        #expect(lateNarration == nil)
        #expect(lateCall == nil)
        #expect(lateRun == false)
        #expect(lateComplete == false)
        #expect(lateRestart == false)
        #expect(ledger.entries.count == countAfterStop)
        #expect(ledger.taskStates["t-stop"] == .cancelled)

        // Late reconciliation for an existing `.pendingVerification` tool IS permitted.
        let reconciled = ledger.applyToolResult(taskID: "t-stop", callID: "c-write", status: .completed)
        #expect(reconciled)
        #expect(ledger.entries.first { $0.id == "c-write" }?.kind == .tool(.completed))
        // Once reconciled to `.completed`, further mutations on the stopped task are rejected.
        let secondMut = ledger.applyToolResult(taskID: "t-stop", callID: "c-write", status: .failed)
        #expect(secondMut == false)
    }

    @Test func queuedFollowUpTransitionsAndStopComposerDraftRefill() {
        var ledger = TranscriptLedger(conversationID: "conv-q")
        let started = ledger.beginTask("t-q")
        #expect(started)

        // Rejects empty follow-up with no attachments.
        let rejectedEmpty = ledger.enqueueFollowUp(.init(id: "empty", text: "   \n  "))
        #expect(rejectedEmpty == false)

        let att = AttachmentRef(kind: .text, path: "/tmp/note.txt", mimeType: "text/plain", byteSize: 42, temporary: true)
        let enq1 = ledger.enqueueFollowUp(.init(id: "q1", text: "第一条追问"))
        let enq2 = ledger.enqueueFollowUp(.init(id: "q2", text: "第二条追问", attachments: [att]))
        let enq3 = ledger.enqueueFollowUp(.init(id: "q3", text: "第三条追问"))
        #expect(enq1 && enq2 && enq3)
        #expect(ledger.queuedFollowUps.map(\.id) == ["q1", "q2", "q3"])

        // Edit in place preserves order.
        let edited2 = ledger.editFollowUp(id: "q2", newText: "修改后的第二条追问")
        #expect(edited2)
        #expect(ledger.queuedFollowUps[1].text == "修改后的第二条追问")
        #expect(ledger.queuedFollowUps[1].updatedAt != nil)

        // Editing a text-only item to blank removes it.
        let edited3 = ledger.editFollowUp(id: "q3", newText: "   ")
        #expect(edited3)
        #expect(ledger.queuedFollowUps.map(\.id) == ["q1", "q2"])

        // Remove explicit item.
        let removed = ledger.removeFollowUp(id: "q1")
        #expect(removed?.id == "q1")
        #expect(ledger.queuedFollowUps.map(\.id) == ["q2"])

        // Stop drains remaining queued follow-ups and merges them with any existing composer draft.
        let stopResult = ledger.stop(taskID: "t-q", currentComposerDraft: "当前草稿箱文字")
        #expect(stopResult.shouldRefillComposer == true)
        #expect(stopResult.drainedFollowUps.map(\.id) == ["q2"])
        #expect(stopResult.refillDraftText == "修改后的第二条追问\n当前草稿箱文字")
        #expect(stopResult.refillAttachments == [att])
        #expect(ledger.queuedFollowUps.isEmpty)

        // Normal completion dequeue flow.
        let started2 = ledger.beginTask("t-q2")
        let enq4 = ledger.enqueueFollowUp(.init(id: "q4", text: "下一轮问题"))
        #expect(started2 && enq4)
        let dequeued = ledger.dequeueAllFollowUps()
        #expect(dequeued.map(\.id) == ["q4"])
        #expect(ledger.queuedFollowUps.isEmpty)
    }

    @Test func historyPaginationMergeVanishGuardAndDeletionTombstones() {
        var ledger = TranscriptLedger(conversationID: "conv-hist", entries: [
            TranscriptLedger.Entry(id: "m-2", conversationID: "conv-hist", kind: .user, text: "旧问题 2", sequence: 2),
            TranscriptLedger.Entry(id: "m-3", conversationID: "conv-hist", kind: .assistant, text: "旧回答 2", sequence: 3)
        ])
        _ = ledger.appendOptimisticUserMessage(sendKey: "sk-live", text: "刚发的新问题")
        let started = ledger.beginTask("t-live")
        #expect(started)
        _ = ledger.applyStreamingDelta(taskID: "t-live", delta: "正在生成的新回答")

        // Stale refreshWindow snapshot missing optimistic & streaming rows must NEVER erase them (Vanish Guard).
        ledger.mergeHistorySnapshot([
            TranscriptLedger.Entry(id: "m-2", conversationID: "conv-hist", kind: .user, text: "旧问题 2", sequence: 2),
            TranscriptLedger.Entry(id: "m-3", conversationID: "conv-hist", kind: .assistant, text: "旧回答 2", sequence: 3)
        ], mode: .refreshWindow)
        #expect(ledger.entries.contains { $0.stableID == "sk-live" })
        #expect(ledger.entries.contains { $0.responseID == "t-live" && $0.isStreaming })

        // Prepending an older page adds only older unique rows at index 0 without touching active tail.
        ledger.mergeHistorySnapshot([
            TranscriptLedger.Entry(id: "m-1", conversationID: "conv-hist", kind: .user, text: "最早问题 1", sequence: 1),
            TranscriptLedger.Entry(id: "m-2", conversationID: "conv-hist", kind: .user, text: "旧问题 2", sequence: 2)
        ], mode: .prependOlderPage)
        #expect(ledger.entries.first?.id == "m-1")
        #expect(ledger.entries.filter { $0.id == "m-2" }.count == 1)
        #expect(ledger.entries.contains { $0.stableID == "sk-live" })

        // Explicit deletion tombstone permanently blocks stale snapshot resurrection.
        ledger.deleteEntries(idsOrSendKeys: ["m-2"])
        #expect(!ledger.entries.contains { $0.id == "m-2" })
        ledger.mergeHistorySnapshot([
            TranscriptLedger.Entry(id: "m-1", conversationID: "conv-hist", kind: .user, text: "最早问题 1", sequence: 1),
            TranscriptLedger.Entry(id: "m-2", conversationID: "conv-hist", kind: .user, text: "旧问题 2", sequence: 2),
            TranscriptLedger.Entry(id: "m-3", conversationID: "conv-hist", kind: .assistant, text: "旧回答 2", sequence: 3)
        ], mode: .refreshWindow)
        #expect(!ledger.entries.contains { $0.id == "m-2" })

        // Switching conversation replaces ledger cleanly.
        ledger.mergeHistorySnapshot([
            TranscriptLedger.Entry(id: "other-1", conversationID: "conv-other", kind: .user, text: "另一个会话")
        ], mode: .replaceConversation(conversationID: "conv-other"))
        #expect(ledger.conversationID == "conv-other")
        #expect(ledger.entries.map(\.id) == ["other-1"])
    }

    @Test func exhaustiveInterleavedRacePermutationsPreserveLedgerInvariants() {
        enum Op: CaseIterable {
            case confirmPersist
            case staleRefresh
            case deltaAfterSplit
            case stopTask
        }

        // Exercise all 24 permutations of the 4 core concurrent events (confirm, refresh, split delta, stop)
        // followed by late delta replay, verifying zero duplicates, stable `sendKey`, and irreversible stop.
        let core: [Op] = [.confirmPersist, .staleRefresh, .deltaAfterSplit, .stopTask]
        func permute(_ items: [Op]) -> [[Op]] {
            if items.count <= 1 { return [items] }
            var result: [[Op]] = []
            for idx in items.indices {
                var rest = items
                let picked = rest.remove(at: idx)
                for sub in permute(rest) {
                    result.append([picked] + sub)
                }
            }
            return result
        }

        for order in permute(core) {
            var ledger = TranscriptLedger(conversationID: "race")
            _ = ledger.appendOptimisticUserMessage(sendKey: "sk-race", text: "竞态测试消息")
            let started = ledger.beginTask("t-race")
            #expect(started)
            _ = ledger.applyStreamingDelta(taskID: "t-race", delta: "前半段")

            for op in order {
                switch op {
                case .confirmPersist:
                    _ = ledger.confirmPersistedUserMessage(sendKey: "sk-race", persistedID: "db-race", sequence: 1)
                case .staleRefresh:
                    ledger.mergeHistorySnapshot([
                        TranscriptLedger.Entry(id: "db-race", sendKey: "sk-race", conversationID: "race", kind: .user, text: "竞态测试消息", sequence: 1)
                    ], mode: .refreshWindow)
                case .deltaAfterSplit:
                    _ = ledger.applyStreamingDelta(taskID: "t-race", delta: "<asky-split/>后半段")
                case .stopTask:
                    _ = ledger.stop(taskID: "t-race")
                }
            }

            // Replay late delta after every permutation has executed `.stopTask`.
            let replayDelta = ledger.applyStreamingDelta(taskID: "t-race", delta: "不应该出现")
            let replayCommit = ledger.commitFinalReply(taskID: "t-race", fullText: "不应该复活")
            #expect(replayDelta.isEmpty)
            #expect(replayCommit.isEmpty)

            // Invariants:
            // 1. User message never vanished and never duplicated, keeping `stableID == "sk-race"`.
            let userRows = ledger.entries.filter { $0.kind == .user }
            #expect(userRows.count == 1)
            #expect(userRows[0].stableID == "sk-race")
            // 2. Zero unique-ID collisions.
            #expect(Set(ledger.entries.map(\.stableID)).count == ledger.entries.count)
            // 3. Stopped task has zero lingering streaming bubbles and stays `.cancelled`.
            #expect(ledger.taskStates["t-race"] == .cancelled)
            #expect(ledger.entries.allSatisfy { !$0.isStreaming })
        }
    }
}
