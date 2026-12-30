import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

struct ChatResponseGroup: Identifiable, Equatable {
    let id: String
    var items: [ChatItem]
    var startedAt: Date?
    var isRunning = false
    var state: AgentTaskState?
    var longWaitStatus: AgentLongWaitNarration.Status?
    var suppressThinkingIndicator = false
    var streamingReply: [ChatItem] = []
    var streamingHiddenIDs: Set<String> = []

    var tools: [ChatItem] { items.filter { if case .tool = $0.kind { true } else { false } } }
    var steps: [ChatItem] {
        items.filter { if case .tool = $0.kind { return true }; return $0.kind == .toolNarration }
    }
    var content: [ChatItem] {
        let streamingByID = Dictionary(uniqueKeysWithValues: streamingReply.map { ($0.id, $0) })
        var replacedIDs: Set<String> = []
        var primary: [ChatItem] = []
        var cards: [ChatItem] = []
        for item in items {
            switch item.kind {
            case .tool:
                if item.isLiveCalendarResult {
                    primary.append(item)
                } else if !isRunning, item.resultCard != nil || !item.generatedFiles.isEmpty {
                    cards.append(item)
                }
            case .toolNarration:
                if let live = streamingByID[item.id] {
                    primary.append(live)
                    replacedIDs.insert(item.id)
                } else if streamingHiddenIDs.contains(item.id) {
                    continue
                } else if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    primary.append(item)
                }
            case .assistant:
                if !isRunning && streamingReply.isEmpty && streamingHiddenIDs.isEmpty && !item.text.isEmpty {
                    primary.append(item)
                }
            default:
                primary.append(item)
            }
        }
        let trailingStreaming = streamingReply.filter { !replacedIDs.contains($0.id) }
        if !trailingStreaming.isEmpty || !streamingHiddenIDs.isEmpty {
            return primary + trailingStreaming
        }
        return primary + Self.consolidatingMemoryCards(cards)
    }

    private static func consolidatingMemoryCards(_ cards: [ChatItem]) -> [ChatItem] {
        let memoryIndices = cards.indices.filter {
            cards[$0].resultCard?.kind == .memory && cards[$0].generatedFiles.isEmpty
        }
        guard memoryIndices.count > 1,
              let firstIndex = memoryIndices.first,
              let mergedCard = ToolResultCard.mergingMemoryCards(memoryIndices.compactMap { cards[$0].resultCard }) else {
            return cards
        }
        let droppedIndices = Set(memoryIndices.dropFirst())
        var result: [ChatItem] = []
        result.reserveCapacity(cards.count - droppedIndices.count)
        for (index, item) in cards.enumerated() {
            if droppedIndices.contains(index) { continue }
            if index == firstIndex {
                var mergedItem = item
                mergedItem.resultCard = mergedCard
                result.append(mergedItem)
            } else {
                result.append(item)
            }
        }
        return result
    }
    var workSeconds: Int? { items.compactMap(\.workSeconds).last }
    var hasStreamingReply: Bool { !streamingReply.isEmpty || !streamingHiddenIDs.isEmpty }
    var showsThinkingIndicator: Bool { isRunning && !suppressThinkingIndicator && !hasStreamingReply }
    var activityLabel: String {
        if state == .running || state == .starting || state == nil {
            if let tool = tools.last(where: { $0.kind == .tool(nil) }) {
                return tool.text
            }
            return NSLocalizedString("思考中…", comment: "")
        }
        if let state { return Transcript.label(state) }
        return NSLocalizedString("思考中…", comment: "")
    }
}

/// The exact timestamp remains available while the visible label ages with the clock.
enum ChatCompletionTime {
    static func label(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return NSLocalizedString("刚刚", comment: "") }
        if seconds < 3600 { return String(format: NSLocalizedString("%d 分钟前", comment: ""), seconds / 60) }
        if seconds < 86400 { return String(format: NSLocalizedString("%d 小时前", comment: ""), seconds / 3600) }
        if seconds < 3 * 86400 { return String(format: NSLocalizedString("%d 天前", comment: ""), seconds / 86400) }
        return exact(date)
    }

    private static let exactFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func exact(_ date: Date) -> String {
        exactFormatter.string(from: date)
    }
}

