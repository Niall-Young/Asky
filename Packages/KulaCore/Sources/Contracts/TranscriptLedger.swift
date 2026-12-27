import Foundation

/// Pure value-type state machine for chat transcript reconciliation.
///
/// Centralizes:
/// - Optimistic send stable identity (`sendKey`) so persistence ID replacement never flickers UI rows.
/// - Streaming `<asky-split/>` bubble allocation with deterministic stable IDs across deltas and final commit.
/// - Pre-tool `toolNarration` solidification without duplicating or colliding with subsequent assistant bubbles.
/// - Irreversible terminal protection after explicit `Stop` so late streaming/tool events cannot resurrect stopped bubbles.
/// - `QueuedFollowUp` queue transitions (enqueue, edit, remove, and `Stop` composer draft refill decision).
/// - Historical pagination snapshot merging with a Vanish Guard that never erases active/un-tombstoned messages.
public struct TranscriptLedger: Sendable, Equatable {
    public enum EntryKind: Sendable, Hashable, Codable {
        case user
        case assistant
        case tool(ExecutionStatus?)
        case toolNarration
        case notice
        case error
    }

    public struct Entry: Sendable, Hashable, Codable, Identifiable {
        public var id: String
        /// Stable identity key assigned on optimistic send and preserved when persistence replaces `id`.
        public var sendKey: String?
        public var conversationID: String?
        public var responseID: String?
        public var kind: EntryKind
        public var text: String
        public var isStreaming: Bool
        public var isOptimistic: Bool
        public var toolName: String?
        public var toolError: String?
        public var attachments: [AttachmentRef]
        public var sequence: Int?
        public var createdAt: Date?

        /// Stable UI identity key: keeps the same identity before and after persistence assigns a DB row ID.
        public var stableID: String { sendKey ?? id }

        public init(
            id: String,
            sendKey: String? = nil,
            conversationID: String? = nil,
            responseID: String? = nil,
            kind: EntryKind,
            text: String,
            isStreaming: Bool = false,
            isOptimistic: Bool = false,
            toolName: String? = nil,
            toolError: String? = nil,
            attachments: [AttachmentRef] = [],
            sequence: Int? = nil,
            createdAt: Date? = nil
        ) {
            self.id = id
            self.sendKey = sendKey
            self.conversationID = conversationID
            self.responseID = responseID
            self.kind = kind
            self.text = text
            self.isStreaming = isStreaming
            self.isOptimistic = isOptimistic
            self.toolName = toolName
            self.toolError = toolError
            self.attachments = attachments
            self.sequence = sequence
            self.createdAt = createdAt
        }
    }

    public struct QueuedFollowUp: Sendable, Hashable, Codable, Identifiable {
        public var id: String
        public var text: String
        public var attachments: [AttachmentRef]
        public var enqueuedAt: Date
        public var updatedAt: Date?

        public init(
            id: String = UUID().uuidString,
            text: String,
            attachments: [AttachmentRef] = [],
            enqueuedAt: Date = Date(),
            updatedAt: Date? = nil
        ) {
            self.id = id
            self.text = text
            self.attachments = attachments
            self.enqueuedAt = enqueuedAt
            self.updatedAt = updatedAt
        }
    }

    public struct StopOutcome: Sendable, Equatable {
        public var stoppedTaskID: String?
        public var drainedFollowUps: [QueuedFollowUp]
        public var shouldRefillComposer: Bool
        public var refillDraftText: String?
        public var refillAttachments: [AttachmentRef]

        public init(
            stoppedTaskID: String?,
            drainedFollowUps: [QueuedFollowUp],
            shouldRefillComposer: Bool,
            refillDraftText: String?,
            refillAttachments: [AttachmentRef]
        ) {
            self.stoppedTaskID = stoppedTaskID
            self.drainedFollowUps = drainedFollowUps
            self.shouldRefillComposer = shouldRefillComposer
            self.refillDraftText = refillDraftText
            self.refillAttachments = refillAttachments
        }
    }

    public enum HistoryMergeMode: Sendable, Equatable {
        /// Prepends an older page fetched while scrolling up.
        case prependOlderPage
        /// Reconciles a refreshed latest window snapshot from persistence.
        case refreshWindow
        /// Switches the ledger to another conversation (clears previous conversation rows).
        case replaceConversation(conversationID: String?)
    }

