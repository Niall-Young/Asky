import Foundation
import Contracts
import ToolService
import os

private final class HeartbeatThrottle: Sendable {
    private let interval: TimeInterval
    private let lastSent = OSAllocatedUnfairLock<Date?>(initialState: nil)
    private let emit: @Sendable () -> Void

    init(interval: TimeInterval = 5, emit: @escaping @Sendable () -> Void) {
        self.interval = interval
        self.emit = emit
    }

    func pulse(now: Date = Date()) {
        let shouldEmit = lastSent.withLock { previous -> Bool in
            if let previous, now.timeIntervalSince(previous) < interval {
                return false
            }
            previous = now
            return true
        }
        if shouldEmit { emit() }
    }
}

/// In-process Swift runtime. Local providers own separate, cancellable CLI processes.
/// Negative identity is local to this adapter; terminate never sends a Unix signal.
public final class NativeRuntime: RuntimeProcess, Sendable {
    public let pid = -Int32.random(in: 1...Int32.max)
    public let output: AsyncStream<Data>
    private let commands: AsyncStream<Data>.Continuation
    private let engine: NativeAgentEngine
    let codex: CodexChat

    public convenience init(storage: AgentSessionStorage, client: NativeModelClient = .init(),
                imageValidator: @escaping @Sendable ([URL]) async throws -> Set<URL> = {
                    try await ChatImageService.shared.availableImages($0)
                }) {
        self.init(storage: storage, client: client, codex: CodexChat(), imageValidator: imageValidator)
    }

    init(storage: AgentSessionStorage, client: NativeModelClient = .init(), codex: CodexChat,
         imageValidator: @escaping @Sendable ([URL]) async throws -> Set<URL> = { Set($0) }) {
        let (output, events) = AsyncStream<Data>.makeStream()
        let (input, commands) = AsyncStream<Data>.makeStream()
        self.output = output; self.commands = commands
        let engine = NativeAgentEngine(storage: storage, client: client, codex: codex, events: events, imageValidator: imageValidator)
        self.engine = engine
        self.codex = codex
        Task {
            for await data in input { await engine.receive(data) }
            await engine.stop()
        }
    }
    func setToolsProvider(_ provider: @escaping @Sendable () async -> [ToolDefinition]) async {
        await engine.setToolsProvider(provider)
    }
    public func write(_ data: Data) throws { commands.yield(data) }
    public func closeInput() { commands.finish() }
    public func terminate(force: Bool) { commands.finish(); Task { await engine.stop() } }
    public func waitForExit() async -> Int32 { await engine.waitForExit() }

    static let maxPreToolNarrationCharacters = 140

    /// Pre-tool text becomes a permanent visible bubble in the transcript before the final reply.
    /// Restrict it to a single brief transition on the initial round before slow/external/write tools
    /// (or an initial mid-run follow-up handoff) so fast local lookups, mid-chain follow-up tool calls
    /// (e.g. "再查一下…"), and premature drafts never produce orphaned, duplicate, or contradictory
    /// assistant bubbles in one turn.
    static func shouldEmitPreToolNarration(
        narration: String,
        calls: [JSONValue],
        catalogue: [ToolDefinition],
        isMidRunFollowUp: Bool,
        isInitialRound: Bool,
        alreadyEmitted: Bool
    ) -> Bool {
        let trimmed = narration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isInitialRound,
              !trimmed.isEmpty,
              !alreadyEmitted,
              !trimmed.contains("\n\n"),
              !trimmed.contains("```"),
              trimmed.count <= maxPreToolNarrationCharacters else {
            return false
        }
        let executableCalls = calls.filter {
            !["ask_user", AICapabilityManager.skillReadToolName].contains($0["function"]?["name"]?.stringValue ?? "")
        }
        guard !executableCalls.isEmpty else { return false }
        if isMidRunFollowUp {
            return true
        }
        return executableCalls.contains { call in
            let name = call["function"]?["name"]?.stringValue ?? ""
            guard let definition = catalogue.first(where: { $0.name == name }) else { return false }
            if definition.effect == .write {
                if definition.source == .memory {
                    let raw = call["function"]?["arguments"]?.stringValue ?? "{}"
                    let args = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
                    return args?["userRequested"] == true
                }
                return true
            }
            switch definition.source {
            case .web, .maps, .plugins, .terminal:
                return true
            case .calendar, .reminders, .notes, .contacts, .chrome, .shortcuts, .messages, .memory, .clipboard,
                 .snippets, .quicklinks, .windowManagement, .systemActions, .askySettings,
                 .notepad, .conversations, .launcher:
                return false
            }
        }
    }
}

