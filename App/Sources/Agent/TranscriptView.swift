import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

@MainActor @Observable
final class TranscriptScrollActivity {
    var isScrolling = false
    @ObservationIgnored private var idleTask: Task<Void, Never>?

    func beginScrolling() {
        idleTask?.cancel()
        idleTask = nil
        if !isScrolling { isScrolling = true }
    }

    func endScrolling(debounceMilliseconds: Int = 140) {
        idleTask?.cancel()
        idleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(debounceMilliseconds)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            if self.isScrolling { self.isScrolling = false }
            self.idleTask = nil
        }
    }

    func reset() {
        idleTask?.cancel()
        idleTask = nil
        if isScrolling { isScrolling = false }
    }
}

private struct TranscriptScrollActivityKey: EnvironmentKey {
    static let defaultValue: TranscriptScrollActivity? = nil
}

extension EnvironmentValues {
    var transcriptScrollActivity: TranscriptScrollActivity? {
        get { self[TranscriptScrollActivityKey.self] }
        set { self[TranscriptScrollActivityKey.self] = newValue }
    }
}

@MainActor @Observable
private final class TranscriptHistoryLoader {
    var isLoadingOlder = false
    var isLoadingNewer = false
    @ObservationIgnored private var pendingDirection: TranscriptViewport.AutoLoadDirection?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    /// Minimum deliberate loading beat so reaching the edge feels calm and intentional rather than a sudden hitch.
    static let minimumDurationSeconds: TimeInterval = 0.40
    /// Upper bound while waiting for trackpad momentum to finish settling at the edge.
    static let maxSettleWaitSeconds: TimeInterval = 0.70

    var isLoading: Bool { isLoadingOlder || isLoadingNewer }

    func begin(
        direction: TranscriptViewport.AutoLoadDirection,
        scrollActivity: TranscriptScrollActivity,
        viewport: TranscriptViewport,
        stillNearEdge: @escaping @MainActor () -> Bool,
        perform: @escaping @MainActor () async -> Void
    ) {
        guard loadTask == nil else { return }
        pendingDirection = direction
        switch direction {
        case .older: isLoadingOlder = true
        case .newer: isLoadingNewer = true
        }
        let startedAt = ProcessInfo.processInfo.systemUptime
        loadTask = Task { @MainActor [weak self] in
            defer {
                if let self, !Task.isCancelled {
                    self.isLoadingOlder = false
                    self.isLoadingNewer = false
                    self.pendingDirection = nil
                    self.loadTask = nil
                }
            }
            while !Task.isCancelled {
                let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
                if elapsed >= Self.minimumDurationSeconds {
                    if !scrollActivity.isScrolling || elapsed >= Self.maxSettleWaitSeconds {
                        break
                    }
                }
                do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                guard !Task.isCancelled else { return }
                if !stillNearEdge() {
                    viewport.resetAutoLoadLatch()
                    return
                }
            }
            guard !Task.isCancelled, stillNearEdge() else {
                viewport.resetAutoLoadLatch()
                return
            }
            await perform()
        }
    }

    func cancel(resetLatchIn viewport: TranscriptViewport? = nil) {
        loadTask?.cancel()
        loadTask = nil
        pendingDirection = nil
        if isLoadingOlder { isLoadingOlder = false }
        if isLoadingNewer { isLoadingNewer = false }
        viewport?.resetAutoLoadLatch()
    }
}

/// Fixed-height edge slot that displays a subtle loading indicator while waiting to append/prepend history.
/// Keeping the slot height constant prevents any layout shift when the spinner starts or stops.
private struct TranscriptHistoryLoadingRow: View {
    private static let contentHeight: CGFloat = 24
    private static let messageGap: CGFloat = 20
    private static let topOuterGap: CGFloat = 2
    /// Bottom edge always shows the 32 pt return-to-bottom button at `bottomInset + 8` while `hasNewer` is true;
    /// reserve clearance above `Color.clear(bottomInset + 13)` so the indicator sits cleanly above the button.
    private static let bottomOuterGap: CGFloat = 39

    let loader: TranscriptHistoryLoader
    let direction: TranscriptViewport.AutoLoadDirection
    let label: String

    private var isActive: Bool {
        switch direction {
        case .older: loader.isLoadingOlder
        case .newer: loader.isLoadingNewer
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if isActive {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.72)
                    .frame(width: 12, height: 12)
            }
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor("textSubtle"))
                .opacity(isActive ? 0.9 : 0.42)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.contentHeight)
        .padding(.top, direction == .newer ? Self.messageGap : Self.topOuterGap)
        .padding(.bottom, direction == .older ? Self.messageGap : Self.bottomOuterGap)
        .accessibilityElement(children: .combine)
    }
}

/// A typewriter frame changes only the text of existing streaming bubbles. Keep the
/// exact group membership and seams from the canonical calculation until an input
/// that can affect them changes. The source array shares storage between frames.
@MainActor
final class TranscriptLayoutCache {
    private struct Lane: Equatable {
        let id: String
        let prompt: String
        let startedAt: Date
        let state: AgentTaskState
        let stopped: Bool
    }