struct ResponseGroupView: View, Equatable {
    struct FormSnapshot: Equatable {
        let id: String
        let answers: [String: [String]]
        let active: Bool
    }

    let group: ChatResponseGroup
    let layout: ChatGroupBubbleLayout
    let model: AgentModel
    let bubblePopover: ChatBubblePopoverController
    var brandColor: BrandColor
    var canDelete: Bool
    var formStates: [FormSnapshot]
    var arrivalTransition: TranscriptReplyTransition.ActiveTransition?
    var selection: ChatSelectionGroup? = nil
    @State private var replySelection = ChatSelectionGroup()

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.group == rhs.group
            && lhs.layout == rhs.layout
            && lhs.brandColor == rhs.brandColor
            && lhs.canDelete == rhs.canDelete
            && lhs.formStates == rhs.formStates
            && lhs.selection === rhs.selection
            && lhs.arrivalTransition == rhs.arrivalTransition
    }

    var body: some View {
        let content = group.content
        let fullTurnText = group.streamingReply.isEmpty ? ChatShareTurnText.merged(from: content) : nil
        let replyStartIndex = content.firstIndex(where: { $0.kind != .user && $0.kind != .toolNarration && !$0.isLiveCalendarResult }) ?? content.count
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(content.enumerated().prefix(replyStartIndex)), id: \.element.id) { index, item in
                let grouping = index < layout.itemGroupings.count ? layout.itemGroupings[index] : .solo
                let topSpacing = index < layout.itemTopSpacings.count ? layout.itemTopSpacings[index] : 0
                message(item, grouping: grouping, fullTurnText: fullTurnText)
                    .padding(.top, topSpacing)
            }
            if group.showsThinkingIndicator {
                ChatTypingBubble(grouping: layout.typingGrouping, status: group.longWaitStatus)
                    .padding(.top, layout.typingTopSpacing)
            } else if replyStartIndex < content.count {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(content.enumerated().dropFirst(replyStartIndex)), id: \.element.id) { index, item in
                        let grouping = index < layout.itemGroupings.count ? layout.itemGroupings[index] : .solo
                        let topSpacing = index < layout.itemTopSpacings.count ? layout.itemTopSpacings[index] : 0
                        message(item, grouping: grouping, fullTurnText: fullTurnText)
                            .padding(.top, topSpacing)
                    }
                }
                .modifier(ReplyArrivalTransitionModifier(transition: arrivalTransition))
            }
        }
    }

    private func message(_ item: ChatItem, grouping: ChatBubbleGrouping, fullTurnText: String?) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            ChatBubble(item: item, model: model, bubblePopover: bubblePopover,
                grouping: grouping, fullTurnText: fullTurnText)
                .environment(\.chatSelectionGroup, item.kind == .assistant ? (selection ?? replySelection) : nil)
            if item.needsPermissionSettings {
                Button(NSLocalizedString("管理权限…", comment: "")) { model.openSettings(permissions: true) }
                    .buttonStyle(.link)
            }
        }
        .background {
            if item.kind != .user && item.kind != .assistant {
                TranscriptPositionMarker(prefix: "transcript-item-", id: item.id)
            }
        }
    }
}

/// Only instant replies need an entrance. Fade the content itself so the surrounding
/// glass always shows through, including between and to the right of bubbles.
struct ReplyArrivalTransitionFrame: Equatable, Sendable {
    static let fullDuration: TimeInterval = 0.15
    static let reducedMotionDuration: TimeInterval = 0.12
    let replyOpacity: Double
    let replyOffsetX: CGFloat

    static let settled = Self(replyOpacity: 1, replyOffsetX: 0)

    static func duration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? reducedMotionDuration : fullDuration
    }

    static func evaluate(elapsed: TimeInterval, reduceMotion: Bool) -> Self {
        let duration = duration(reduceMotion: reduceMotion)
        guard elapsed < duration else { return .settled }
        let remaining = pow(1 - max(0, elapsed) / duration, 3)
        return Self(replyOpacity: 1 - 0.6 * remaining, replyOffsetX: reduceMotion ? 0 : -3 * remaining)
    }
}

@MainActor @Observable
final class TranscriptReplyTransition {
    struct ActiveTransition: Equatable, Sendable {
        let groupID: String
        var token = UUID()
        var startedAt = Date()
    }

