import AppKit
import Contracts

/// Transient presentation of one live turn's AI prose (pre-tool narrations, live drafts,
/// clarifications and final multi-bubble replies). History and notifications always use the
/// complete saved messages, even while text is still being revealed smoothly inside bubbles.
@MainActor @Observable
final class ReplyBubbleStream {
    private struct Entry {
        var item: ChatItem
        var plan: ReplyStreamMarkdown
        var revealed: Int
        var isDraft: Bool
    }

    private static let textIntervalMS = 34
    private static let initialDraftDelayMS = 32
    private static let firstFrameDelayMS = 95
    private static let betweenBubblesDelayMS = 110

    private(set) var visible: [ChatItem] = []
    private(set) var hiddenItemIDs: Set<String> = []
    private(set) var activeResponseID: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pendingDraft: (source: String, responseID: String)?
    @ObservationIgnored private var entries: [Entry] = []
    @ObservationIgnored private var finished = false

    @ObservationIgnored private var catchUpStep = 0

    static func stepSize(remainingSteps: Int, finished: Bool = false) -> Int {
        if finished || remainingSteps > 120 { return max(1, (remainingSteps + 5) / 6) }
        return remainingSteps <= 40 ? 1 : 2
    }

    func reset() {
        task?.cancel()
        task = nil
        pendingDraft = nil
        entries = []
        finished = false
        catchUpStep = 0
        activeResponseID = nil
        if !visible.isEmpty { visible = [] }
        if !hiddenItemIDs.isEmpty { hiddenItemIDs = [] }
    }

    /// Discards any unpersisted live draft without interrupting committed pre-tool narrations
    /// that are still revealing smoothly.
    func discardDraft() {
        pendingDraft = nil
        entries.removeAll(where: \.isDraft)
        if entries.isEmpty {
            reset()
        } else {
            syncPublishedState()
        }
    }

    func receive(_ source: String, responseID: String) {
        // Coalesce provider callbacks while preserving any committed narration ahead of the draft.
        activeResponseID = responseID
        pendingDraft = (source, responseID)
        if task == nil {
            schedule(after: visible.isEmpty && entries.isEmpty ? Self.initialDraftDelayMS : Self.textIntervalMS)
        }
    }

    func bubbleID(at index: Int) -> String {
        let assistantEntries = entries.filter { $0.isDraft || $0.item.kind == .assistant }
        return assistantEntries.indices.contains(index) ? assistantEntries[index].item.id : UUID().uuidString
    }

    func narrationBubbleID() -> String {
        if let activeDraft = entries.first(where: { $0.isDraft && $0.revealed > 0 }) {
            return activeDraft.item.id
        }
        return UUID().uuidString
    }