    private struct StreamShape: Equatable {
        let hidden: Set<String>
        let items: [ChatItem]

        @MainActor init(_ stream: ReplyBubbleStream) {
            hidden = stream.hiddenItemIDs
            items = stream.visible.map { item in
                var shape = item
                shape.text = ""
                return shape
            }
        }
    }

    private struct Key: Equatable {
        let items: [ChatItem]
        let hasNewer: Bool
        let lanes: [Lane]
        let waiting: AgentWaitingTurn?
        let streams: [String: StreamShape]
    }

    private var key: Key?
    private var groups: [ChatResponseGroup] = []
    private var layouts: [ChatGroupBubbleLayout] = []
    private var bindings: [(group: Int, responseID: String, indices: [Int])] = []
    #if DEBUG
    private(set) var rebuildCount = 0
    #endif

    func resolve(_ items: [ChatItem], model: any AgentWindowState)
        -> (groups: [ChatResponseGroup], layouts: [ChatGroupBubbleLayout]) {
        let runtime = model.runtime
        let streams = runtime?.activeStreamsByResponseID ?? [:]
        let lanes = (runtime?.activeLaneOrder ?? []).compactMap { id -> Lane? in
            guard let lane = runtime?.activeLanes[id] else { return nil }
            return Lane(id: id, prompt: lane.userMessageID, startedAt: lane.startedAt,
                        state: lane.state, stopped: lane.isStopped)
        }
        let next = Key(items: items, hasNewer: model.hasNewer, lanes: lanes,
                       waiting: model.waitingTurn, streams: streams.mapValues(StreamShape.init))
        if next != key {
            #if DEBUG
            rebuildCount += 1
            #endif
            key = next
            groups = Transcript.makeGroups(from: items, model: model)
            layouts = ChatTranscriptBubbleLayout.resolve(groups)
            bindings = groups.indices.compactMap { index in
                let group = groups[index]
                let id = group.items.first?.responseID ?? group.id
                guard !group.streamingReply.isEmpty, let stream = streams[id] else { return nil }
                // A parallel reply may have saved narrations in several separate segments.
                let ids = Set(group.streamingReply.map(\.id))
                return (index, id, stream.visible.indices.filter { ids.contains(stream.visible[$0].id) })
            }
        } else {
            for binding in bindings {
                guard let stream = streams[binding.responseID] else { continue }
                groups[binding.group].streamingReply = binding.indices.map { stream.visible[$0] }
            }
        }
        return (groups, layouts)
    }
}

@MainActor
private final class TranscriptLayoutContext {
    let cache = TranscriptLayoutCache()
    let viewport = TranscriptViewport()
    let activity = TranscriptScrollActivity()
    lazy var stabilizer = TranscriptLayoutStabilizer(
        placement: { [weak viewport] id in viewport?.placementRelativeToViewport(messageID: id) ?? .visible },
        isScrolling: { [weak activity] in activity?.isScrolling == true },
        stabilize: { [weak viewport] update in
            if let viewport { viewport.preserveReadingPositionForAsyncLayoutChange(update) }
            else { update() }
        }
    )
}

/// Keep form resolution, answer observation and link discovery inside the row.
/// A changing stream in another group must not repeat these lookups.
private struct TranscriptGroupRow: View, Equatable {
    let group: ChatResponseGroup
    let layout: ChatGroupBubbleLayout
    let model: any AgentWindowState
    let bubblePopover: ChatBubblePopoverController
    let brandColor: BrandColor
    let canDelete: Bool
    let isRunning: Bool
    let pinned: Bool
    let arrivalTransition: TranscriptReplyTransition.ActiveTransition?
    @State private var selection = ChatSelectionGroup()

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.bubblePopover === rhs.bubblePopover &&
            lhs.group == rhs.group && lhs.layout == rhs.layout && lhs.brandColor == rhs.brandColor &&
            lhs.canDelete == rhs.canDelete && lhs.isRunning == rhs.isRunning &&
            lhs.pinned == rhs.pinned && lhs.arrivalTransition == rhs.arrivalTransition
    }

    // Keep the group marker and its identity in the stack. Only ordinary, inactive
    // single-message turns can defer their native controls until they approach it.
    private var estimatedHeight: CGFloat? {
        guard !group.isRunning, group.streamingReply.isEmpty, group.streamingHiddenIDs.isEmpty,
              group.items.count == 1, let item = group.items.first,
              item.kind == .assistant || item.kind == .user,
              item.attachments.isEmpty, item.quotes.isEmpty, item.generatedFiles.isEmpty,
              item.segments?.isEmpty != false, !item.isStreaming else { return nil }
        let lines = max(1, (item.text.utf8.count + 63) / 64)
        let estimate = CGFloat(min(lines, 500)) * 20 + 24
        guard item.kind == .user else { return estimate }
        return min(estimate, UserMessageDisclosure.threshold + AgentLayout.userMessageVerticalInset * 2)
    }

    var body: some View {
        TranscriptGroupWindow(pinned: pinned, estimatedHeight: estimatedHeight, selection: selection,
                              links: { group.content.compactMap(ChatLinkCardCandidate.firstLink(for:)) }) {
            let formStates = group.items.compactMap { item -> ResponseGroupView.FormSnapshot? in
                guard item.kind == .assistant, ChatReplyContent.resolve(item.text).form != nil else { return nil }
                return .init(id: item.id, answers: model.formAnswers(item.id), active: model.formIsActive(item.id))
            }
            ResponseGroupView(group: group, layout: layout, model: model, bubblePopover: bubblePopover,
                              brandColor: brandColor, canDelete: canDelete, formStates: formStates,
                              arrivalTransition: arrivalTransition, selection: selection).equatable()
        }
    }
}