    public private(set) var conversationID: String?
    public private(set) var entries: [Entry] = []
    public private(set) var activeTaskID: String?
    public private(set) var taskStates: [String: AgentTaskState] = [:]
    public private(set) var stoppedTaskIDs: Set<String> = []
    public private(set) var queuedFollowUps: [QueuedFollowUp] = []
    public private(set) var deletedTombstones: Set<String> = []

    /// Active streaming raw buffer per task (cleared when solidified into narration or committed/stopped).
    private var streamingBuffers: [String: String] = [:]
    /// Next bubble index offset per task so post-tool replies never collide with pre-tool narration IDs.
    private var nextBubbleOrdinal: [String: Int] = [:]
    /// Assigned draft bubble IDs for the current streaming wave of a task.
    private var activeDraftBubbleIDs: [String: [String]] = [:]
    /// Count of committed pre-tool narrations per task.
    private var narrationCount: [String: Int] = [:]

    public init(conversationID: String? = nil, entries: [Entry] = []) {
        self.conversationID = conversationID
        self.entries = entries.map(Self.historyEntry)
    }

    private static func historyEntry(_ entry: Entry) -> Entry {
        var copy = entry
        switch entry.kind {
        case .assistant: copy.text = AgentReplyProtocol(entry.text).storedText
        case .toolNarration, .error: copy.text = AgentReplyProtocol.visible(entry.text)
        default: break
        }
        return copy
    }

    // MARK: - Optimistic Send & Persistence Reconciliation

    /// Appends an optimistic user bubble with a stable `sendKey`.
    @discardableResult
    public mutating func appendOptimisticUserMessage(
        sendKey: String,
        text: String,
        attachments: [AttachmentRef] = [],
        conversationID: String? = nil,
        createdAt: Date = Date()
    ) -> Entry {
        let cid = conversationID ?? self.conversationID
        if self.conversationID == nil { self.conversationID = cid }
        if let existingIdx = entries.firstIndex(where: { $0.sendKey == sendKey || $0.id == sendKey }) {
            entries[existingIdx].text = text
            entries[existingIdx].attachments = attachments
            entries[existingIdx].conversationID = cid ?? entries[existingIdx].conversationID
            return entries[existingIdx]
        }
        let entry = Entry(
            id: sendKey,
            sendKey: sendKey,
            conversationID: cid,
            kind: .user,
            text: text,
            isStreaming: false,
            isOptimistic: true,
            attachments: attachments,
            createdAt: createdAt
        )
        entries.append(entry)
        return entry
    }

    /// Promotes an optimistic user message to its persisted ID while keeping `sendKey` (`stableID`) immutable.
    @discardableResult
    public mutating func confirmPersistedUserMessage(
        sendKey: String,
        persistedID: String,
        conversationID: String? = nil,
        sequence: Int? = nil,
        createdAt: Date? = nil
    ) -> Entry? {
        guard !deletedTombstones.contains(sendKey), !deletedTombstones.contains(persistedID) else {
            return nil
        }
        // If persistence snapshot already inserted `persistedID` before confirmation arrived, merge cleanly.
        if let persistedIdx = entries.firstIndex(where: { $0.id == persistedID }),
           let optimisticIdx = entries.firstIndex(where: { $0.sendKey == sendKey && $0.id != persistedID }) {
            var merged = entries[persistedIdx]
            merged.sendKey = sendKey
            merged.isOptimistic = false
            if let sequence { merged.sequence = sequence }
            if let createdAt { merged.createdAt = createdAt }
            if let conversationID { merged.conversationID = conversationID }
            entries[optimisticIdx] = merged
            entries.remove(at: persistedIdx)
            return merged
        }
        guard let idx = entries.firstIndex(where: { $0.sendKey == sendKey || $0.id == sendKey }) else {
            return nil
        }
        entries[idx].id = persistedID
        entries[idx].sendKey = sendKey
        entries[idx].isOptimistic = false
        if let conversationID { entries[idx].conversationID = conversationID }
        if let sequence { entries[idx].sequence = sequence }
        if let createdAt { entries[idx].createdAt = createdAt }
        return entries[idx]
    }

    // MARK: - Task Lifecycle & Terminal Protection