    /// Commits a pre-tool narration bubble so it reveals smoothly in-place instead of popping
    /// onto screen all at once, without replaying characters already revealed by a live draft.
    func commitNarration(_ item: ChatItem) {
        guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            discardDraft()
            return
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            discardDraft()
            return
        }
        activeResponseID = item.responseID ?? activeResponseID
        pendingDraft = nil
        let priorDraftRevealed = draftRevealedPrefix(matching: item.text)
        entries.removeAll(where: \.isDraft)
        let plan = ReplyStreamMarkdown(item.text, streaming: false)
        guard plan.count > 0 else {
            if entries.isEmpty { reset() } else { syncPublishedState() }
            return
        }
        let hadActiveCommitted = !entries.isEmpty
        entries.append(Entry(
            item: item,
            plan: plan,
            revealed: min(priorDraftRevealed, plan.count),
            isDraft: false
        ))
        if hadActiveCommitted && task != nil {
            syncPublishedState()
        } else {
            task?.cancel()
            task = nil
            advance()
        }
    }

    func finish(_ bubbles: [ChatItem]) {
        pendingDraft = nil
        // Form JSON is never a displayable prefix. Publish the complete interactive card.
        if bubbles.contains(where: { ChatReplyContent.resolve($0.text).form != nil }) {
            reset()
            return
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            reset()
            return
        }
        let drafts = entries.filter(\.isDraft)
        var priorDraftRevealed = drafts.reduce(0) { $0 + $1.revealed }
        let committedNarrations = entries.filter { !$0.isDraft && $0.item.kind == .toolNarration && $0.revealed < $0.plan.count }
        entries = committedNarrations
        finished = true
        activeResponseID = bubbles.first?.responseID ?? activeResponseID

        for (index, bubble) in bubbles.enumerated() {
            let plan = ReplyStreamMarkdown(bubble.text, streaming: false,
                                           continuing: drafts.indices.contains(index) ? drafts[index].plan : nil)
            guard plan.count > 0 else { continue }
            let carried = min(priorDraftRevealed, plan.count)
            priorDraftRevealed -= carried
            entries.append(Entry(item: bubble, plan: plan, revealed: carried, isDraft: false))
        }
        guard !entries.isEmpty else {
            reset()
            return
        }
        if !committedNarrations.isEmpty && task != nil {
            syncPublishedState()
        } else {
            task?.cancel()
            task = nil
            advance()
        }
    }

    private func schedule(after milliseconds: Int) {
        task = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.advance()
        }
    }

    private func draftRevealedPrefix(matching text: String) -> Int {
        let draftEntries = entries.filter(\.isDraft)
        guard !draftEntries.isEmpty else { return 0 }
        let revealedText = draftEntries.map { String($0.item.text.prefix($0.revealed)) }.joined()
        guard !revealedText.isEmpty, text.hasPrefix(revealedText) else { return 0 }
        return revealedText.count
    }

    private func applyDraft(source: String, responseID: String) {
        let committed = entries.filter { !$0.isDraft }
        let existingDrafts = entries.filter(\.isDraft)
        var priorDraftRevealed = existingDrafts.reduce(0) { $0 + $1.revealed }
        let parts = Self.previewParts(source)
        var newDrafts: [Entry] = []
        newDrafts.reserveCapacity(parts.count)
        for (index, text) in parts.enumerated() {
            let isLast = index == parts.count - 1
            let previous = existingDrafts.indices.contains(index) ? existingDrafts[index] : nil
            let plan = ReplyStreamMarkdown(text, streaming: !finished && isLast, continuing: previous?.plan)
            guard plan.count > 0 else { continue }
            let id = previous?.item.id ?? UUID().uuidString
            var item = ChatItem(id: id, kind: .assistant, text: text, responseID: responseID)
            if plan.count < text.count { item.text = String(text.prefix(plan.count)) }
            let carried = min(priorDraftRevealed, plan.count)
            priorDraftRevealed -= carried
            newDrafts.append(Entry(item: item, plan: plan, revealed: carried, isDraft: true))
        }
        entries = committed + newDrafts
    }

    private func syncPublishedState() {
        var nextVisible: [ChatItem] = []
        var nextHidden: Set<String> = []
        for entry in entries {
            if !entry.isDraft {
                nextHidden.insert(entry.item.id)
            }
            if entry.revealed > 0 {
                nextVisible.append(entry.item.streamingCopy(prefixLength: entry.revealed))
            }
        }
        visible = nextVisible
        hiddenItemIDs = nextHidden
    }

    private func advance() {
        task = nil
        if let draft = pendingDraft {
            pendingDraft = nil
            applyDraft(source: draft.source, responseID: draft.responseID)
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if finished {
                reset()
            } else {
                for index in entries.indices {
                    entries[index].revealed = entries[index].plan.count
                }
                syncPublishedState()
            }
            return
        }

        while let first = entries.first, !first.isDraft, first.item.kind == .toolNarration,
              first.revealed >= first.plan.count {
            entries.removeFirst()
        }

        guard !entries.isEmpty else {
            if finished || pendingDraft == nil { reset() }
            return
        }

        guard let activeIndex = entries.firstIndex(where: { $0.revealed < $0.plan.count }) else {
            if finished || !entries.contains(where: \.isDraft) {
                reset()
            } else {
                syncPublishedState()
            }
            return
        }

        let entry = entries[activeIndex]
        // Later bubbles must not accelerate the last few characters of this one.
        let remainingSteps = entry.plan.steps(after: entry.revealed)
        let wasEmpty = visible.isEmpty
        // Keep the initial six-frame budget as the backlog shrinks. Recomputing
        // a fraction alone would leave a long slow tail after every large burst.
        let proposed = Self.stepSize(remainingSteps: remainingSteps, finished: finished)
        if finished || remainingSteps > 120 { catchUpStep = max(catchUpStep, proposed) }
        let step = max(proposed, catchUpStep)
        let increment: Int
        if entry.revealed == 0 && entry.plan.steps == 2 && entry.isDraft {
            // Keep very short 2-char initial drafts whole on the first visible frame.
            increment = 2
        } else if entry.revealed == 0 && entry.plan.steps > 2 {
            increment = min(step, max(1, entry.plan.steps / 3))
        } else {
            increment = step
        }

        let nextLength = entry.plan.end(from: entry.revealed, advancing: increment)
        entries[activeIndex].revealed = nextLength

        let finishedActiveEntry = nextLength >= entry.plan.count
        let hasMoreUnrevealed = entries[(activeIndex + 1)...].contains { $0.revealed < $0.plan.count }

        if finishedActiveEntry && !entry.isDraft && entry.item.kind == .toolNarration {
            // The saved toolNarration in `AgentModel.items` already owns this exact ID and full text.
            entries.remove(at: activeIndex)
        }

        if finishedActiveEntry { catchUpStep = 0 }
        if finishedActiveEntry && !hasMoreUnrevealed {
            if entries.isEmpty || finished || !entries.contains(where: \.isDraft) {
                reset()
                return
            }
        }

        syncPublishedState()

        if !finishedActiveEntry || hasMoreUnrevealed {
            let delay: Int
            if catchUpStep > 0 {
                delay = Self.textIntervalMS
            } else if wasEmpty {
                delay = Self.firstFrameDelayMS
            } else if finishedActiveEntry {
                delay = Self.betweenBubblesDelayMS
            } else {
                delay = Self.textIntervalMS
            }
            schedule(after: delay)
        }
    }

    static func previewParts(_ source: String) -> [String] {
        var body = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("<asky-reaction>") {
            let reply = AgentReactionReply(body)
            guard reply.emoji != nil else { return [] }
            body = reply.text
        }
        // Never flash half a protocol delimiter, or raw fields from a pending form.
        for opener in ["<asky-form", "```asky-form"] {
            if let range = body.range(of: opener) { body = String(body[..<range.lowerBound]) }
        }
        for token in [AgentMessageSplit.marker, "<asky-reaction>", "<asky-form", "```asky-form"] {
            if let length = (1..<token.count).reversed().first(where: { body.hasSuffix(token.prefix($0)) }) {
                body.removeLast(length)
                break
            }
        }
        return AgentMessageSplit.split(body, autoSplitLongProse: false)
    }
}

private extension ChatItem {
    func streamingCopy(prefixLength: Int) -> ChatItem {
        var copy = self
        copy.text = String(text.prefix(prefixLength))
        copy.isStreaming = true
        return copy
    }
}