struct Transcript: View {
    let model: any AgentWindowState
    let bottomInset: CGFloat
    let bubblePopover: ChatBubblePopoverController
    let composerCompact: ComposerCompactState
    // Value snapshots let an outgoing transcript finish fading after model.open
    // clears/replaces the active conversation. The live model still owns actions.
    private let items: [ChatItem]
    private let hasOlder: Bool
    private let isRunning: Bool

    @State private var layoutContext = TranscriptLayoutContext()
    private var viewport: TranscriptViewport { layoutContext.viewport }
    private var scrollActivity: TranscriptScrollActivity { layoutContext.activity }
    @State private var pacer = TranscriptPrependPacer()
    @State private var replyTransition = TranscriptReplyTransition()
    @State private var historyLoader = TranscriptHistoryLoader()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: any AgentWindowState,
        bottomInset: CGFloat,
        bubblePopover: ChatBubblePopoverController,
        composerCompact: ComposerCompactState
    ) {
        self.model = model
        self.bottomInset = bottomInset
        self.bubblePopover = bubblePopover
        self.composerCompact = composerCompact
        items = model.items
        hasOlder = model.hasOlder
        isRunning = model.isRunning
    }

    private func triggerAutoLoadOlder() {
        guard model.hasOlder, !pacer.isStaging, !historyLoader.isLoading else { return }
        guard viewport.beginAutoLoadIfAllowed(direction: .older) else { return }
        historyLoader.begin(
            direction: .older,
            scrollActivity: scrollActivity,
            viewport: viewport,
            stillNearEdge: { [viewport] in viewport.isNearAutoLoadEdge(.older, tolerance: 180) },
            perform: {
                guard model.hasOlder, !pacer.isStaging else { return }
                await model.runtime?.loadOlder(limit: AgentModel.scrollPage) { update in
                    let previousFirstID = model.items.first?.id
                    viewport.preserveReadingPosition {
                        update()
                        pacer.beginPrepend(previousFirstID: previousFirstID, updatedItems: model.items, viewport: viewport)
                    }
                }
            }
        )
    }

    private func triggerAutoLoadNewer() {
        guard model.hasNewer, !pacer.isStaging, !historyLoader.isLoading else { return }
        guard viewport.beginAutoLoadIfAllowed(direction: .newer) else { return }
        historyLoader.begin(
            direction: .newer,
            scrollActivity: scrollActivity,
            viewport: viewport,
            stillNearEdge: { [viewport] in viewport.isNearAutoLoadEdge(.newer, tolerance: 180) },
            perform: {
                guard model.hasNewer, !pacer.isStaging else { return }
                await model.runtime?.loadNewer(limit: AgentModel.scrollPage) { update in
                    viewport.preserveReadingPosition(update)
                }
            }
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let displayedItems = pacer.visibleItems(from: items)
            let (allGroups, groupLayouts) = layoutContext.cache.resolve(displayedItems, model: model)
            let thinkingGroupID = allGroups.last(where: \.showsThinkingIndicator)?.id
            let phase = TranscriptReplyTransition.Phase(
                thinkingGroupID: thinkingGroupID,
                streamingGroupIDs: allGroups.compactMap { $0.hasStreamingReply ? $0.id : nil }
            )
            let _ = replyTransition.syncInBody(phase)
            let pendingConfirmations = model.approvalRequests
            let isStreamingReply = !phase.streamingGroupIDs.isEmpty
            let latestCompletedReplyID = allGroups.last(where: { $0.content.contains { $0.kind == .assistant } })?
                .content.first(where: { $0.kind == .assistant })?.id
            CompatibleTranscriptScroll(
                submittedMessageID: items.last(where: { $0.kind == .user })?.id,
                isWaiting: isRunning || isStreamingReply || !pendingConfirmations.isEmpty,
                completedReplyID: latestCompletedReplyID,
                viewport: viewport,
                scrollActivity: scrollActivity,
                composerCompact: composerCompact,
                bottomInset: bottomInset,
                replyNavigation: model.replyNavigation,
                hasNewer: model.hasNewer,
                loadLatest: {
                    historyLoader.cancel(resetLatchIn: viewport)
                    pacer.cancel(viewport: viewport)
                    replyTransition.cancel()
                    await model.runtime?.loadLatestMessages()
                },
                onNearTop: { triggerAutoLoadOlder() },
                onNearBottom: { triggerAutoLoadNewer() }
            ) {
                // Keep stable group markers even for rows whose rich content is out of range.
                // Prepend compensation relies on their document coordinates.
                VStack(alignment: .leading, spacing: 0) {
                    if hasOlder {
                        TranscriptHistoryLoadingRow(
                            loader: historyLoader,
                            direction: .older,
                            label: NSLocalizedString("加载更早的消息", comment: "")
                        )
                    }
                    let latestIndex = allGroups.count - 1
                    let navigationTarget = model.replyNavigation?.messageID
                    let brandColor = model.brandColor
                    let canDelete = !isRunning && !model.isCleaningHistory
                    ForEach(Array(allGroups.enumerated()), id: \.element.id) { index, group in
                        let layout = groupLayouts[index]
                        let arrivalTransition = replyTransition.activeTransition(
                            for: group,
                            currentThinkingGroupID: thinkingGroupID,
                            isStagingPrepend: pacer.isStaging
                        )
                        TranscriptGroupRow(
                            group: group, layout: layout, model: model, bubblePopover: bubblePopover,
                            brandColor: brandColor, canDelete: canDelete, isRunning: isRunning,
                            pinned: index >= latestIndex - 1
                                || (navigationTarget != nil && group.items.contains { $0.id == navigationTarget }),
                            arrivalTransition: arrivalTransition
                        ).equatable()
                            .geometryGroup()
                            .background { TranscriptPositionMarker(prefix: "transcript-group-", id: group.id) }
                            .padding(.top, layout.topSpacing)
                    }
                    if !pendingConfirmations.isEmpty {
                        VStack(alignment: .leading, spacing: AgentLayout.groupInternalSpacing) {
                            ForEach(Array(pendingConfirmations.enumerated()), id: \.element.id) { index, pending in
                                ChatApprovalCardView(
                                    request: pending,
                                    remaining: max(0, pendingConfirmations.count - index - 1),
                                    onResolve: { decision in
                                        model.resolveConfirmation(pending.id, decision: decision)
                                    }
                                )
                            }
                        }
                        .padding(.top, AgentLayout.groupInternalSpacing)
                    }
                    if model.hasNewer {
                        TranscriptHistoryLoadingRow(
                            loader: historyLoader,
                            direction: .newer,
                            label: NSLocalizedString("加载更新的消息", comment: "")
                        )
                    }
                    // Scroll content continues behind the floating composer; its tail remains readable.
                    Color.clear.frame(height: bottomInset + 13)
                }
                .frame(maxWidth: AgentLayout.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, AgentLayout.contentHorizontalPadding).padding(.top, 12)
                .padding(.top, AgentLayout.headerHeight)
                // Keep an initially short conversation at the top without padding individual turns,
                // and center the bounded content column inside wider windows.
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
            .environment(\.transcriptScrollActivity, scrollActivity)
            .environment(\.transcriptViewport, viewport)
            .environment(\.transcriptLayoutStabilizer, layoutContext.stabilizer)
            .onChange(of: phase) { _, newPhase in
                replyTransition.commitIfNeeded(
                    currentThinkingGroupID: newPhase.thinkingGroupID,
                    groups: allGroups,
                    isStagingPrepend: pacer.isStaging,
                    reduceMotion: reduceMotion
                )
            }
            .onChange(of: model.conversationID) { _, _ in
                replyTransition.resetForConversationSwitch(phase)
            }
            .onChange(of: model.replyNavigation) { _, request in
                if request != nil {
                    historyLoader.cancel(resetLatchIn: viewport)
                    pacer.cancel(viewport: viewport)
                    replyTransition.cancel()
                }
            }
            .onChange(of: isRunning) { _, running in
                if running {
                    historyLoader.cancel(resetLatchIn: viewport)
                }
            }
            .onDisappear {
                historyLoader.cancel(resetLatchIn: viewport)
                pacer.cancel(viewport: viewport)
                replyTransition.cancel()
                scrollActivity.reset()
            }
        }
    }

    static func makeGroups(from sourceItems: [ChatItem], model: any AgentWindowState) -> [ChatResponseGroup] {
        var result: [ChatResponseGroup] = []
        var segmentCounts: [String: Int] = [:]
        var lastBaseID: String?
        for item in sourceItems {
            let baseID = item.responseID ?? item.id
            if lastBaseID == baseID, !result.isEmpty {
                result[result.count - 1].items.append(item)
            } else {
                let occurrence = segmentCounts[baseID, default: 0]
                segmentCounts[baseID] = occurrence + 1
                let groupID = occurrence == 0 ? baseID : "\(baseID)#\(occurrence)"
                result.append(ChatResponseGroup(id: groupID, items: [item]))
                lastBaseID = baseID
            }
        }
        let streams = model.runtime?.activeStreamsByResponseID ?? [:]
        for id in model.runtime?.runningLaneIDs ?? [] {
            guard let lane = model.runtime?.activeLanes[id] else { continue }
            if segmentCounts[id] == nil, streams[id] != nil, !model.hasNewer {
                // A live draft has no stored assistant item yet. Anchor it to its own prompt.
                let prompt = result.lastIndex { $0.items.contains { $0.id == lane.userMessageID } }
                result.insert(ChatResponseGroup(id: id, items: []), at: prompt.map { $0 + 1 } ?? result.endIndex)
            }
        }

        // Other turns can split a response into several timeline segments. Replace saved
        // narrations in their original segment and attach unsaved drafts only to the last one.
        var seen = Set<String>()
        for index in result.indices.reversed() {
            let id = result[index].items.first?.responseID ?? result[index].id
            if let lane = model.runtime?.activeLanes[id] {
                result[index].isRunning = true
                result[index].state = lane.state
                result[index].startedAt = lane.startedAt
                result[index].suppressThinkingIndicator = true
            }
            guard let stream = streams[id] else { continue }
            let lastSegment = seen.insert(id).inserted
            let savedIDs = Set(result[index].items.map(\.id))
            result[index].streamingHiddenIDs = stream.hiddenItemIDs
            result[index].streamingReply = stream.visible.filter {
                savedIDs.contains($0.id) || (lastSegment && !stream.hiddenItemIDs.contains($0.id))
            }
        }

        if let waiting = model.waitingTurn {
            let id = waiting.taskID
            if result.last?.items.first?.responseID != id {
                let occurrence = segmentCounts[id, default: 0]
                let groupID = occurrence == 0 ? id : "\(id)#\(occurrence)"
                result.append(ChatResponseGroup(id: groupID, items: []))
            }
            let last = result.count - 1
            result[last].startedAt = waiting.startedAt
            result[last].isRunning = true
            result[last].suppressThinkingIndicator = false
            result[last].state = waiting.state
            result[last].longWaitStatus = waiting.longWaitStatus
        }
        return result.filter { $0.showsThinkingIndicator || !$0.content.isEmpty }
    }

    nonisolated static func label(_ s: AgentTaskState) -> String {
        switch s {
        case .starting: NSLocalizedString("正在启动…", comment: "")
        case .running: NSLocalizedString("思考中…", comment: "")
        case .compacting: NSLocalizedString("正在压缩上下文…", comment: "")
        case .awaitingInput: NSLocalizedString("等待你的回答", comment: "")
        case .awaitingConfirmation: NSLocalizedString("等待确认", comment: "")
        case .completed: NSLocalizedString("已完成", comment: "")
        case .cancelled: NSLocalizedString("已停止", comment: "")
        case .failed: NSLocalizedString("失败", comment: "")
        case .pendingVerification: NSLocalizedString("待核实", comment: "")
        }
    }
}

