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

    var isPresenting: Bool { !visible.isEmpty || !hiddenItemIDs.isEmpty }

    @ObservationIgnored var onSettled: (@MainActor () -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pendingDraft: (responseID: String, parts: @MainActor () -> [String])?
    @ObservationIgnored private var presentationVisible = true
    @ObservationIgnored var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    @ObservationIgnored var makeID: () -> String = { UUID().uuidString }
    @ObservationIgnored private var entries: [Entry] = []
    @ObservationIgnored private var finished = false

    /// Bounded per-tick step size so short narrations feel gentle and long replies never
    /// dump tens of characters in a single frame or trigger sudden layout jumps.
    static func stepSize(remainingSteps: Int) -> Int {
        switch remainingSteps {
        case ...40: return 1
        case 41...180: return 2
        case 181...420: return 3
        default: return 4
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        pendingDraft = nil
        entries = []
        finished = false
        if !visible.isEmpty { visible = [] }
        if !hiddenItemIDs.isEmpty { hiddenItemIDs = [] }
        let settled = onSettled
        onSettled = nil
        settled?()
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

    /// Read the latest raw buffer only on demand. Retaining a String snapshot here would
    /// also force the next provider append to copy the entire buffer.
    func requestDraft(responseID: String, parts: @escaping @MainActor () -> [String]) {
        pendingDraft = (responseID, parts)
        if presentationVisible && task == nil {
            schedule(after: visible.isEmpty && entries.isEmpty ? Self.initialDraftDelayMS : Self.textIntervalMS)
        }
    }

    func receive(_ source: String, responseID: String) {
        requestDraft(responseID: responseID) { Self.previewParts(source) }
    }

    /// Reconcile without advancing the typewriter, including immediately before a terminal
    /// ledger transition (after that transition the ledger rejects further snapshots).
    func flushDraft() {
        guard let draft = pendingDraft else { return }
        pendingDraft = nil
        applyDraft(parts: draft.parts(), responseID: draft.responseID)
    }

    func setPresentationVisible(_ visible: Bool) {
        guard presentationVisible != visible else { return }
        presentationVisible = visible
        task?.cancel()
        task = nil
        if finished {
            reset()
            return
        }
        flushDraft()
        // Saved narrations are already in the transcript. Keep live draft identities and
        // resume at the latest safe Markdown prefix without replaying hidden frames.
        entries.removeAll { !$0.isDraft }
        if visible {
            for index in entries.indices { entries[index].revealed = entries[index].plan.count }
            syncPublishedState()
        } else {
            self.visible = []
            hiddenItemIDs = []
        }
    }

    func bubbleID(at index: Int) -> String {
        let assistantEntries = entries.filter { $0.isDraft || $0.item.kind == .assistant }
        return assistantEntries.indices.contains(index) ? assistantEntries[index].item.id : makeID()
    }

    func narrationBubbleID() -> String {
        if let activeDraft = entries.first(where: { $0.isDraft && $0.revealed > 0 }) {
            return activeDraft.item.id
        }
        return makeID()
    }

    /// Commits a pre-tool narration bubble so it reveals smoothly in-place instead of popping
    /// onto screen all at once, without replaying characters already revealed by a live draft.
    func commitNarration(_ item: ChatItem) {
        guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            discardDraft()
            return
        }
        if !presentationVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            discardDraft()
            return
        }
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
        if !presentationVisible || bubbles.contains(where: { ChatReplyContent.resolve($0.text).form != nil }) {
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
        task = Task { [weak self, sleep] in
            do { try await sleep(.milliseconds(milliseconds)) } catch { return }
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

    private func applyDraft(parts: [String], responseID: String) {
        let committed = entries.filter { !$0.isDraft }
        let existingDrafts = entries.filter(\.isDraft)
        var priorDraftRevealed = existingDrafts.reduce(0) { $0 + $1.revealed }
        var newDrafts: [Entry] = []
        newDrafts.reserveCapacity(parts.count)
        for (index, text) in parts.enumerated() {
            let isLast = index == parts.count - 1
            let previous = existingDrafts.indices.contains(index) ? existingDrafts[index] : nil
            let plan = ReplyStreamMarkdown(text, streaming: !finished && isLast, continuing: previous?.plan)
            guard plan.count > 0 else { continue }
            let id = previous?.item.id ?? makeID()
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
        guard presentationVisible else { return }
        task = nil
        flushDraft()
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
        let step = Self.stepSize(remainingSteps: remainingSteps)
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

        if finishedActiveEntry && !hasMoreUnrevealed {
            if entries.isEmpty || finished || !entries.contains(where: \.isDraft) {
                reset()
                return
            }
        }

        syncPublishedState()

        if !finishedActiveEntry || hasMoreUnrevealed {
            let delay: Int
            if wasEmpty {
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
        AgentMessageSplit.preview(source)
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