    /// Begins tracking a new response turn. Cannot revive a task ID already in a terminal state.
    @discardableResult
    public mutating func beginTask(_ taskID: String, conversationID: String? = nil) -> Bool {
        guard !isTerminal(taskID: taskID) else { return false }
        if let conversationID { self.conversationID = conversationID }
        activeTaskID = taskID
        taskStates[taskID] = .starting
        streamingBuffers[taskID] = ""
        activeDraftBubbleIDs[taskID] = []
        nextBubbleOrdinal[taskID] = nextBubbleOrdinal[taskID] ?? 0
        narrationCount[taskID] = narrationCount[taskID] ?? 0
        return true
    }

    public func isTerminal(taskID: String) -> Bool {
        if stoppedTaskIDs.contains(taskID) { return true }
        return taskStates[taskID]?.isTerminal == true
    }

    /// Updates a task's state. Terminal states (especially `.cancelled` from Stop) are strictly irreversible.
    @discardableResult
    public mutating func updateTaskState(taskID: String, state: AgentTaskState) -> Bool {
        if isTerminal(taskID: taskID) {
            return false
        }
        taskStates[taskID] = state
        if state.isTerminal {
            discardDraftBubbles(for: taskID)
            if activeTaskID == taskID { activeTaskID = nil }
        }
        return true
    }

    // MARK: - Streaming `<asky-split/>` & `toolNarration`

    /// Appends a streaming text delta for `taskID` and materializes stable split draft bubbles.
    @discardableResult
    public mutating func applyStreamingDelta(taskID: String, delta: String) -> [Entry] {
        guard !isTerminal(taskID: taskID), !delta.isEmpty else { return [] }
        let updated = (streamingBuffers[taskID] ?? "") + delta
        return applyStreamingSnapshot(taskID: taskID, fullText: updated)
    }

    /// Updates the live streaming snapshot for `taskID`, splitting on explicit `<asky-split/>` markers
    /// while preserving exact stable IDs across every delta.
    @discardableResult
    public mutating func applyStreamingSnapshot(taskID: String, fullText: String) -> [Entry] {
        guard !isTerminal(taskID: taskID) else { return [] }
        streamingBuffers[taskID] = fullText
        if taskStates[taskID] == nil || taskStates[taskID] == .starting {
            taskStates[taskID] = .running
        }
        let segments = AgentMessageSplit.preview(fullText)
        return syncDraftBubbles(taskID: taskID, segments: segments, streaming: true)
    }

    /// Solidifies any visible streaming prose into a permanent `.toolNarration` entry before a tool call.
    /// Returns the solidified narration entry, or `nil` if there was no non-empty prose or task is terminal.
    @discardableResult
    public mutating func commitToolNarration(taskID: String, createdAt: Date = Date()) -> Entry? {
        guard !isTerminal(taskID: taskID) else { return nil }
        let raw = streamingBuffers[taskID] ?? ""
        let narration = AgentMessageSplit.strippingMarkers(raw)
        let priorDraftIDs = activeDraftBubbleIDs[taskID] ?? []
        discardDraftBubbles(for: taskID)
        streamingBuffers[taskID] = ""
        guard !narration.isEmpty else { return nil }

        let ordinal = narrationCount[taskID] ?? 0
        narrationCount[taskID] = ordinal + 1
        // Inherit the first live draft bubble's ID so the rendered bubble stays mounted without flashing.
        let stableNarrationID = priorDraftIDs.first ?? "\(taskID):narration:\(ordinal)"
        let nextBase = max((nextBubbleOrdinal[taskID] ?? 0) + max(priorDraftIDs.count, 1), ordinal + 1)
        nextBubbleOrdinal[taskID] = nextBase

        let entry = Entry(
            id: stableNarrationID,
            sendKey: stableNarrationID,
            conversationID: conversationID,
            responseID: taskID,
            kind: .toolNarration,
            text: narration,
            isStreaming: false,
            isOptimistic: false,
            createdAt: createdAt
        )
        entries.append(entry)
        return entry
    }

    /// Records a tool call bubble; automatically solidifies any preceding streaming prose into `toolNarration`.
    @discardableResult
    public mutating func recordToolCall(
        taskID: String,
        callID: String,
        toolName: String,
        displayText: String? = nil,
        createdAt: Date = Date()
    ) -> Entry? {
        guard !isTerminal(taskID: taskID) else { return nil }
        _ = commitToolNarration(taskID: taskID, createdAt: createdAt)
        if let existing = entries.firstIndex(where: { $0.id == callID }) {
            return entries[existing]
        }
        let entry = Entry(
            id: callID,
            sendKey: callID,
            conversationID: conversationID,
            responseID: taskID,
            kind: .tool(nil),
            text: displayText ?? toolName,
            isStreaming: false,
            isOptimistic: false,
            toolName: toolName,
            createdAt: createdAt
        )
        entries.append(entry)
        return entry
    }