/// Resolve the scrolling content's position in the overlay without updating the message tree on every tick.
private struct TranscriptBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct CompatibleTranscriptScroll<Content: View>: View {
    let submittedMessageID: String?
    let isWaiting: Bool
    let completedReplyID: String?
    let viewport: TranscriptViewport
    let scrollActivity: TranscriptScrollActivity
    let composerCompact: ComposerCompactState
    let bottomInset: CGFloat
    var replyNavigation: AgentModel.ReplyNavigation?
    var hasNewer = false
    var loadLatest: () async -> Void = {}
    var onNearTop: () -> Void = {}
    var onNearBottom: () -> Void = {}
    @ViewBuilder var content: Content

    @State private var bottomState = TranscriptBottomState()
    @State private var fade = ScrollEdgeFade()
    @State private var indicatorTarget = ScrollIndicatorTarget()
    @State private var bottomTask: Task<Void, Never>?
    @State private var submissionTask: Task<Void, Never>?
    @State private var replyTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var useModernScroll: Bool {
        if #available(macOS 15, *), !SurfaceCompatibility.useMacOS14Compatibility { return true }
        return false
    }

    private func cancelAlignmentTasks() {
        bottomTask?.cancel()
        submissionTask?.cancel()
        replyTask?.cancel()
        viewport.cancelActiveAnimations()
    }

