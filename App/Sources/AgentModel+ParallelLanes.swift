import Foundation
import Observation
import AgentHost
import Contracts
import LocalStore
import ToolService

@MainActor @Observable
final class ActiveTaskLane {
    weak var model: AgentModel?
    let taskID: String
    let conversationID: String
    let userMessageID: String
    let startedAt: Date
    var request: AgentRequest
    var state: AgentTaskState = .starting
    var isStopped = false
    var restarting = false
    var longWaitStatus: AgentLongWaitNarration.Status?
    let replyStream = ReplyBubbleStream()
    @ObservationIgnored var narrationIDs = Set<String>()
    @ObservationIgnored var streaming = ""
    @ObservationIgnored var pendingReply: String?
    @ObservationIgnored var ledger = TranscriptLedger()
    @ObservationIgnored var reactionTarget: (id: String, conversationID: String)?
    @ObservationIgnored var pendingToolRequests: [String: ActionRequest] = [:]
    @ObservationIgnored var longWaitStatusTask: Task<Void, Never>?
    @ObservationIgnored var longWaitLastActivity: AgentLongWaitNarration.Activity?
    @ObservationIgnored var lastBackendActivityAt: Date
    @ObservationIgnored var longWaitRotationStep = 0
    @ObservationIgnored var streamTask: Task<Void, Never>?
    @ObservationIgnored var submitted = false

    init(model: AgentModel, request: AgentRequest, userMessageID: String, now: Date) {
        self.model = model
        self.request = request
        taskID = request.taskID
        conversationID = request.sessionID
        self.userMessageID = userMessageID
        startedAt = now
        lastBackendActivityAt = now
        ledger.beginTask(taskID, conversationID: conversationID)
        replyStream.setPresentationVisible(model.replyPresentationVisible)
    }

    #if DEBUG
    @ObservationIgnored private(set) var previewCount = 0
    #endif

    func requestDraft() {
        replyStream.requestDraft(responseID: taskID) { [weak self] in
            guard let self else { return [] }
            #if DEBUG
            previewCount += 1
            #endif
            return ledger.applyStreamingSnapshot(taskID: taskID, fullText: streaming).map(\.text)
        }
    }
}

extension AgentEvent {
    var laneID: String? {
        switch self {
        case .taskState(let id, _), .heartbeat(let id), .textDelta(let id, _), .message(let id, _),
             .toolCall(let id, _), .toolResult(let id, _), .clarification(let id, _), .confirmationRequired(let id, _): id
        case .error(let id, _): id
        case .runtimeExited: nil
        }
    }
}

enum ParallelSubmissionDisposition: Equatable {
    case openParallelLane
    case cancelInFlight(targetTaskID: String)
    case pivotInFlight(targetTaskID: String, preferLiveSteer: Bool)
    case enqueueWhenSlotsFull
}

extension AgentModel {
    static let maxParallelForegroundLanes = 3
    var hasAvailableParallelSlot: Bool { activeLaneOrder.count < Self.maxParallelForegroundLanes }
    var runningLaneIDs: [String] { activeLaneOrder.filter { activeLanes[$0]?.isStopped == false } }
    var taskID: String? { runningLaneIDs.last ?? activeLaneOrder.last }
    var latestLane: ActiveTaskLane? { taskID.flatMap { activeLanes[$0] } }
    var state: AgentTaskState? { latestLane?.state ?? lastState }

    var activeStreamsByResponseID: [String: ReplyBubbleStream] {
        var streams = finishingStreams
        for (id, lane) in activeLanes where lane.replyStream.isPresenting {
            streams[id] = lane.replyStream
        }
        return streams
    }

    func setReplyPresentationVisible(_ visible: Bool) {
        guard replyPresentationVisible != visible else { return }
        replyPresentationVisible = visible
        if !visible { resetFinishingStreams() }
        for lane in activeLanes.values { lane.replyStream.setPresentationVisible(visible) }
    }

    func resetFinishingStreams() {
        // Each reset removes its own entry through onSettled.
        for stream in finishingStreams.values { stream.reset() }
    }

    /// The single typing bubble belongs to the oldest stalled or waiting turn.
    /// Before the first narration, keep it on the newest unanswered prompt.
    var waitingLane: ActiveTaskLane? {
        let waiting = runningLaneIDs.compactMap { activeLanes[$0] }.filter { !$0.replyStream.isPresenting }
        return waiting.first { $0.longWaitStatus?.kind == .suspectedStall }
            ?? waiting.first { $0.longWaitStatus != nil }
            ?? waiting.last
    }