    /// Applies a tool result. For a stopped/terminal task, only updates an existing `.pendingVerification`
    /// or in-flight tool item (never creates new bubbles or revives stopped prose).
    @discardableResult
    public mutating func applyToolResult(
        taskID: String,
        callID: String,
        status: ExecutionStatus,
        toolError: String? = nil
    ) -> Bool {
        if let idx = entries.firstIndex(where: { $0.id == callID }) {
            if isTerminal(taskID: taskID) {
                // Only reconcile already-tracked unresolved tools (e.g. pendingVerification or nil status).
                guard case .tool(let current) = entries[idx].kind,
                      current == nil || current == .pendingVerification else {
                    return false
                }
            }
            entries[idx].kind = .tool(status)
            entries[idx].toolError = toolError
            return true
        }
        return false
    }

    /// Commits the final assistant reply for `taskID`, preserving stable bubble IDs across `<asky-split/>`
    /// segments and sealing the task in `.completed`.
    @discardableResult
    public mutating func commitFinalReply(
        taskID: String,
        fullText: String,
        autoSplitLongProse: Bool = true,
        createdAt: Date = Date()
    ) -> [Entry] {
        guard !isTerminal(taskID: taskID) else { return [] }
        let segments = AgentMessageSplit.split(fullText, autoSplitLongProse: autoSplitLongProse)
        let committed = syncDraftBubbles(taskID: taskID, segments: segments, streaming: false, createdAt: createdAt)
        streamingBuffers[taskID] = nil
        activeDraftBubbleIDs[taskID] = nil
        taskStates[taskID] = .completed
        if activeTaskID == taskID { activeTaskID = nil }
        return committed
    }

    // MARK: - Stop & Queued Follow-Up State Machine

    /// Enqueues a user follow-up while a turn is running. Rejects empty follow-ups with no attachments.
    @discardableResult
    public mutating func enqueueFollowUp(_ followUp: QueuedFollowUp) -> Bool {
        let trimmed = followUp.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !followUp.attachments.isEmpty else { return false }
        var normalized = followUp
        normalized.text = trimmed
        queuedFollowUps.append(normalized)
        return true
    }

    /// Edits a queued follow-up in place. If the edited text becomes empty and it has no attachments, removes it.
    @discardableResult
    public mutating func editFollowUp(id: String, newText: String, now: Date = Date()) -> Bool {
        guard let idx = queuedFollowUps.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && queuedFollowUps[idx].attachments.isEmpty {
            queuedFollowUps.remove(at: idx)
            return true
        }
        queuedFollowUps[idx].text = trimmed
        queuedFollowUps[idx].updatedAt = now
        return true
    }

    /// Removes a queued follow-up by ID.
    @discardableResult
    public mutating func removeFollowUp(id: String) -> QueuedFollowUp? {
        guard let idx = queuedFollowUps.firstIndex(where: { $0.id == id }) else { return nil }
        return queuedFollowUps.remove(at: idx)
    }

    /// Dequeues all pending follow-ups when a turn finishes normally and is ready to dispatch the next turn.
    public mutating func dequeueAllFollowUps() -> [QueuedFollowUp] {
        let drained = queuedFollowUps
        queuedFollowUps.removeAll()
        return drained
    }