    private func resumeFollowingAtBottomIfWaiting() {
        guard isWaiting, !hasNewer, viewport.isScrollable, !viewport.isLiveScrolling, viewport.isNearBottom else { return }
        viewport.resumeFollowingAtBottom()
    }

    var body: some View {
        let bottom = composerCompact.isCompact ? AgentLayout.compactComposerOuterHeight : bottomInset
        ScrollView {
            content.background {
                ZStack {
                    WindowDragArea()
                    TranscriptPosition(viewport: viewport, scrollActivity: scrollActivity,
                                       initialReplyID: isWaiting ? nil : completedReplyID,
                                       detectsScrollWheel: !useModernScroll,
                                       onChange: { [bottomState] atBottom in
                                           bottomState.update(atBottom)
                                       },
                                       onUserScroll: {
                                           cancelAlignmentTasks()
                                           viewport.followsLatestContent = false
                                           viewport.readerMoved = true
                                           if viewport.isScrollable {
                                               composerCompact.collapse()
                                           }
                                       },
                                       onUserScrollEnded: {
                                           resumeFollowingAtBottomIfWaiting()
                                       },
                                       onNearTop: onNearTop,
                                       onNearBottom: onNearBottom)
                }
            }
            .background(ScrollIndicatorProbe(target: indicatorTarget))
            .onGeometryChange(for: ScrollEdgeFade.self) { geometry in
                ScrollEdgeFade(frame: geometry.frame(in: .scrollView),
                               viewport: geometry.bounds(of: .scrollView)?.height ?? 0,
                               header: AgentLayout.headerHeight, footer: bottom,
                               preserveHeader: true)
            } action: { fade = $0 }
            .anchorPreference(key: TranscriptBoundsKey.self, value: .bounds) { $0 }
        }
        .coordinateSpace(name: "transcriptScroll")
        .environment(\.transcriptVisibleInsets, EdgeInsets(top: AgentLayout.headerHeight + 8, leading: 0, bottom: bottomInset + 8, trailing: 0))
        .scrollIndicators(.never)
        .scrollEdgeFade(fade)
        .overlayPreferenceValue(TranscriptBoundsKey.self) { anchor in
            GeometryReader { geometry in
                if let anchor {
                    let frame = geometry[anchor]
                    let covered = AgentLayout.headerHeight + bottom
                    let height = geometry.size.height - covered
                    if height > 0, frame.height > geometry.size.height + 1 {
                        FadingScrollIndicator(offset: -frame.minY, viewport: height,
                                              total: frame.height - covered,
                                              axis: .vertical, target: indicatorTarget)
                            .frame(width: geometry.size.width, height: height)
                            .offset(y: AgentLayout.headerHeight)
                    }
                }
            }
            .accessibilityHidden(true)
        }
        .onDisappear { cancelAlignmentTasks(); viewport.followsLatestContent = false; viewport.cancelReadingAnchor(); scrollActivity.reset(); composerCompact.expand() }
        .onChange(of: replyNavigation, initial: true) { _, request in
            guard let request else { return }
            cancelAlignmentTasks()
            viewport.revealReply(request.targetID, fallbackMessageID: request.messageID, reduceMotion: reduceMotion)
        }
        .onChange(of: isWaiting) { _, waiting in
            if !waiting { submissionTask?.cancel() }
        }
        .onChange(of: completedReplyID) { oldID, newID in
            viewport.followsLatestContent = false
            if let newID, newID != oldID, !viewport.readerMoved {
                cancelAlignmentTasks()
                replyTask = viewport.smoothAlignLatestContent(replyID: newID, reduceMotion: reduceMotion)
            }
        }
        .modifier(TranscriptScrollPlatformModifier(
            useModernScroll: useModernScroll,
            viewport: viewport,
            scrollActivity: scrollActivity,
            composerCompact: composerCompact,
            onCancelTasks: cancelAlignmentTasks,
            onScrollSettled: resumeFollowingAtBottomIfWaiting
        ))
        .onAppear {
            viewport.readerMoved = false
            viewport.followsLatestContent = true
            bottomTask?.cancel()
            bottomTask = alignTranscriptContent(viewport: viewport, replyID: isWaiting ? nil : completedReplyID)
        }
        .overlay(alignment: .bottom) {
            TranscriptReturnToBottomOverlay(bottomState: bottomState, composerCompact: composerCompact, hasNewer: hasNewer, bottomInset: bottomInset) {
                cancelAlignmentTasks()
                bottomTask = Task { @MainActor in
                    await loadLatest()
                    guard !Task.isCancelled else { return }
                    bottomTask = viewport.returnToBottom(reduceMotion: reduceMotion, resumeFollowing: isWaiting)
                }
            }
        }
        .onChange(of: submittedMessageID) { oldID, newID in
            // A new outgoing message resumes normal bottom-following, even after manual reading.
            viewport.followsLatestContent = false
            if let newID, newID != oldID, isWaiting {
                cancelAlignmentTasks()
                viewport.readerMoved = false
                submissionTask = alignTranscriptContent(viewport: viewport, replyID: nil)
            }
        }
    }
}