    var taskStartedAt: Date? { waitingLane?.startedAt ?? latestLane?.startedAt }
    var longWaitStatus: AgentLongWaitNarration.Status? { waitingLane?.longWaitStatus }

    #if DEBUG
    // Single-turn regression fixtures. The transcript always consumes every stream.
    var replyStream: ReplyBubbleStream {
        if let stream = activeLaneOrder.reversed().compactMap({ activeLanes[$0]?.replyStream }).first(where: \.isPresenting) {
            return stream
        }
        if let latestLane { return latestLane.replyStream }
        for item in items.reversed() {
            if let id = item.responseID, let stream = finishingStreams[id] { return stream }
        }
        return ReplyBubbleStream()
    }
    #endif

    private static let stops: Set<String> = [
        "算了", "不用查了", "别查了", "別查了", "停一下", "停止", "停", "取消", "取消刚才那个", "取消剛才那個",
        "算了刚才那个别查了", "算了剛才那個別查了", "stop", "cancel", "cancel that", "never mind", "nevermind",
        "やめて", "中止", "キャンセル", "그만", "취소", "annule", "arrête", "cancela", "para", "pare", "cancele"
    ]
    private static let pivots = [
        "不对", "不對", "等等", "等下", "等一下", "更正", "改成", "补充一下", "補充一下", "再补一句", "再補一句", "换成查", "換成查",
        "刚才那个改", "剛才那個改", "刚才那条补", "剛才那條補", "wait,", "actually,", "correction:", "instead of ",
        "for the previous one", "ちょっと待って", "訂正", "さっきの", "잠깐", "정정", "아까", "attends,", "en fait,",
        "rectification", "espera,", "en realidad,", "corrección", "na verdade,", "correção", "espere,"
    ]

    func submissionDisposition(for item: QueuedFollowUpItem) -> ParallelSubmissionDisposition {
        let lanes = activeLaneOrder.reversed().compactMap { activeLanes[$0] }.filter { !$0.isStopped }
        let fallback: ParallelSubmissionDisposition = hasAvailableParallelSlot ? .openParallelLane : .enqueueWhenSlotsFull
        guard let latest = lanes.first else { return fallback }
        let text = item.text.prefix(256).lowercased()
        let command = text.components(separatedBy: .punctuationCharacters).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let isStop = item.attachments.isEmpty && item.pastedTexts.isEmpty && item.text.utf8.count <= 100
            && command.count <= 20 && Self.stops.contains(command)
        for quote in item.quotes where quote.kind == .reply {
            if let match = lanes.first(where: { $0.userMessageID == quote.sourceMessageID || $0.narrationIDs.contains(quote.sourceMessageID) }) {
                if isStop { return .cancelInFlight(targetTaskID: match.taskID) }
                return .pivotInFlight(targetTaskID: match.taskID, preferLiveSteer: true)
            }
        }
        guard item.quotes.isEmpty else { return fallback }
        if isStop { return .cancelInFlight(targetTaskID: latest.taskID) }
        guard Self.pivots.contains(where: text.hasPrefix)
                || (text.hasPrefix("不是") && text.dropFirst(2).contains("是"))
                || (text.contains("刚才") && (text.contains("改成") || text.contains("补充")))
                || (text.contains("剛才") && (text.contains("改成") || text.contains("補充"))) else { return fallback }
        var target = latest
        var best = 0
        let query = Set(zip(text, text.dropFirst()).map { String([$0, $1]) })
        for lane in lanes {
            let prompt = lane.request.text.prefix(256).lowercased()
            let matches = Set(zip(prompt, prompt.dropFirst()).map { String([$0, $1]) }).intersection(query).count
            if matches > best { best = matches; target = lane }
        }
        return .pivotInFlight(targetTaskID: target.taskID, preferLiveSteer: false)
    }

    func route(_ item: QueuedFollowUpItem, disposition: ParallelSubmissionDisposition) {
        switch disposition {
        case .openParallelLane: dispatchQueuedFollowUp(item)
        case .cancelInFlight(let id): stop(taskID: id)
        case .pivotInFlight(let id, let preferLive): performSteer(with: item, target: id, preferLive: preferLive)
        case .enqueueWhenSlotsFull:
            queuedFollowUps.append(item)
            syncLedgerFollowUps()
        }
    }