    struct Phase: Equatable {
        let thinkingGroupID: String?
        let streamingGroupIDs: [String]
    }

    private(set) var active: ActiveTransition?
    @ObservationIgnored private var armedGroupID: String?
    @ObservationIgnored private var pending: ActiveTransition?
    @ObservationIgnored private var streamed = Set<String>()
    @ObservationIgnored private var settleTask: Task<Void, Never>?

    // A one-character stream can finish between body and onChange. Consume its
    // pending/armed state synchronously, without publishing changes during layout.
    func syncInBody(_ phase: Phase) {
        for id in phase.streamingGroupIDs { markStreamed(id) }
        if armedGroupID == nil, let id = phase.thinkingGroupID, !streamed.contains(id) {
            armedGroupID = id
        }
    }

    private func markStreamed(_ id: String) {
        guard streamed.insert(id).inserted else { return }
        if armedGroupID == id { armedGroupID = nil }
        if pending?.groupID == id { pending = nil }
    }

    func activeTransition(
        for group: ChatResponseGroup,
        currentThinkingGroupID: String?,
        isStagingPrepend: Bool
    ) -> ActiveTransition? {
        if group.hasStreamingReply {
            markStreamed(group.id)
            return nil
        }
        guard !streamed.contains(group.id) else { return nil }
        if let active, active.groupID == group.id { return active }
        guard !isStagingPrepend, !group.showsThinkingIndicator,
              armedGroupID == group.id, currentThinkingGroupID != group.id,
              Self.hasReplyContent(in: group) else { return nil }
        if let pending, pending.groupID == group.id { return pending }
        let next = ActiveTransition(groupID: group.id)
        pending = next
        return next
    }

    func commitIfNeeded(
        currentThinkingGroupID: String?,
        groups: [ChatResponseGroup],
        isStagingPrepend: Bool,
        reduceMotion: Bool
    ) {
        for group in groups where group.hasStreamingReply { markStreamed(group.id) }
        if let active, streamed.contains(active.groupID) { stopActive() }
        streamed.formIntersection(groups.map(\.id))

        if let id = armedGroupID, id != currentThinkingGroupID {
            armedGroupID = nil
            if !isStagingPrepend, !streamed.contains(id),
               groups.contains(where: { $0.id == id && !$0.showsThinkingIndicator && Self.hasReplyContent(in: $0) }) {
                start(pending ?? ActiveTransition(groupID: id), reduceMotion: reduceMotion)
            }
            pending = nil
        }
        if let id = currentThinkingGroupID, !streamed.contains(id) { armedGroupID = id }
    }

    func resetForConversationSwitch(_ phase: Phase) {
        cancel()
        streamed.removeAll()
        syncInBody(phase)
    }

    func cancel() {
        stopActive()
        pending = nil
        armedGroupID = nil
    }

    private func stopActive() {
        settleTask?.cancel()
        settleTask = nil
        active = nil
    }

    private func start(_ transition: ActiveTransition, reduceMotion: Bool) {
        settleTask?.cancel()
        active = transition
        let duration = ReplyArrivalTransitionFrame.duration(reduceMotion: reduceMotion)
        settleTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int((duration + 0.04) * 1000)))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.active?.token == transition.token else { return }
            self.active = nil
            self.settleTask = nil
        }
    }

    static func hasReplyContent(in group: ChatResponseGroup) -> Bool {
        group.content.contains { $0.kind != .user && $0.kind != .toolNarration && !$0.isLiveCalendarResult }
    }
}

private struct ReplyArrivalTransitionModifier: ViewModifier {
    let transition: TranscriptReplyTransition.ActiveTransition?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: transition == nil)) { context in
            let frame: ReplyArrivalTransitionFrame = if let transition {
                ReplyArrivalTransitionFrame.evaluate(
                    elapsed: max(0, context.date.timeIntervalSince(transition.startedAt)),
                    reduceMotion: reduceMotion
                )
            } else {
                .settled
            }
            content
                .offset(x: frame.replyOffsetX)
                .opacity(frame.replyOpacity)
        }
    }
}