    /// Handles explicit user `Stop`:
    /// 1. Seals `targetTaskID` in an irreversible `.cancelled` terminal state.
    /// 2. Discards unpersisted live draft bubbles for `targetTaskID` (preserving committed narrations/tools).
    /// 3. Drains `queuedFollowUps` and computes the composer refill draft without losing current composer input.
    @discardableResult
    public mutating func stop(
        taskID explicitTaskID: String? = nil,
        currentComposerDraft: String = ""
    ) -> StopOutcome {
        let target = explicitTaskID ?? activeTaskID
        if let target {
            stoppedTaskIDs.insert(target)
            taskStates[target] = .cancelled
            discardDraftBubbles(for: target)
            streamingBuffers[target] = nil
            activeDraftBubbleIDs[target] = nil
            if activeTaskID == target { activeTaskID = nil }
        }

        let drained = queuedFollowUps
        queuedFollowUps.removeAll()
        guard !drained.isEmpty else {
            return StopOutcome(
                stoppedTaskID: target,
                drainedFollowUps: [],
                shouldRefillComposer: false,
                refillDraftText: nil,
                refillAttachments: []
            )
        }

        let queuedTexts = drained
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let composerTrimmed = currentComposerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = queuedTexts
        if !composerTrimmed.isEmpty {
            parts.append(composerTrimmed)
        }
        let refillText = parts.joined(separator: "\n")
        let refillAttachments = drained.flatMap(\.attachments)
        return StopOutcome(
            stoppedTaskID: target,
            drainedFollowUps: drained,
            shouldRefillComposer: !refillText.isEmpty || !refillAttachments.isEmpty,
            refillDraftText: refillText.isEmpty ? nil : refillText,
            refillAttachments: refillAttachments
        )
    }

    // MARK: - Deletion Tombstones & History Pagination Snapshot Merge (Vanish Guard)

    /// Explicitly deletes entries by `id` or `sendKey` and records tombstones so stale snapshots cannot resurrect them.
    public mutating func deleteEntries(idsOrSendKeys targets: Set<String>) {
        guard !targets.isEmpty else { return }
        for entry in entries where targets.contains(entry.id) || entry.sendKey.map(targets.contains) == true {
            deletedTombstones.insert(entry.id)
            if let key = entry.sendKey { deletedTombstones.insert(key) }
        }
        deletedTombstones.formUnion(targets)
        entries.removeAll { targets.contains($0.id) || $0.sendKey.map(targets.contains) == true }
    }

    /// Merges a historical pagination snapshot with Vanish Guard semantics:
    /// - Explicitly tombstoned entries are never resurrected.
    /// - Without an explicit deletion tombstone, active/optimistic/in-flight/newer entries are NEVER vanished
    ///   when an older page or stale refresh snapshot arrives.
    /// - Persisted snapshot rows matching an existing optimistic `sendKey` reconcile in place preserving `stableID`.
    public mutating func mergeHistorySnapshot(_ snapshot: [Entry], mode: HistoryMergeMode) {
        let filtered = snapshot.filter { entry in
            !deletedTombstones.contains(entry.id)
                && entry.sendKey.map { !deletedTombstones.contains($0) } != false
        }.map(Self.historyEntry)

        switch mode {
        case .replaceConversation(let newConversationID):
            conversationID = newConversationID
            activeTaskID = nil
            streamingBuffers.removeAll()
            activeDraftBubbleIDs.removeAll()
            nextBubbleOrdinal.removeAll()
            narrationCount.removeAll()
            queuedFollowUps.removeAll()
            entries = deduplicatePreservingOrder(filtered)

        case .prependOlderPage:
            var existingIDs = Set<String>()
            var existingSendKeys = Set<String>()
            for entry in entries {
                existingIDs.insert(entry.id)
                if let key = entry.sendKey { existingSendKeys.insert(key) }
            }
            var toPrepend: [Entry] = []
            for incoming in filtered {
                if let key = incoming.sendKey, existingSendKeys.contains(key) {
                    reconcileIncoming(incoming)
                    continue
                }
                if existingIDs.contains(incoming.id) {
                    reconcileIncoming(incoming)
                    continue
                }
                existingIDs.insert(incoming.id)
                if let key = incoming.sendKey { existingSendKeys.insert(key) }
                toPrepend.append(incoming)
            }
            entries.insert(contentsOf: toPrepend, at: 0)

        case .refreshWindow:
            // Snapshot order forms the base; every existing non-tombstoned entry missing from a stale
            // snapshot (optimistic sends, streaming drafts, newly committed replies, tool rows) is preserved!
            var existingByID: [String: Entry] = [:]
            var existingBySendKey: [String: Entry] = [:]
            for entry in entries {
                existingByID[entry.id] = entry
                if let key = entry.sendKey { existingBySendKey[key] = entry }
            }

            var merged: [Entry] = []
            var consumedIDs = Set<String>()
            var consumedSendKeys = Set<String>()

            for incoming in filtered {
                // Match against existing entry by `id` or `sendKey`, preserving `sendKey` stability.
                let matched = existingByID[incoming.id]
                    ?? incoming.sendKey.flatMap { existingBySendKey[$0] }
                if let matched {
                    var combined = incoming
                    combined.sendKey = matched.sendKey ?? incoming.sendKey
                    combined.isOptimistic = false
                    // Keep newer in-memory streaming/tool error/status if incoming row is stale.
                    if matched.isStreaming, !isTerminal(taskID: matched.responseID ?? "") {
                        combined = matched
                    }
                    merged.append(combined)
                    consumedIDs.insert(matched.id)
                    consumedIDs.insert(combined.id)
                    if let key = combined.sendKey { consumedSendKeys.insert(key) }
                } else {
                    merged.append(incoming)
                    consumedIDs.insert(incoming.id)
                    if let key = incoming.sendKey { consumedSendKeys.insert(key) }
                }
            }

            // Vanish Guard: keep any existing non-tombstoned entry that was not present in the snapshot.
            for existing in entries {
                let alreadyIncluded = consumedIDs.contains(existing.id)
                    || existing.sendKey.map(consumedSendKeys.contains) == true
                if !alreadyIncluded && !deletedTombstones.contains(existing.id) {
                    merged.append(existing)
                    consumedIDs.insert(existing.id)
                    if let key = existing.sendKey { consumedSendKeys.insert(key) }
                }
            }
            entries = merged
        }
    }