    @discardableResult
    func beginResponse(taskID: String, now: Date = Date(), reactionTarget overrideTarget: (id: String, conversationID: String)? = nil,
                       request: AgentRequest? = nil) -> ActiveTaskLane {
        let cid = request?.sessionID ?? conversationID ?? ""
        let user = items.last { $0.kind == .user && $0.conversationID == cid }
        let lane = ActiveTaskLane(model: self, request: request ?? AgentRequest(sessionID: cid, taskID: taskID, text: user?.text ?? ""),
                                  userMessageID: overrideTarget?.id ?? user?.id ?? "", now: now)
        lane.reactionTarget = overrideTarget ?? user.map { ($0.id, cid) }
        activeLanes[taskID] = lane
        activeLaneOrder.append(taskID)
        if !cid.isEmpty { app.activeConversationIDs.insert(cid) }
        lane.startLongWaitStatusLoop(for: taskID, initialDelay: longWaitInitialDelay)
        return lane
    }

    func launchStreamTask(_ baseRequest: AgentRequest, agent: AgentHost,
                          pendingRelevantHistory: PendingRelevantHistory?,
                          reactionTarget: (id: String, conversationID: String)? = nil,
                          resumed: SuspendedAgentTaskSnapshot? = nil) {
        var request = baseRequest
        request.parallelGroupID = parallelGroupID
        if isRunning && !request.context.contains(where: { $0.sourceID == "corrected-request" }) {
            request.context.append(ContextSnippet(sourceID: "parallel-lane-start",
                text: "另一件事还在处理。只处理当前请求，若需工具，先用用户的语言自然接一句，如‘好，这件我也同步看下’。"))
        }
        let cid = request.sessionID
        let lane = beginResponse(taskID: request.taskID, reactionTarget: reactionTarget, request: request)
        let onLateResult: AgentHost.LateResultHandler = { [weak self] action, result in
            await self?.reconcileInterruptedTool(action, result: result, conversationID: cid)
        }
        lane.streamTask = Task { [request] in
            var request = request
            let recalled = await relevantHistorySnippets(pendingRelevantHistory)
            if !recalled.isEmpty, let index = pendingRelevantHistory?.insertionIndex {
                request.context.insert(contentsOf: recalled, at: min(index, request.context.count))
            }
            if let resumed { await seedResumedSession(resumed, cid: cid) }
            if lane.isStopped {
                lane.state = .cancelled
            } else {
                lane.submitted = true
                let stream = await agent.submit(request, onLateResult: onLateResult)
                if lane.isStopped { await agent.cancel(taskID: lane.taskID) }
                for await event in stream { handle(event, conversationID: cid, taskID: lane.taskID) }
            }
            let delta = await suspensionContext(for: lane, agent: agent)
            finishTask(conversationID: cid, taskID: lane.taskID, delta: delta)
        }
    }

    func stop(taskID: String? = nil) {
        guard let id = taskID ?? runningLaneIDs.last, let lane = activeLanes[id], !lane.isStopped else { return }
        lane.replyStream.flushDraft()
        lane.isStopped = true
        lane.state = .cancelled
        _ = lane.ledger.stop(taskID: id, currentComposerDraft: draft)
        lane.replyStream.reset()
        lane.clearLongWaitStatus()
        if let agent = app.agent, lane.submitted { Task { await agent.cancel(taskID: id) } }
    }

    func stopAll() {
        for id in runningLaneIDs.reversed() {
            stop(taskID: id)
        }
    }

    func releaseLane(_ lane: ActiveTaskLane, completedReplyID: String?) {
        let cid = lane.conversationID
        lane.clearLongWaitStatus()
        lane.streamTask = nil
        lastState = lane.state
        activeLanes[lane.taskID] = nil
        activeLaneOrder.removeAll { $0 == lane.taskID }
        if !activeLanes.values.contains(where: { $0.conversationID == cid }) {
            app.activeConversationIDs.remove(cid)
        }
        recordForMemory(cid)
        reloadConversations()
        if !lane.restarting && !queuedFollowUps.isEmpty {
            let next = queuedFollowUps.removeFirst()
            syncLedgerFollowUps()
            dispatchQueuedFollowUp(next)
        } else if !isRunning && !lane.restarting {
            if let completedReplyID, app.settings.agentReplyNotifications == true { onReplyCompleted?(completedReplyID) }
            Task { await app.maintainConversationHistory() }
        }
    }
}