private struct TranscriptScrollPlatformModifier: ViewModifier {
    let useModernScroll: Bool
    let viewport: TranscriptViewport
    let scrollActivity: TranscriptScrollActivity
    let composerCompact: ComposerCompactState
    let onCancelTasks: () -> Void
    let onScrollSettled: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15, *), useModernScroll {
            content
                // Open at the latest message; starting at the top made the first frame jump down.
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.top, for: .sizeChanges)
                .onScrollPhaseChange { _, phase in
                    switch phase {
                    case .interacting, .decelerating:
                        scrollActivity.beginScrolling()
                        if phase == .interacting, viewport.isScrollable {
                            composerCompact.collapse()
                        }
                    case .idle:
                        scrollActivity.endScrolling()
                        onScrollSettled()
                    default:
                        break
                    }
                    if phase == .interacting {
                        viewport.handleScrollPhaseChange(isTrackingOnly: false)
                        viewport.followsLatestContent = false
                        onCancelTasks()
                        viewport.readerMoved = true
                    } else if phase == .tracking, viewport.isProgrammaticallyScrolling {
                        // Only let a stationary finger touch interrupt an in-flight programmatic scroll;
                        // resting on the trackpad while waiting must not detach reply following.
                        viewport.handleScrollPhaseChange(isTrackingOnly: true)
                        viewport.followsLatestContent = false
                        onCancelTasks()
                        viewport.readerMoved = true
                    }
                }
        } else {
            content.defaultScrollAnchor(.top)
        }
    }
}