    // MARK: - Private Helpers

    @discardableResult
    private mutating func syncDraftBubbles(
        taskID: String,
        segments: [String],
        streaming: Bool,
        createdAt: Date = Date()
    ) -> [Entry] {
        let base = nextBubbleOrdinal[taskID] ?? 0
        var assigned = activeDraftBubbleIDs[taskID] ?? []
        while assigned.count < segments.count {
            let ordinal = base + assigned.count
            assigned.append("\(taskID):bubble:\(ordinal)")
        }
        // Remove any excess draft bubbles if segments shrank (e.g. partial tag resolved on final commit).
        if assigned.count > segments.count {
            let excess = Set(assigned.dropFirst(segments.count))
            entries.removeAll { excess.contains($0.id) && $0.isStreaming }
            assigned = Array(assigned.prefix(segments.count))
        }
        activeDraftBubbleIDs[taskID] = assigned

        var result: [Entry] = []
        for (index, text) in segments.enumerated() {
            let bubbleID = assigned[index]
            if let existingIdx = entries.firstIndex(where: { $0.id == bubbleID }) {
                entries[existingIdx].text = text
                entries[existingIdx].isStreaming = streaming
                if !streaming && entries[existingIdx].createdAt == nil {
                    entries[existingIdx].createdAt = createdAt
                }
                result.append(entries[existingIdx])
            } else {
                let entry = Entry(
                    id: bubbleID,
                    sendKey: bubbleID,
                    conversationID: conversationID,
                    responseID: taskID,
                    kind: .assistant,
                    text: text,
                    isStreaming: streaming,
                    isOptimistic: false,
                    createdAt: createdAt
                )
                entries.append(entry)
                result.append(entry)
            }
        }
        return result
    }

    private mutating func discardDraftBubbles(for taskID: String) {
        let draftIDs = Set(activeDraftBubbleIDs[taskID] ?? [])
        guard !draftIDs.isEmpty else { return }
        entries.removeAll { draftIDs.contains($0.id) && $0.isStreaming }
        activeDraftBubbleIDs[taskID] = []
    }

    private mutating func reconcileIncoming(_ incoming: Entry) {
        if let key = incoming.sendKey,
           let idx = entries.firstIndex(where: { $0.sendKey == key }) {
            var updated = incoming
            updated.sendKey = key
            updated.isOptimistic = false
            entries[idx] = updated
            return
        }
        if let idx = entries.firstIndex(where: { $0.id == incoming.id }) {
            let existingKey = entries[idx].sendKey
            if !entries[idx].isStreaming {
                var updated = incoming
                updated.sendKey = existingKey ?? incoming.sendKey
                updated.isOptimistic = false
                entries[idx] = updated
            }
        }
    }

    private func deduplicatePreservingOrder(_ list: [Entry]) -> [Entry] {
        var seenIDs = Set<String>()
        var seenKeys = Set<String>()
        var out: [Entry] = []
        for entry in list {
            if seenIDs.contains(entry.id) { continue }
            if let key = entry.sendKey, seenKeys.contains(key) { continue }
            seenIDs.insert(entry.id)
            if let key = entry.sendKey { seenKeys.insert(key) }
            out.append(entry)
        }
        return out
    }
}