private actor NativeAgentEngine {
    let storage: AgentSessionStorage
    let client: NativeModelClient
    let codex: CodexChat
    let events: AsyncStream<Data>.Continuation
    let imageValidator: @Sendable ([URL]) async throws -> Set<URL>
    var config: RuntimeLaunchConfig?
    var tools: [ToolDefinition] = []
    private var toolsProvider: (@Sendable () async -> [ToolDefinition])?
    func setToolsProvider(_ provider: @escaping @Sendable () async -> [ToolDefinition]) {
        toolsProvider = provider
    }
    var guidance: [String] = []
    var promptConfig: AgentPromptConfiguration = .default
    var maxToolCalls = 50
    var jobs: [String: Task<Void, Never>] = [:]
    private var sessionJobs: [String: String] = [:]
    var pending: [String: CheckedContinuation<JSONValue, Never>] = [:]
    var exitWaiters: [CheckedContinuation<Int32, Never>] = []
    var stopped = false
    var stopping = false

    init(storage: AgentSessionStorage, client: NativeModelClient, codex: CodexChat, events: AsyncStream<Data>.Continuation,
         imageValidator: @escaping @Sendable ([URL]) async throws -> Set<URL>) {
        self.storage = storage; self.client = client; self.events = events
        self.codex = codex
        self.imageValidator = imageValidator
    }
    func send(_ frame: JSONValue) {
        var data = frame.canonicalData(); data.append(10); events.yield(data)
    }
    private nonisolated func checkedFrame(_ frame: JSONValue) throws -> Data {
        var data = frame.canonicalData()
        guard data.count <= WireProtocol.maxFrameBytes else { throw FrameError.oversized(data.count) }
        data.append(10)
        return data
    }

    private func callTool(_ frame: JSONValue, id: String) async throws -> JSONValue {
        let data = try checkedFrame(frame)
        try Task.checkCancellation()
        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            events.yield(data)
        }
    }

    func state(_ taskID: String, _ state: AgentTaskState, file: String? = nil) {
        var frame: [String: JSONValue] = ["type": "taskState", "taskID": .string(taskID), "state": .string(state.rawValue)]
        if let file { frame["sessionFile"] = .string(file) }
        send(.object(frame))
    }
    func receive(_ data: Data) async {
        guard !stopped, !stopping else { return }
        do {
            let value = try JSONDecoder().decode(JSONValue.self, from: data)
            switch value["type"]?.stringValue {
            case "hello": send(["type": "ready", "protocol": .number(Double(WireProtocol.version)), "runtime": "asky-native/1"])
            case "configure":
                guard let url = value["baseURL"]?.stringValue, let model = value["model"]?.stringValue,
                      let key = value["apiKey"]?.stringValue else { throw AgentHostError.notConfigured }
                let effort = value["reasoningEffort"]?.stringValue.flatMap(ReasoningEffort.init(rawValue:))
                config = RuntimeLaunchConfig(baseURL: url, model: model, apiKey: key, reasoningEffort: effort,
                    localProvider: value["localProvider"]?.stringValue.flatMap(LocalAIProvider.init(rawValue:)))
                maxToolCalls = value["maxToolRounds"]?.clampedInt(in: 1...Int.max) ?? 50
                try resources(value)
            case "reasoningEffort":
                config?.reasoningEffort = value["reasoningEffort"]?.stringValue.flatMap(ReasoningEffort.init(rawValue:))
            case "resources": try resources(value)
            case "prompt":
                let request = try JSONDecoder().decode(AgentRequest.self, from: (value["request"] ?? [:]).canonicalData())
                guard let config else { throw AgentHostError.notConfigured }
                let supportsTools = config.localProvider != .cursor && config.localProvider != .opencode
                let catalogue = supportsTools ? tools : [], guidance = supportsTools ? guidance : []
                let promptConfig = promptConfig, limit = maxToolCalls
                // A stopped task may still be flushing its last tool pair.
                let previous = sessionJobs[request.sessionID].flatMap { jobs[$0] }
                sessionJobs[request.sessionID] = request.taskID
                jobs[request.taskID] = Task {
                    await previous?.value
                    await run(request, legacy: value["sessionFile"]?.stringValue, config: config,
                              catalogue: catalogue, guidance: guidance, promptConfig: promptConfig, limit: limit)
                    jobs[request.taskID] = nil
                    if sessionJobs[request.sessionID] == request.taskID { sessionJobs[request.sessionID] = nil }
                }
            case "toolResult":
                if let id = value["callID"]?.stringValue { pending.removeValue(forKey: id)?.resume(returning: value["result"] ?? [:]) }
            case "cancel":
                if let id = value["taskID"]?.stringValue { cancel(id, outcomes: value["outcomes"]?.arrayValue) }
            case "shutdown": await stop()
            default: throw NativeModelError.failure(.unknown)
            }
        } catch { send(["type": "error", "message": .string(NativeModelError.userMessage(for: error))]) }
    }
    func resources(_ value: JSONValue) throws {
        tools = try JSONDecoder().decode([ToolDefinition].self, from: (value["tools"] ?? []).canonicalData()).filter(\.agentExposable)
        guidance = value["capabilityGuidance"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let style = value["promptStyle"]?.stringValue.flatMap(AgentPromptStyle.init(rawValue:)) ?? .friendly
        let custom = value["customInstructions"]?.stringValue
        let soul = value["soulContent"]?.stringValue
        promptConfig = AgentPromptConfiguration(style: style, customInstructions: custom, soulContent: soul)
    }
    func cancel(_ id: String, outcomes: [JSONValue]? = nil) {
        jobs[id]?.cancel()
        codex.cancel(id)
        for key in Array(pending.keys) where key.hasPrefix(id + ":") {
            // The host reports every dispatched call. Anything else was still in transit.
            let outcome = outcomes?.first { $0["requestID"]?.stringValue == key }
            let fallback: JSONValue = outcomes == nil
                ? ["status": "pendingVerification", "error": ["message": "调用已中断，结果待核实，不要重放写入。"]]
                : ["status": "cancelled"]
            pending.removeValue(forKey: key)?.resume(returning: outcome ?? fallback)
        }
    }
    func stop() async {
        guard !stopped else { return }
        if stopping { _ = await waitForExit(); return }
        stopping = true
        let active = Array(jobs.values)
        for id in Array(jobs.keys) { cancel(id) }
        await codex.shutdown()
        for job in active { await job.value }
        config = nil; tools = []; guidance = []; promptConfig = .default
        stopped = true
        events.finish()
        exitWaiters.forEach { $0.resume(returning: 0) }; exitWaiters.removeAll()
    }
    func waitForExit() async -> Int32 {
        if stopped { return 0 }
        return await withCheckedContinuation { exitWaiters.append($0) }
    }

    func definitions(_ catalogue: [ToolDefinition]) -> [JSONValue] {
        catalogue.map { definition in
            var schema = definition.inputSchema.objectValue ?? [:]
            if definition.effect == .write && definition.confirmation != .never {
                var properties = schema["properties"]?.objectValue ?? [:]
                let description = definition.source == .memory
                    ? "仅当用户明确要求写入、修改或删除记忆（如“记住…”“帮我写到记忆里”“把记忆里这条改了”“忘掉这条记忆”）时为 true（客户端会展示记忆卡片）；日常聊天顺带提及信息或仅纠正事实、未明确要求操作记忆时必须为 false（无感静默处理，不展示卡片）"
                    : "仅当用户明确要求执行此操作，或当前补充信息是在继续同一已明确授权且未撤回的任务时为 true；额外推断的操作、仅咨询或预填建议为 false"
                properties["userRequested"] = ["type": "boolean", "description": .string(description)]
                schema["properties"] = .object(properties)
            }
            return ["type": "function", "function": ["name": .string(definition.name), "description": .string(definition.summary), "parameters": .object(schema)]]
        } + [["type": "function", "function": ["name": "ask_user", "description": "仅在先查上下文和可用工具后，仍缺少会实质影响结果的关键信息时提问；不询问可合理默认的细节。结束本轮等待回答。", "parameters": ["type": "object", "properties": ["question": ["type": "string", "minLength": 1, "maxLength": 500]], "required": ["question"], "additionalProperties": false]]]]
    }

    /// A verified side effect or an unknown outcome must survive a crash between tool calls.
    static func needsDurableCheckpoint(_ result: JSONValue) -> Bool {
        if let readback = result["readback"], readback != .null { return true }
        return result["status"]?.stringValue == "pendingVerification"
    }

    private func readTool(_ call: JSONValue, taskID: String, ordinal: Int) async throws -> JSONValue {
        try Task.checkCancellation()
        let raw = call["function"]?["arguments"]?.stringValue ?? "{}"
        let arguments = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
        var params = arguments.objectValue ?? [:]
        params.removeValue(forKey: "userRequested")
        let callID = taskID + ":" + String(ordinal)
        return try await callTool(["type": "toolCall", "taskID": .string(taskID), "callID": .string(callID),
            "tool": call["function"]?["name"] ?? "", "arguments": .object(params), "intent": "aiSuggested"], id: callID)
    }

    private func performCompaction(
        taskID: String,
        sessionID: String,
        messages: [JSONValue],
        plan: NativeContextCompactor.SplitPlan,
        config: RuntimeLaunchConfig,
        compactionSystem: JSONValue
    ) async throws -> ([JSONValue], String) {
        state(taskID, .compacting)
        let old: [JSONValue]
        switch plan {
        case .multiTurn(let boundary):
            old = Array(messages[..<boundary])
        case .singleTurn(let splitIndex):
            old = Array(messages[..<splitIndex])
        }
        let prepared = NativeContextCompactor.prepareCompactionInput(old)
        let summary = try await client.complete(
            config: config,
            messages: [compactionSystem] + (try await storage.materialize(prepared)) + [NativeContextCompactor.summaryPrompt],
            tools: [],
            phase: .compaction,
            delta: { _ in }
        )
        guard !summary.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NativeModelError.failure(.compactionFailed)
        }
        let compacted = NativeContextCompactor.applySummary(summary.text, to: messages, plan: plan)
        let savedFile = try await storage.save(sessionID: sessionID, messages: compacted)
        state(taskID, .running, file: savedFile)
        return (compacted, savedFile)
    }

    func run(_ request: AgentRequest, legacy: String?, config: RuntimeLaunchConfig, catalogue: [ToolDefinition], guidance: [String], promptConfig: AgentPromptConfiguration, limit: Int) async {
        let id = request.taskID
        var messages: [JSONValue] = []
        var file: String?
        var ownsSessionFile = false
        var persistentCodex = config.localProvider == .codex
        var continuingCodex = false
        defer { if persistentCodex { codex.cancel(id) } }
        do {
            let reads = Set(catalogue.filter { $0.effect == .read }.map(\.name))
            messages = try await storage.load(sessionID: request.sessionID, legacyPath: legacy, readTools: reads)
            try Task.checkCancellation()
            messages.append(["role": "user", "content": try await storage.input(request)])
            file = try await storage.save(sessionID: request.sessionID, messages: messages)
            ownsSessionFile = true
            state(id, .running, file: file)
            let capabilities = NativePromptCapabilities.from(catalogue: catalogue)
            let system: JSONValue = ["role": "system", "content": .string(NativeAgentPrompt.system(promptConfig: promptConfig, guidance: guidance, capabilities: capabilities))]
            let compactionSystem: JSONValue = ["role": "system", "content": .string(NativeAgentPrompt.compactionSystemPrompt)]
            var catalogue = catalogue
            var available = definitions(catalogue)
            let isMidRunFollowUp = request.context.contains { $0.sourceID == "mid-run-followup" }
            var phase = ModelRequestPhase.initial
            var count = 0
            var webCoolingDown = false
            var illustrationsFinished = false
            var illustrationFallbackUsed = false
            var illustrationFallbackPending = false
            var illustrationFallbackSearchUsed = false
            var illustrationFallbackSearchBlocked = false
            var emittedPreToolNarration = false
            var imageCorrection: String?
            var calendarListState: NativeCalendarFormGuard.CalendarListState = .notFetched
            var calendarFormCorrection: String?
            var calendarListCorrectionSent = false
            var calendarFieldCorrectionSent = false
            var lastPromptTokens: Int?
            var aggressiveToolFold = false
            let eventsContinuation = events
            let heartbeatFrame = try? checkedFrame(["type": "heartbeat", "taskID": .string(id)])
            let heartbeat = HeartbeatThrottle {
                if let heartbeatFrame {
                    eventsContinuation.yield(heartbeatFrame)
                }
            }
            while true {
                try Task.checkCancellation()
                // Proactive compaction: prefer provider-reported prompt_tokens, with a conservative
                // UTF-8 byte budget fallback. Supports both multi-turn user boundaries and single-turn tool chains.
                if !continuingCodex, NativeContextCompactor.shouldCompact(messages: messages, lastPromptTokens: lastPromptTokens),
                   let plan = NativeContextCompactor.splitPlan(for: messages) {
                    (messages, file) = try await performCompaction(
                        taskID: id,
                        sessionID: request.sessionID,
                        messages: messages,
                        plan: plan,
                        config: config,
                        compactionSystem: compactionSystem
                    )
                    lastPromptTokens = nil
                    aggressiveToolFold = false
                }
                let isInitialRound = (phase == .initial)
                // Keep the prompt prefix stable except after explicit MCP discovery.
                // Runtime guards below still block any further web calls once cooled down or finalized.
                // Tool-capable rounds can end in suppressed narration or a rejected draft.
                // Only tool-free completions can publish prose before those decisions.
                let preview = OSAllocatedUnfairLock(initialState: (text: "", held: false))
                let response: NativeCompletion
                var reactiveCompacted = false
                while true {
                    if continuingCodex {
                        // Return the checked result to the outstanding server request. The same
                        // Codex turn already holds the prompt, attachments and earlier results.
                        let completed = try await codex.complete(task: id, session: request.sessionID, config: config,
                            messages: Array(messages.suffix(1)), tools: available, continuing: true,
                            onActivity: { heartbeat.pulse() })
                        continuingCodex = !completed.calls.isEmpty
                        response = completed
                        break
                    }
                    let projected = NativeContextCompactor.projectForRequest(messages, aggressiveFold: aggressiveToolFold)
                    var completionMessages = [system] + (try await storage.materialize(projected))
                    if isMidRunFollowUp && isInitialRound {
                        completionMessages.append(["role": "system", "content": .string(NativeAgentPrompt.midRunFollowUpGuidance)])
                    }
                    if webCoolingDown {
                        completionMessages.append(["role": "system", "content": "本轮所有联网来源正在冷却，网页搜索和读页已暂停；不要换词重试或等待冷却。本轮立即基于已取得的有效资料完成回答，依据联网结果写出的事实仍须在对应段落用 Markdown 链接（如 [来源](url)）附真实来源，无法核实的部分如实说明，不猜图片链接，不把历史回复当作已核实来源。"])
                    }
                    if illustrationsFinished {
                        completionMessages.append(["role": "system", "content": "本轮已完成最后一批 imagesOnly 配图查询，本轮不再允许新的网页搜索或读页。立即基于已经取得的文字证据与相关图片完成回答；依据联网结果写出的文字事实仍须在对应段落用 Markdown 链接（如 [来源](url)）附真实来源，不能只给配图附来源。有几张合适图片就用几张，不为凑齐图片再搜索或编造图片。普通区别比较用一句结论、一个紧凑对比表和配图即可，不再逐项重复表格，也不额外增加行程推荐；用户明确要求详细内容时遵从。"])
                    } else if illustrationFallbackPending {
                        completionMessages.append(["role": "system", "content": "上一批 imagesOnly 配图查询未取得任何可用图片候选；本轮仅允许最多补搜或换读 1 批更准确的公开页面（如维基百科、百度百科或“对象名 照片”），之后立即基于已有文字与图片作答；依据联网结果写出的文字事实仍须在对应段落用 Markdown 链接（如 [来源](url)）附真实来源，不能只给配图附来源。"])
                    }
                    if let imageCorrection {
                        completionMessages.append(["role": "system", "content": .string(imageCorrection)])
                    }
                    if let calendarFormCorrection {
                        completionMessages.append(["role": "system", "content": .string(calendarFormCorrection)])
                    }
                    do {
                        if persistentCodex {
                            do {
                                let completed = try await codex.complete(task: id, session: request.sessionID,
                                    config: config, messages: completionMessages, tools: available,
                                    onActivity: { heartbeat.pulse() })
                                continuingCodex = !completed.calls.isEmpty
                                response = completed
                                break
                            } catch CodexChat.Compatibility.legacy where count == 0 {
                                persistentCodex = false
                            }
                        }
                        let completed = try await client.complete(config: config, messages: completionMessages,
                            tools: available, phase: phase, delta: { [self, toolFree = catalogue.isEmpty] part in
                                guard toolFree, !part.isEmpty, !Task.isCancelled else { return }
                                preview.withLock { state in
                                    guard !state.held else { return }
                                    // Keep Markdown images and links behind validation/restoration,
                                    // including an image opener split between callbacks.
                                    let prefix = String(part.prefix { $0 != "[" && $0 != "!" })
                                    state.held = prefix != part
                                    guard !prefix.isEmpty, let frame = try? checkedFrame([
                                        "type": "textDelta", "taskID": .string(id), "text": .string(prefix)
                                    ]) else { return }
                                    state.text += prefix
                                    eventsContinuation.yield(frame)
                                }
                            },
                            onActivity: { heartbeat.pulse() })
                        lastPromptTokens = completed.promptTokens
                        response = completed
                        break
                    } catch let modelError as NativeModelError where modelError.failureReasonCategory == .contextTooLong {
                        // Reactive fallback Tier 1: zero-cost aggressive folding of older tool outputs.
                        if !aggressiveToolFold, NativeContextCompactor.foldOlderToolOutputs(messages, keepRecentGroups: 2).didFold {
                            aggressiveToolFold = true
                            continue
                        }
                        // Reactive fallback Tier 2: structured LLM handoff compaction (once per round).
                        if !reactiveCompacted, let plan = NativeContextCompactor.splitPlan(for: messages, aggressive: true) {
                            reactiveCompacted = true
                            (messages, file) = try await performCompaction(
                                taskID: id,
                                sessionID: request.sessionID,
                                messages: messages,
                                plan: plan,
                                config: config,
                                compactionSystem: compactionSystem
                            )
                            lastPromptTokens = nil
                            aggressiveToolFold = false
                            continue
                        }
                        throw modelError
                    }
                }
                phase = .continuation
                try Task.checkCancellation()
                if response.calls.isEmpty {
                    let images = Set(NativeReplyImages.images(in: response.text).map(\.url))
                    let allowed = NativeReplyImages.allowedURLs(messages: messages, userText: request.text)
                    let invented = images.subtracting(allowed)
                    if !invented.isEmpty, imageCorrection == nil,
                       catalogue.contains(where: { $0.name == "web_read_page" }), count < limit {
                        // Reject this draft before saving or publishing it. A single correction
                        // may obtain real candidates; it cannot restart a terminal image batch.
                        imageCorrection = "上一份草稿使用了没有工具来源的图片链接，已被拦截且没有展示。只能原样使用工具 images 中的 url 或用户提供的直链，不得改写域名、尺寸、文件名或拼接 Wikimedia 路径。重新回答原问题，勿提及内部校验；没有真实候选就只回答文字。"
                        if allowed.isEmpty, !webCoolingDown, !illustrationsFinished {
                            imageCorrection! += "先用 web_read_page 从准确页面获取真实候选，需要时使用 web_search。"
                        } else {
                            imageCorrection! += "本轮不再联网，只从以下已有候选中选择相关图片（必须逐字复制 URL）：\n" + allowed.map(\.absoluteString).sorted().joined(separator: "\n")
                        }
                        continue
                    }
                    let sourced = images.intersection(allowed)
                    let loaded = sourced.isEmpty ? Set<URL>() : try await imageValidator(Array(sourced))
                    try Task.checkCancellation()
                    let cleanedImages = NativeReplyImages.removing(images.subtracting(loaded), from: response.text)
                    let text = NativeReplyLinks.restoringQueryParameters(
                        in: cleanedImages,
                        messages: messages,
                        userText: request.text
                    )
                    if catalogue.contains(where: { $0.name == "calendar_list_calendars" }),
                       catalogue.contains(where: { $0.name == "calendar_create_event" }),
                       count < limit {
                        let isUnfetched = (calendarListState == .notFetched)
                        let canCorrect = isUnfetched ? !calendarListCorrectionSent : !calendarFieldCorrectionSent
                        if canCorrect,
                           let correction = NativeCalendarFormGuard.correction(
                               draft: text,
                               userText: request.text,
                               calendarListState: calendarListState
                           ) {
                            if isUnfetched {
                                calendarListCorrectionSent = true
                            } else {
                                calendarFieldCorrectionSent = true
                            }
                            calendarFormCorrection = correction
                            continue
                        }
                    }
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw NativeModelError.failure(.emptyResponse)
                    }
                    let published = preview.withLock { $0.text }
                    let remaining = text.hasPrefix(published) ? String(text.dropFirst(published.count)) : ""
                    let delta = try checkedFrame(["type": "textDelta", "taskID": .string(id), "text": .string(remaining)])
                    let message = try checkedFrame(["type": "message", "taskID": .string(id), "text": .string(text)])
                    messages.append(NativeCompletion(text: text).message)
                    file = try await storage.save(sessionID: request.sessionID, messages: messages)
                    if !remaining.isEmpty { events.yield(delta) }
                    events.yield(message)
                    state(id, .completed, file: file); return
                }
                let narration = AgentMessageSplit.strippingMarkers(
                    NativeReplyImages.removing(Set(NativeReplyImages.images(in: response.text).map(\.url)), from: response.text)
                )
                let emitNarration = NativeRuntime.shouldEmitPreToolNarration(
                    narration: narration,
                    calls: response.calls,
                    catalogue: catalogue,
                    isMidRunFollowUp: isMidRunFollowUp,
                    isInitialRound: isInitialRound,
                    alreadyEmitted: emittedPreToolNarration
                )
                var recordedResponse = response
                // Only keep text in assistant history if it was actually shown to the user;
                // otherwise later rounds assume the user already saw suppressed narration.
                recordedResponse.text = emitNarration ? narration : ""
                messages.append(recordedResponse.message)
                file = try await storage.save(sessionID: request.sessionID, messages: messages, checkpoint: true)
                if emitNarration {
                    emittedPreToolNarration = true
                    events.yield(try checkedFrame(["type": "textDelta", "taskID": .string(id), "text": .string(narration)]))
                }
                // imagesOnly explicitly means factual research is complete. One terminal image
                // batch prevents optional illustrations from restarting the research loop,
                // while an all-empty first batch gets at most one bounded fallback attempt.
                let finalImageBatch = response.calls.allSatisfy { call in
                    guard call["function"]?["name"] == "web_read_page",
                          let raw = call["function"]?["arguments"]?.stringValue,
                          let args = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)) else { return false }
                    return args["imagesOnly"] == true
                }
                let roundCalledWebSearch = response.calls.contains { $0["function"]?["name"]?.stringValue == "web_search" }
                let roundCalledWebRead = response.calls.contains { $0["function"]?["name"]?.stringValue == "web_read_page" }
                var index = 0
                while index < response.calls.count {
                    // Only adjacent, independent public-web reads may overlap. Writes, plugins,
                    // confirmation and ask_user remain barriers, preserving their original order.
                    let batch = Array(response.calls[index...].prefix { call in
                        let name = call["function"]?["name"]?.stringValue ?? ""
                        return !webCoolingDown && !illustrationsFinished
                            && !(illustrationFallbackSearchUsed && name == "web_search")
                            && ["web_search", "web_read_page"].contains(name)
                            && catalogue.contains {
                            $0.name == name && $0.source == .web && $0.effect == .read && $0.confirmation == .never
                        }
                    })
                    if batch.count > 1 {
                        try Task.checkCancellation()
                        guard count + batch.count <= limit else { throw NativeModelError.failure(.toolRoundLimit) }
                        // Validate the whole batch before starting any continuation. A malformed
                        // sibling must not leave another child suspended after the group throws.
                        for call in batch {
                            _ = try JSONDecoder().decode(JSONValue.self,
                                from: Data((call["function"]?["arguments"]?.stringValue ?? "{}").utf8))
                        }
                        let firstOrdinal = count + 1
                        count += batch.count
                        let results = try await withThrowingTaskGroup(of: (Int, JSONValue).self) { group in
                            for (offset, call) in batch.prefix(3).enumerated() {
                                group.addTask { (offset, try await self.readTool(call, taskID: id, ordinal: firstOrdinal + offset)) }
                            }
                            var next = min(3, batch.count)
                            var results: [(Int, JSONValue)] = []
                            for try await result in group {
                                results.append(result)
                                if next < batch.count {
                                    let offset = next, call = batch[next]
                                    next += 1
                                    group.addTask { (offset, try await self.readTool(call, taskID: id, ordinal: firstOrdinal + offset)) }
                                }
                            }
                            return results.sorted { $0.0 < $1.0 }
                        }
                        for (offset, result) in results {
                            webCoolingDown = webCoolingDown || NativeWebContext.allSourcesCoolingDown(result)
                            messages.append(["role": "tool", "tool_call_id": batch[offset]["id"] ?? "",
                                "content": .string(String(decoding: result.canonicalData(), as: UTF8.self))])
                        }
                        index += batch.count
                        continue
                    }
                    let call = response.calls[index]
                    try Task.checkCancellation()
                    count += 1
                    guard count <= limit else { throw NativeModelError.failure(.toolRoundLimit) }
                    let raw = call["function"]?["arguments"]?.stringValue ?? "{}"
                    let arguments = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
                    let name = call["function"]?["name"]?.stringValue ?? ""
                    let modelID = call["id"]?.stringValue ?? ""
                    let definition = catalogue.first(where: { $0.name == name })
                    var result: JSONValue
                    var question: String?
                    if (webCoolingDown || illustrationsFinished) && ["web_search", "web_read_page"].contains(name) {
                        result = ["status": "failed", "error": ["message": "本轮网页查询已结束；请使用已取得资料完成回答，不再追加搜索。"]]
                    } else if illustrationFallbackSearchUsed && name == "web_search" {
                        result = ["status": "failed", "error": ["message": "本轮补搜次数已用完；请直接调用 web_read_page 读取已找到的页面或基于已有资料作答。"]]
                    } else if name == "ask_user" {
                        if let q = arguments["question"]?.stringValue, !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, q.count <= 500 {
                            question = q; result = ["status": "awaitingInput", "question": .string(q)]
                        } else { result = ["status": "failed", "error": ["message": "问题须为 1–500 字"]] }
                    } else if let definition {
                        let callID = id + ":" + String(count)
                        var params = arguments.objectValue ?? [:]
                        let explicit = definition.effect == .write && (definition.confirmation == .never || params.removeValue(forKey: "userRequested") == true)
                        params.removeValue(forKey: "userRequested")
                        result = try await callTool(["type": "toolCall", "taskID": .string(id), "callID": .string(callID),
                            "tool": .string(name), "arguments": .object(params),
                            "intent": .string(explicit ? "explicitRequest" : "aiSuggested")], id: callID)
                        if name == ExternalMCPManager.searchToolName, result["status"] == "completed", let toolsProvider {
                            // Refresh only this turn's MCP slice from the host, never from model-supplied schemas.
                            let refreshed = await toolsProvider()
                            catalogue.removeAll { ExternalMCPManager.owns($0.name) }
                            catalogue += refreshed.filter { $0.agentExposable && ExternalMCPManager.owns($0.name) }
                            let updated = definitions(catalogue)
                            if continuingCodex && updated != available {
                                // Codex fixes dynamic tools at thread/start. Resume from the saved transcript.
                                codex.cancel(id)
                                continuingCodex = false
                            }
                            available = updated
                        }
                    } else { result = ["status": "failed", "error": ["message": "工具未启用或不存在"]] }
                    if ["web_search", "web_read_page"].contains(name) {
                        webCoolingDown = webCoolingDown || NativeWebContext.allSourcesCoolingDown(result)
                    }
                    if name == "calendar_list_calendars" {
                        calendarListState = NativeCalendarFormGuard.calendarListState(from: result)
                        calendarFormCorrection = nil
                    }
                    messages.append(["role": "tool", "tool_call_id": .string(modelID), "content": .string(String(decoding: result.canonicalData(), as: UTF8.self))])
                    // An unexpected process exit cannot be caught, so a result that already changed
                    // the outside world, or whose outcome is unknown, must be durable before the next
                    // call starts. Pure reads still wait for the round boundary.
                    if definition?.effect == .write || Self.needsDurableCheckpoint(result) {
                        file = try await storage.save(sessionID: request.sessionID, messages: messages, checkpoint: true)
                    }
                    if let question {
                        // Do not execute any sibling calls after asking for input.
                        for skipped in response.calls.dropFirst(index + 1) {
                            messages.append(["role": "tool", "tool_call_id": skipped["id"] ?? "", "content": "{\"status\":\"cancelled\",\"message\":\"等待用户补充，未执行\"}"])
                        }
                        file = try await storage.save(sessionID: request.sessionID, messages: messages)
                        send(["type": "clarification", "taskID": .string(id), "question": .string(question)])
                        state(id, .awaitingInput, file: file); return
                    }
                    index += 1
                }
                // Side-effecting results are already checkpointed above. Persist the remaining
                // read results once here instead of once per call.
                file = try await storage.save(sessionID: request.sessionID, messages: messages, checkpoint: true)
                if finalImageBatch {
                    let hasToolImages = !NativeReplyImages.toolImageURLs(messages: messages).isEmpty
                    if hasToolImages || illustrationFallbackUsed || webCoolingDown {
                        illustrationsFinished = true
                        illustrationFallbackPending = false
                    } else {
                        illustrationFallbackUsed = true
                        illustrationFallbackPending = true
                    }
                } else if illustrationFallbackUsed {
                    illustrationFallbackPending = false
                    if roundCalledWebRead {
                        illustrationsFinished = true
                    } else if roundCalledWebSearch {
                        if illustrationFallbackSearchUsed {
                            if illustrationFallbackSearchBlocked {
                                illustrationsFinished = true
                            } else {
                                illustrationFallbackSearchBlocked = true
                            }
                        } else {
                            illustrationFallbackSearchUsed = true
                        }
                    }
                }
            }
        } catch {
            // Never leave a failed or cancelled turn behind the in-memory transcript: restore still
            // sees every completed tool pair. The interrupted call received the host's
            // outcome. Remaining siblings were queued but never executed.
            if Task.isCancelled { messages = AgentSessionStorage.repair(messages, skipped: true) }
            if ownsSessionFile, let flushed = try? await storage.save(sessionID: request.sessionID, messages: messages) {
                file = flushed
            }
            if Task.isCancelled { state(id, .cancelled, file: file) }
            else {
                // Never expose raw technical diagnostics or credentials to the conversation UI.
                let reason = NativeModelError.userMessage(for: error, redacting: config.apiKey)
                send(["type": "error", "taskID": .string(id), "message": .string(reason)])
                state(id, .failed, file: file)
            }
        }
    }
}