/// Progressively reveals a prepended history page from bottom to top on actual display frames
/// so building native Markdown views never blocks the main thread for hundreds of milliseconds.
@MainActor @Observable
private final class TranscriptPrependPacer {
    private(set) var hiddenLeadingCount = 0
    @ObservationIgnored private var trackedAnchorID: String?
    @ObservationIgnored private var trackedExpectedFirstID: String?
    @ObservationIgnored private var trackedItems: [ChatItem] = []
    @ObservationIgnored private var stageTask: Task<Void, Never>?

    var isStaging: Bool { hiddenLeadingCount > 0 }

    func visibleItems(from items: [ChatItem]) -> [ChatItem] {
        guard hiddenLeadingCount > 0 else { return items }
        guard hiddenLeadingCount < items.count,
              items.first?.id == trackedExpectedFirstID,
              trackedAnchorID == nil || items[hiddenLeadingCount...].contains(where: { $0.id == trackedAnchorID }) else {
            return items
        }
        return Array(items[hiddenLeadingCount...])
    }

    func beginPrepend(previousFirstID: String?, updatedItems: [ChatItem], viewport: TranscriptViewport) {
        stageTask?.cancel()
        stageTask = nil
        guard let previousFirstID,
              let anchorIndex = updatedItems.firstIndex(where: { $0.id == previousFirstID }),
              anchorIndex > 0 else {
            reset(viewport: viewport)
            return
        }
        let initialStart = Self.nextBatchStart(before: anchorIndex, totalPrepended: anchorIndex, in: updatedItems)
        guard initialStart > 0 else {
            reset(viewport: viewport)
            return
        }
        trackedAnchorID = previousFirstID
        trackedExpectedFirstID = updatedItems.first?.id
        trackedItems = updatedItems
        hiddenLeadingCount = initialStart
        viewport.setStagingPrepend(true)
        stageTask = Task { @MainActor [weak self, weak viewport] in
            // Yield until the current run-loop turn's layout/commit finishes plus one display interval,
            // so batches never coalesce into one stall and never stall on inactive windows.
            guard await Self.waitForNextCommit(), !Task.isCancelled else { return }
            while !Task.isCancelled, let self, self.hiddenLeadingCount > 0 {
                viewport?.prepareForStagedBatch()
                let nextStart = Self.nextBatchStart(before: self.hiddenLeadingCount, totalPrepended: anchorIndex, in: self.trackedItems)
                self.hiddenLeadingCount = nextStart
                if nextStart == 0 { break }
                guard await Self.waitForNextCommit() else { return }
            }
            guard !Task.isCancelled, let self else { return }
            self.trackedAnchorID = nil
            self.trackedExpectedFirstID = nil
            self.trackedItems = []
            self.stageTask = nil
            viewport?.setStagingPrepend(false)
        }
    }

    func cancel(viewport: TranscriptViewport? = nil) {
        stageTask?.cancel()
        stageTask = nil
        reset(viewport: viewport)
    }

    private func reset(viewport: TranscriptViewport?) {
        hiddenLeadingCount = 0
        trackedAnchorID = nil
        trackedExpectedFirstID = nil
        trackedItems = []
        viewport?.setStagingPrepend(false)
    }

    private static func estimatedRenderCost(of item: ChatItem) -> Int {
        guard item.kind == .assistant || item.kind == .toolNarration else { return 1 }
        let text = item.text
        var cost = 1 + min(3, text.count / 500)
        if text.contains("```") { cost += 5 }
        if text.contains("\n|") || text.hasPrefix("|") { cost += 6 }
        if text.contains("\n- ") || text.contains("\n1. ") { cost += 3 }
        return cost
    }

    private static func nextBatchStart(before endIndex: Int, totalPrepended: Int, in items: [ChatItem]) -> Int {
        guard endIndex > 6 else { return 0 }
        let remainingCost = items[0..<endIndex].reduce(0) { $0 + estimatedRenderCost(of: $1) }
        if remainingCost <= 36 { return 0 }
        // Split heavy Markdown pages into at most 2–3 quick frames to avoid blocking trackpad scrolling.
        let minItems = max(4, min(8, (totalPrepended + 1) / 2))
        let budget = 40
        var index = endIndex
        var spent = 0
        var count = 0
        while index > 0 && count < 12 {
            let cost = estimatedRenderCost(of: items[index - 1])
            if count >= minItems && spent + cost > budget { break }
            index -= 1
            spent += cost
            count += 1
        }
        return index <= 3 ? 0 : index
    }