/// Sits below any verified calendar cards until the final reply arrives.
struct ChatTypingBubble: View {
    var grouping: ChatBubbleGrouping = .solo
    var status: AgentLongWaitNarration.Status? = nil
    var animated: Bool = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settledStatus: AgentLongWaitNarration.Status?
    @State private var activeTransition: LongWaitStatusTransition?

    init(
        grouping: ChatBubbleGrouping = .solo,
        status: AgentLongWaitNarration.Status? = nil,
        animated: Bool = true
    ) {
        self.grouping = grouping
        self.status = status
        self.animated = animated
        let initial = status.flatMap { $0.text.isEmpty ? nil : $0 }
        _settledStatus = State(initialValue: initial)
    }

    private var visibleStatus: AgentLongWaitNarration.Status? {
        guard let status, !status.text.isEmpty else { return nil }
        return status
    }

    private var shouldAnimateText: Bool {
        animated && !reduceMotion
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: activeTransition == nil || !shouldAnimateText)) { context in
            let frame: LongWaitStatusTransition.Frame? = {
                guard visibleStatus != nil else { return nil }
                if shouldAnimateText {
                    if let activeTransition {
                        return activeTransition.frame(at: context.date)
                    }
                    return settledStatus.map { .settled($0) }
                }
                return visibleStatus.map { .settled($0) }
            }()
            let displayedStatus = frame?.status
            let isSuspectedStall = displayedStatus?.kind == .suspectedStall

            HStack(alignment: .center, spacing: isSuspectedStall ? 8 : 10) {
                if isSuspectedStall {
                    Image(mingCute: "warning", size: 15)
                        .foregroundStyle(ThemeColor.kWarning)
                } else {
                    ChatTypingDots(animated: animated)
                }
                if let frame {
                    LongWaitStatusText(
                        frame: frame,
                        color: isSuspectedStall ? ThemeColor.kWarning : ThemeColor.kTextSubtle
                    )
                }
            }
            .chatCardMessage(grouping.shape(for: .leading), scheme: scheme, warning: isSuspectedStall,
                             vertical: displayedStatus == nil ? 19 : ChatCardTokens.bodyVerticalPadding)
            .animation(shouldAnimateText ? .easeInOut(duration: 0.24) : nil, value: displayedStatus)
        }
        .onChange(of: visibleStatus) { _, newValue in
            guard shouldAnimateText else {
                activeTransition = nil
                settledStatus = newValue
                return
            }
            guard let incoming = newValue else {
                activeTransition = nil
                settledStatus = nil
                return
            }
            let now = Date()
            if let current = activeTransition {
                guard current.incoming != incoming else { return }
                activeTransition = current.retargeting(to: incoming, at: now)
            } else if settledStatus != incoming {
                activeTransition = LongWaitStatusTransition(
                    outgoing: settledStatus,
                    incoming: incoming,
                    startedAt: now
                )
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                activeTransition = nil
                settledStatus = visibleStatus
            }
        }
        .task(id: activeTransition?.token) {
            guard let transition = activeTransition else { return }
            let remaining = max(0, transition.totalDuration - Date().timeIntervalSince(transition.startedAt))
            do {
                try await Task.sleep(for: .seconds(remaining + 0.03))
            } catch {
                return
            }
            guard activeTransition?.token == transition.token else { return }
            settledStatus = transition.incoming
            activeTransition = nil
        }
        .frame(maxWidth: AgentLayout.assistantBubbleMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(visibleStatus?.text ?? NSLocalizedString("思考中…", comment: ""))
    }
}

struct ChatTypingDots: View {
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var windowVisible = true

    var body: some View {
        let shouldAnimate = animated && !reduceMotion && windowVisible
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !shouldAnimate)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3) { index in
                    let wave = !shouldAnimate ? 0.5 : (sin(elapsed * 2 * .pi / 1.15 - Double(index) * 0.85) + 1) / 2
                    Circle().fill(ThemeColor.kTextSubtlest)
                        .frame(width: 5, height: 5)
                        .scaleEffect(0.8 + wave * 0.5)
                        .offset(y: !shouldAnimate ? 0 : -wave * 2)
                        .opacity(0.35 + wave * 0.65)
                }
            }
        }
        .background(WindowVisibilityObserver(isVisible: $windowVisible))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NSLocalizedString("思考中…", comment: ""))
    }
}