    private static func waitForNextCommit() async -> Bool {
        // First hop onto the next main-queue turn (after SwiftUI/AppKit finishes laying out and
        // committing the current batch), then pause one frame interval so presentation & events run.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
        guard !Task.isCancelled else { return false }
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return false }
        return !Task.isCancelled
    }
}

private struct ReplyRevealHighlight: Equatable {
    let messageID: String
    let token: UUID
    let triggeredAt: Date
}

@MainActor @Observable
final class ReplyRevealHighlightState {
    fileprivate private(set) var current: ReplyRevealHighlight?

    func trigger(messageID: String) {
        current = ReplyRevealHighlight(messageID: messageID, token: UUID(), triggeredAt: Date())
    }

    func clear() {
        current = nil
    }
}

struct ReplyRevealRippleFrame: Equatable {
    let borderOpacity: Double
    let rippleOpacity: Double
    let rippleSpread: CGFloat
    let rippleLineWidth: CGFloat

    static let duration: TimeInterval = 0.80

    static func evaluate(elapsed: TimeInterval, isDark: Bool, reduceMotion: Bool) -> Self {
        let t = max(0, min(1, elapsed / duration))
        let borderEnvelope: Double
        if t < 0.14 {
            borderEnvelope = sin((t / 0.14) * (.pi / 2))
        } else if t < 0.88 {
            let decay = (t - 0.14) / 0.74
            borderEnvelope = (1 - decay) * (1 - decay)
        } else {
            borderEnvelope = 0
        }
        let borderPeak = isDark ? 0.88 : 0.78
        let borderOpacity = borderEnvelope * borderPeak

        guard !reduceMotion else {
            return Self(borderOpacity: borderOpacity, rippleOpacity: 0, rippleSpread: 0, rippleLineWidth: 0)
        }

        let eased = 1 - pow(1 - t, 3)
        let rippleEnvelope: Double
        if t < 0.10 {
            rippleEnvelope = t / 0.10
        } else {
            let decay = (t - 0.10) / 0.90
            rippleEnvelope = pow(1 - decay, 1.8)
        }
        let ripplePeak = isDark ? 0.56 : 0.46
        return Self(
            borderOpacity: borderOpacity,
            rippleOpacity: rippleEnvelope * ripplePeak,
            rippleSpread: CGFloat(eased) * 7,
            rippleLineWidth: CGFloat(1.75 - eased * 1.0)
        )
    }
}

/// Neutral edge flash and concentric ripple ring played once after scrolling to a replied message.
struct ReplyRevealRippleOverlay: View {
    let messageID: String
    let cornerRadii: RectangleCornerRadii

    @Environment(\.transcriptViewport) private var viewport
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeToken: UUID?
    @State private var activeStartDate: Date?
    @State private var lastPlayedToken: UUID?

    private var matchedHighlight: ReplyRevealHighlight? {
        guard let highlight = viewport?.revealHighlight.current,
              highlight.messageID == messageID else { return nil }
        return highlight
    }

    var body: some View {
        let matched = matchedHighlight
        Group {
            if let startDate = activeStartDate {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: false)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startDate))
                    let frame = ReplyRevealRippleFrame.evaluate(
                        elapsed: elapsed,
                        isDark: scheme == .dark,
                        reduceMotion: reduceMotion
                    )
                    let tint = SolidWindowPalette.actionFill(scheme)
                    ZStack {
                        if frame.rippleOpacity > 0.002 {
                            let expandedRadii = RectangleCornerRadii(
                                topLeading: cornerRadii.topLeading + frame.rippleSpread,
                                bottomLeading: cornerRadii.bottomLeading + frame.rippleSpread,
                                bottomTrailing: cornerRadii.bottomTrailing + frame.rippleSpread,
                                topTrailing: cornerRadii.topTrailing + frame.rippleSpread
                            )
                            UnevenRoundedRectangle(cornerRadii: expandedRadii, style: .circular)
                                .stroke(tint.opacity(frame.rippleOpacity), lineWidth: frame.rippleLineWidth)
                                .padding(-frame.rippleSpread)
                        }
                        if frame.borderOpacity > 0.002 {
                            UnevenRoundedRectangle(cornerRadii: cornerRadii, style: .circular)
                                .strokeBorder(tint.opacity(frame.borderOpacity), lineWidth: 1.5)
                        }
                    }
                    .accessibilityIdentifier("reply-reveal-ripple-" + messageID)
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            if let matched, matched.token != lastPlayedToken,
               Date().timeIntervalSince(matched.triggeredAt) < 0.25 {
                startRipple(token: matched.token)
            }
        }
        .onChange(of: matched?.token) { _, newToken in
            guard let newToken, newToken != lastPlayedToken else { return }
            startRipple(token: newToken)
        }
        .task(id: activeToken) {
            guard activeToken != nil else { return }
            do {
                try await Task.sleep(for: .milliseconds(Int((ReplyRevealRippleFrame.duration + 0.05) * 1000)))
            } catch {
                return
            }
            activeStartDate = nil
            activeToken = nil
        }
    }

    private func startRipple(token: UUID) {
        lastPlayedToken = token
        activeStartDate = Date()
        activeToken = token
    }
}
