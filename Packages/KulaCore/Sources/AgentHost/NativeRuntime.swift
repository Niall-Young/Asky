import Foundation
import CryptoKit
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

/// Detects consecutive identical tool calls + outputs after stripping dynamic timestamp fields
/// (`retrievedAt`, `timestamp`, etc.). Trips after `threshold` (default 6) identical consecutive steps
/// so the runtime stops looping and transitions into a final `tools: []` summary.
struct RepeatCallGuard: Sendable {
    static let defaultThreshold = 6
    private static let volatileKeys: Set<String> = [
        "retrievedat", "timestamp", "fetchedat", "checkedat", "generatedat",
        "executedat", "servertime", "requestid", "durationms", "elapsedms",
        "retrieved_at", "fetched_at", "checked_at", "generated_at",
        "executed_at", "server_time", "request_id", "duration_ms", "elapsed_ms"
    ]

    let threshold: Int
    private(set) var lastFingerprint: String?
    private(set) var consecutiveCount = 0

    init(threshold: Int = RepeatCallGuard.defaultThreshold) {
        self.threshold = max(2, threshold)
    }

    mutating func reset() {
        lastFingerprint = nil
        consecutiveCount = 0
    }

    /// Records a tool call and its output. Returns `true` once `threshold` consecutive identical
    /// call+output fingerprints have occurred.
    mutating func record(tool: String, arguments: JSONValue, result: JSONValue) -> Bool {
        let fingerprint = Self.fingerprint(tool: tool, arguments: arguments, result: result)
        if fingerprint == lastFingerprint {
            consecutiveCount += 1
        } else {
            lastFingerprint = fingerprint
            consecutiveCount = 1
        }
        return consecutiveCount >= threshold
    }

    static func stripVolatileFields(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let dict):
            var cleaned: [String: JSONValue] = [:]
            for (k, v) in dict where !volatileKeys.contains(k.lowercased()) {
                cleaned[k] = stripVolatileFields(v)
            }
            return .object(cleaned)
        case .array(let arr):
            return .array(arr.map(stripVolatileFields))
        default:
            return value
        }
    }

    static func fingerprint(tool: String, arguments: JSONValue, result: JSONValue) -> String {
        let cleanArgs = stripVolatileFields(arguments)
        let cleanResult = stripVolatileFields(result)
        var data = Data(tool.utf8)
        data.append(0x0A)
        data.append(cleanArgs.canonicalData())
        data.append(0x0A)
        data.append(cleanResult.canonicalData())
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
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
    let claude: ClaudeChat

    public static let toolOutputReadToolName = "tool_output_read"
    public static let researchSubtaskToolName = "research_subtask"

    public convenience init(storage: AgentSessionStorage, client: NativeModelClient = .init(),
                onWatermarkAdjustment: (@Sendable (ContextWatermarkAdjustment) -> Void)? = nil,
                watermarkLookup: (@Sendable (String, String, Int) -> Int)? = nil,
                imageValidator: @escaping @Sendable ([URL]) async throws -> Set<URL> = {
                    try await ChatImageService.shared.availableImages($0)
                }) {
        self.init(
            storage: storage,
            client: client,
            codex: CodexChat(),
            claude: ClaudeChat(),
            onWatermarkAdjustment: onWatermarkAdjustment,
            watermarkLookup: watermarkLookup,
            imageValidator: imageValidator
        )
    }

    init(storage: AgentSessionStorage, client: NativeModelClient = .init(), codex: CodexChat,
         claude: ClaudeChat = ClaudeChat(),
         localToolSupportChecker: (@Sendable (LocalAIProvider) -> Bool)? = nil,
         onStepMetric: AgentHost.StepMetricHandler? = nil,
         mcpToolActivator: AgentHost.MCPToolActivator? = nil,
         onWatermarkAdjustment: (@Sendable (ContextWatermarkAdjustment) -> Void)? = nil,
         watermarkLookup: (@Sendable (String, String, Int) -> Int)? = nil,
         imageValidator: @escaping @Sendable ([URL]) async throws -> Set<URL> = { Set($0) }) {
        let (output, events) = AsyncStream<Data>.makeStream()
        let (input, commands) = AsyncStream<Data>.makeStream()
        self.output = output; self.commands = commands
        let engine = NativeAgentEngine(
            storage: storage,
            client: client,
            codex: codex,
            claude: claude,
            events: events,
            localToolSupportChecker: localToolSupportChecker ?? { LocalAIClient.isAskyMCPBridgeConfigured(for: $0) },
            onStepMetric: onStepMetric,
            mcpToolActivator: mcpToolActivator,
            onWatermarkAdjustment: onWatermarkAdjustment,
            watermarkLookup: watermarkLookup,
            imageValidator: imageValidator
        )
        self.engine = engine
        self.codex = codex
        self.claude = claude
        Task {
            for await data in input { await engine.receive(data) }
            await engine.stop()
        }
    }

    func setToolsProvider(_ provider: @escaping @Sendable () async -> [ToolDefinition]) async {
        await engine.setToolsProvider(provider)
    }
    func setMCPToolActivator(_ activator: AgentHost.MCPToolActivator?) async {
        await engine.setMCPToolActivator(activator)
    }
    func setStepMetricHandler(_ handler: AgentHost.StepMetricHandler?) async {
        await engine.setStepMetricHandler(handler)
    }
    public func setWatermarkHooks(
        lookup: (@Sendable (String, String, Int) -> Int)?,
        onAdjustment: (@Sendable (ContextWatermarkAdjustment) -> Void)?
    ) async {
        await engine.setWatermarkHooks(lookup: lookup, onAdjustment: onAdjustment)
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
            !["ask_user", AICapabilityManager.skillReadToolName, toolOutputReadToolName]
                .contains($0["function"]?["name"]?.stringValue ?? "")
        }
        guard !executableCalls.isEmpty else { return false }
        if isMidRunFollowUp {
            return true
        }
        return executableCalls.contains { call in
            let name = call["function"]?["name"]?.stringValue ?? ""
            if name == researchSubtaskToolName { return true }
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

private enum ConvergenceReason {
    case toolRoundLimit
    case repeatedToolCall
    case streamLoopAbort
    case outputLengthLimit

    var systemGuidance: String {
        switch self {
        case .toolRoundLimit:
            return "已达到本轮工具调用步数上限，工具已关闭。请立即基于以上已获取的全部真实工具结果与上下文，为用户输出清晰完整的阶段结论与最终答复；尚未查明的部分如实说明，不要虚构。"
        case .repeatedToolCall:
            return "检测到连续重复执行相同工具调用且输出一致，已自动中止重复并关闭工具。请立即综合已有真实结果直接输出结论与下一步建议，不要继续重复查询。"
        case .streamLoopAbort:
            return "上一轮生成陷入重复循环，工具已关闭。请用简洁清晰的语言直接基于已掌握的信息输出最终答复，不要复读或生成冗长模板。"
        case .outputLengthLimit:
            return "上一份草稿达到单次输出长度上限被截断。工具已关闭，请用更精炼的结构完整输出核心结论与关键来源链接，确保句子完整收尾。"
        }
    }
}

private actor NativeAgentEngine {
    let storage: AgentSessionStorage
    let client: NativeModelClient
    let codex: CodexChat
    let claude: ClaudeChat
    let events: AsyncStream<Data>.Continuation
    let localToolSupportChecker: @Sendable (LocalAIProvider) -> Bool
    let imageValidator: @Sendable ([URL]) async throws -> Set<URL>
    var config: RuntimeLaunchConfig?
    var tools: [ToolDefinition] = []
    private var toolsProvider: (@Sendable () async -> [ToolDefinition])?
    private var mcpToolActivator: AgentHost.MCPToolActivator?
    private var stepMetricHandler: AgentHost.StepMetricHandler?
    private var onWatermarkAdjustment: (@Sendable (ContextWatermarkAdjustment) -> Void)?
    private var watermarkLookup: (@Sendable (String, String, Int) -> Int)?

    func setToolsProvider(_ provider: @escaping @Sendable () async -> [ToolDefinition]) {
        toolsProvider = provider
    }
    func setMCPToolActivator(_ activator: AgentHost.MCPToolActivator?) {
        mcpToolActivator = activator
    }
    func setStepMetricHandler(_ handler: AgentHost.StepMetricHandler?) {
        stepMetricHandler = handler
    }
    func setWatermarkHooks(
        lookup: (@Sendable (String, String, Int) -> Int)?,
        onAdjustment: (@Sendable (ContextWatermarkAdjustment) -> Void)?
    ) {
        watermarkLookup = lookup
        onWatermarkAdjustment = onAdjustment
    }

    var guidance: [String] = []
    var promptConfig: AgentPromptConfiguration = .default
    var maxToolCalls = 50
    var jobs: [String: Task<Void, Never>] = [:]
    private var sessionJobs: [String: String] = [:]
    var pending: [String: CheckedContinuation<JSONValue, Never>] = [:]
    var pendingSteers: [String: [AgentRequest]] = [:]
    var exitWaiters: [CheckedContinuation<Int32, Never>] = []
    var stopped = false
    var stopping = false

    init(
        storage: AgentSessionStorage,
        client: NativeModelClient,
        codex: CodexChat,
        claude: ClaudeChat,
        events: AsyncStream<Data>.Continuation,
        localToolSupportChecker: @escaping @Sendable (LocalAIProvider) -> Bool,
        onStepMetric: AgentHost.StepMetricHandler?,
        mcpToolActivator: AgentHost.MCPToolActivator?,
        onWatermarkAdjustment: (@Sendable (ContextWatermarkAdjustment) -> Void)?,
        watermarkLookup: (@Sendable (String, String, Int) -> Int)?,
        imageValidator: @escaping @Sendable ([URL]) async throws -> Set<URL>
    ) {
        self.storage = storage
        self.client = client
        self.events = events
        self.codex = codex
        self.claude = claude
        self.localToolSupportChecker = localToolSupportChecker
        self.stepMetricHandler = onStepMetric
        self.mcpToolActivator = mcpToolActivator
        self.onWatermarkAdjustment = onWatermarkAdjustment
        self.watermarkLookup = watermarkLookup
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
                let supportsTools: Bool
                if let provider = config.localProvider {
                    supportsTools = localToolSupportChecker(provider)
                } else {
                    supportsTools = true
                }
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
                    pendingSteers[request.taskID] = nil
                    if sessionJobs[request.sessionID] == request.taskID { sessionJobs[request.sessionID] = nil }
                }
            case "steer":
                guard let taskID = value["taskID"]?.stringValue else { throw NativeModelError.failure(.unknown) }
                let steered = try JSONDecoder().decode(AgentRequest.self, from: (value["request"] ?? [:]).canonicalData())
                if jobs[taskID] != nil {
                    pendingSteers[taskID, default: []].append(steered)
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
        pendingSteers[id] = nil
        codex.cancel(id)
        claude.cancel(id)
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
        await claude.shutdown()
        for job in active { await job.value }
        config = nil; tools = []; guidance = []; promptConfig = .default
        pendingSteers.removeAll()
        stopped = true
        events.finish()
        exitWaiters.forEach { $0.resume(returning: 0) }; exitWaiters.removeAll()
    }

    func waitForExit() async -> Int32 {
        if stopped { return 0 }
        return await withCheckedContinuation { exitWaiters.append($0) }
    }

    private func drainPendingSteers(for taskID: String) -> [AgentRequest] {
        pendingSteers.removeValue(forKey: taskID) ?? []
    }

    private func hasPendingSteers(for taskID: String) -> Bool {
        !(pendingSteers[taskID]?.isEmpty ?? true)
    }

    private static let askUserSchema: JSONValue = [
        "type": "object",
        "properties": ["question": ["type": "string", "minLength": 1, "maxLength": 500]],
        "required": ["question"],
        "additionalProperties": false
    ]

    private static let toolOutputReadSchema: JSONValue = [
        "type": "object",
        "properties": [
            "call_id": ["type": "string", "description": "截断或折叠提示中给出的工具 call_id"],
            "offset": ["type": "integer", "description": "起始 UTF-8 字节偏移（默认 0）"],
            "limit": ["type": "integer", "description": "本次读取最大字节数（默认 16384，上限 65536）"]
        ],
        "required": ["call_id"],
        "additionalProperties": false
    ]

    private static let researchSubtaskSchema: JSONValue = [
        "type": "object",
        "properties": [
            "goal": ["type": "string", "description": "本次子调研要查明的具体目标或对比问题"],
            "queries": [
                "type": "array",
                "items": ["type": "string"],
                "description": "建议优先检索的关键词、URL 或子问题列表（可选）"
            ]
        ],
        "required": ["goal"],
        "additionalProperties": false
    ]

    private static func researchEligibleCatalogue(from catalogue: [ToolDefinition]) -> [ToolDefinition] {
        catalogue.filter {
            $0.effect == .read
                && $0.confirmation == .never
                && $0.name != NativeRuntime.researchSubtaskToolName
                && $0.name != NativeRuntime.toolOutputReadToolName
                && $0.name != "ask_user"
        }
    }

    func definitions(_ catalogue: [ToolDefinition], includeBuiltins: Bool = true) -> [JSONValue] {
        var specs: [JSONValue] = catalogue.map { definition in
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
        }
        if includeBuiltins {
            if !catalogue.isEmpty {
                specs.append([
                    "type": "function",
                    "function": [
                        "name": .string(NativeRuntime.toolOutputReadToolName),
                        "description": "分页回读本会话中被截断或折叠的工具原始完整输出（只读零副作用）。",
                        "parameters": Self.toolOutputReadSchema
                    ]
                ])
                if !Self.researchEligibleCatalogue(from: catalogue).isEmpty {
                    specs.append([
                        "type": "function",
                        "function": [
                            "name": .string(NativeRuntime.researchSubtaskToolName),
                            "description": "在独立隔离上下文中执行最多 6 步只读检索调研，汇总高信噪比结论并保留真实 [来源](URL)，海量中间网页原文不污染主会话。",
                            "parameters": Self.researchSubtaskSchema
                        ]
                    ])
                }
            }
            specs.append([
                "type": "function",
                "function": [
                    "name": "ask_user",
                    "description": "仅在先查上下文和可用工具后，仍缺少会实质影响结果的关键信息时提问；不询问可合理默认的细节。结束本轮等待回答。",
                    "parameters": Self.askUserSchema
                ]
            ])
        }
        return specs
    }

    private func schemaForTool(_ name: String, in catalogue: [ToolDefinition]) -> JSONValue? {
        if name == "ask_user" { return Self.askUserSchema }
        if name == NativeRuntime.toolOutputReadToolName { return Self.toolOutputReadSchema }
        if name == NativeRuntime.researchSubtaskToolName { return Self.researchSubtaskSchema }
        return catalogue.first(where: { $0.name == name })?.inputSchema
    }

    private func knownToolNames(in catalogue: [ToolDefinition], includeBuiltins: Bool = true) -> [String] {
        var names = catalogue.map(\.name)
        if includeBuiltins {
            names.append("ask_user")
            if !catalogue.isEmpty {
                names.append(NativeRuntime.toolOutputReadToolName)
                if !Self.researchEligibleCatalogue(from: catalogue).isEmpty {
                    names.append(NativeRuntime.researchSubtaskToolName)
                }
            }
        }
        return names
    }

    /// Resolves an un-activated `mcp_*` tool directly from the enabled MCP directory without
    /// requiring a prior `mcp_search_tools` round-trip.
    private func resolveDeferredMCPTool(_ name: String) async -> ToolDefinition? {
        guard ExternalMCPManager.owns(name) else { return nil }
        if let activator = mcpToolActivator, let activated = await activator(name), activated.agentExposable {
            return activated
        }
        if let known = tools.first(where: { $0.name == name && $0.agentExposable }) {
            return known
        }
        if let refreshed = await toolsProvider?(),
           let found = refreshed.first(where: { $0.name == name && $0.agentExposable }) {
            return found
        }
        return nil
    }

    /// Appends newly activated MCP tools monotonically at the tail of `catalogue` so earlier
    /// tool positions remain frozen (preserving KV prompt prefix caching).
    private func monotonicallyAppendMCPTools(_ incoming: [ToolDefinition], into catalogue: inout [ToolDefinition]) -> Bool {
        var existing = Set(catalogue.map(\.name))
        var appended = false
        for def in incoming where def.agentExposable && ExternalMCPManager.owns(def.name) {
            if existing.insert(def.name).inserted {
                catalogue.append(def)
                appended = true
            }
        }
        return appended
    }

    /// A verified side effect or an unknown outcome must survive a crash between tool calls.
    static func needsDurableCheckpoint(_ result: JSONValue) -> Bool {
        if let readback = result["readback"], readback != .null { return true }
        return result["status"]?.stringValue == "pendingVerification"
    }

    private func readTool(name: String, arguments: JSONValue, taskID: String, callID: String) async throws -> JSONValue {
        try Task.checkCancellation()
        var params = arguments.objectValue ?? [:]
        params.removeValue(forKey: "userRequested")
        return try await callTool([
            "type": "toolCall", "taskID": .string(taskID), "callID": .string(callID),
            "tool": .string(name), "arguments": .object(params), "intent": "aiSuggested"
        ], id: callID)
    }

    private func spillOverflowIfNeeded(
        toolName: String,
        modelCallID: String,
        result: JSONValue,
        sessionID: String,
        sessionFile: String?
    ) {
        guard let sessionFile, !modelCallID.isEmpty else { return }
        // Web tools have their own `NativeWebContext` prose budgeter; spill non-web tools (cli_*, mcp_*, plugin_*, etc.).
        guard !["web_search", "web_read_page", "ask_user",
                NativeRuntime.toolOutputReadToolName,
                NativeRuntime.researchSubtaskToolName].contains(toolName) else {
            return
        }
        let encoded = String(decoding: result.canonicalData(), as: UTF8.self)
        guard encoded.utf8.count > NativeContextCompactor.foldThresholdBytes else { return }
        let rawPayload = result["output"]?["text"]?.stringValue ?? encoded
        _ = try? AgentSessionStorage.writeToolOverflow(
            sessionID: sessionID,
            sessionFile: sessionFile,
            callID: modelCallID,
            content: rawPayload
        )
    }

    private func executeToolOutputRead(
        arguments: JSONValue,
        sessionID: String,
        sessionFile: String?,
        messages: [JSONValue]
    ) -> JSONValue {
        guard let targetID = arguments["call_id"]?.stringValue,
              !targetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ["status": "failed", "error": ["code": "invalidArguments", "message": "缺少必需参数 call_id"]]
        }
        let offset = arguments["offset"]?.clampedInt(in: 0...Int.max) ?? 0
        let limit = arguments["limit"]?.clampedInt(in: 256...AgentSessionStorage.overflowMaxReadLimit)
            ?? AgentSessionStorage.overflowDefaultReadLimit

        if let sessionFile,
           let slice = try? AgentSessionStorage.readToolOverflow(
               sessionID: sessionID,
               sessionFile: sessionFile,
               callID: targetID,
               offset: offset,
               limit: limit
           ) {
            return [
                "status": "completed",
                "output": [
                    "call_id": .string(slice.callID),
                    "offset": .number(Double(slice.offset)),
                    "nextOffset": .number(Double(slice.nextOffset)),
                    "returnedBytes": .number(Double(slice.text.utf8.count)),
                    "totalBytes": .number(Double(slice.totalBytes)),
                    "totalLines": .number(Double(slice.totalLines)),
                    "hasMore": .bool(slice.hasMore),
                    "text": .string(slice.text)
                ]
            ]
        }

        // Fallback to in-memory transcript if the tool result was never spilled to disk.
        if let msg = messages.last(where: { $0["role"] == "tool" && $0["tool_call_id"]?.stringValue == targetID }),
           let content = msg["content"]?.stringValue {
            let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(content.utf8))
            let rawText = decoded?["output"]?["text"]?.stringValue ?? content
            let slice = AgentSessionStorage.sliceUTF8(data: Data(rawText.utf8), callID: targetID, offset: offset, limit: limit)
            return [
                "status": "completed",
                "output": [
                    "call_id": .string(slice.callID),
                    "offset": .number(Double(slice.offset)),
                    "nextOffset": .number(Double(slice.nextOffset)),
                    "returnedBytes": .number(Double(slice.text.utf8.count)),
                    "totalBytes": .number(Double(slice.totalBytes)),
                    "totalLines": .number(Double(slice.totalLines)),
                    "hasMore": .bool(slice.hasMore),
                    "text": .string(slice.text)
                ]
            ]
        }

        return ["status": "failed", "error": ["code": "targetNotFound", "message": "未找到对应 call_id 的工具输出记录"]]
    }

    /// Runs a pollution-isolated read-only research subtask in a separate in-memory message stack.
    /// - Strictly exposes ONLY `.read` tools with `confirmation == .never` (no recursion, no writes).
    /// - Runs at most 6 model steps; step 6 forces `tools: []` to emit a high-signal summary.
    /// - Restores query-parameterized URLs and bubbles up verified source URLs & tool image URLs
    ///   for parent `NativeReplyLinks` / `NativeReplyImages` verification while discarding raw bodies.
    private func runResearchSubtask(
        arguments: JSONValue,
        parentTaskID: String,
        parentOrdinal: Int,
        config: RuntimeLaunchConfig,
        catalogue: [ToolDefinition],
        heartbeat: HeartbeatThrottle
    ) async throws -> JSONValue {
        guard let goal = arguments["goal"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !goal.isEmpty else {
            return ["status": "failed", "error": ["code": "invalidArguments", "message": "research_subtask 缺少有效的 goal 参数"]]
        }
        let queries = arguments["queries"]?.arrayValue?.compactMap(\.stringValue).filter { !$0.isEmpty } ?? []
        let subCatalogue = Self.researchEligibleCatalogue(from: catalogue)
        guard !subCatalogue.isEmpty else {
            return ["status": "failed", "error": ["code": "unavailable", "message": "当前没有可用的只读免确认检索工具可供子调研使用"]]
        }
        let subAvailable = definitions(subCatalogue, includeBuiltins: false)
        let subKnownNames = subCatalogue.map(\.name)
        let subSystem: JSONValue = [
            "role": "system",
            "content": .string("""
                你是一个独立运行的只读调研子代理，最多执行 6 步检索与整理。
                要求：
                1. 只能调用提供的只读检索工具，严禁尝试写操作或递归调研。
                2. 输出高信噪比、结构化的调研证据汇总，过滤网页模板和冗余噪音。
                3. 每一条关键事实必须保留来自工具结果的真实 Markdown 来源链接 [来源](完整URL)（禁止省略查询参数如 xsec_token / __biz）；如有相关真实图片也保留原始图片 URL。
                4. 不要编造未查证的信息，查不到的如实说明。
                """)
        ]
        var userPrompt = "调研目标：\(goal)"
        if !queries.isEmpty {
            userPrompt += "\n建议优先检索：\n" + queries.map { "- \($0)" }.joined(separator: "\n")
        }
        var subMessages: [JSONValue] = [["role": "user", "content": .string(userPrompt)]]
        let maxSteps = 6
        var subCallCounter = 0
        var finalSummary = ""
        var stepsUsed = 0

        for step in 1...maxSteps {
            try Task.checkCancellation()
            stepsUsed = step
            let isFinalStep = (step == maxSteps)
            let projected = NativeContextCompactor.projectForRequest(subMessages)
            var requestMessages = [subSystem] + projected
            if isFinalStep {
                requestMessages.append([
                    "role": "system",
                    "content": "当前已是子调研最后一步（第 6 步），工具已强制关闭。请立即基于以上已获取的全部证据输出高信噪比调研汇总，并保留真实 [来源](完整URL)。"
                ])
            }
            let reply = try await client.complete(
                config: config,
                messages: requestMessages,
                tools: isFinalStep ? [] : subAvailable,
                phase: isFinalStep ? .finalSummary : (step == 1 ? .initial : .continuation),
                allowRecoverableCompletion: true,
                delta: { _ in },
                onActivity: { heartbeat.pulse() }
            )
            if isFinalStep || reply.calls.isEmpty {
                finalSummary = reply.text
                break
            }

            var sanitizedCalls: [JSONValue] = []
            var toolReceipts: [JSONValue] = []
            for call in reply.calls {
                let modelID = call["id"]?.stringValue ?? UUID().uuidString
                let rawName = call["function"]?["name"]?.stringValue ?? ""
                let rawArgs = call["function"]?["arguments"]?.stringValue ?? "{}"
                let normalizedName = NativeToolCallHealer.normalizeToolName(rawName, knownNames: subKnownNames).name

                // Strictly forbid recursion (`research_subtask`) and any non-read / confirmation-gated tool.
                guard let def = subCatalogue.first(where: { $0.name == normalizedName }) else {
                    sanitizedCalls.append([
                        "id": .string(modelID), "type": "function",
                        "function": ["name": .string(normalizedName.isEmpty ? rawName : normalizedName), "arguments": "{}"]
                    ])
                    toolReceipts.append([
                        "role": "tool",
                        "tool_call_id": .string(modelID),
                        "content": "{\"status\":\"failed\",\"error\":{\"message\":\"子任务仅允许调用只读免确认检索工具，禁止递归或写操作\"}}"
                    ])
                    continue
                }

                switch NativeToolCallHealer.heal(name: normalizedName, rawArguments: rawArgs, schema: def.inputSchema, knownNames: subKnownNames) {
                case .success(let healed):
                    sanitizedCalls.append([
                        "id": .string(modelID), "type": "function",
                        "function": ["name": .string(healed.name), "arguments": .string(healed.canonicalJSON)]
                    ])
                    subCallCounter += 1
                    let hostCallID = "\(parentTaskID):sub\(parentOrdinal)_\(subCallCounter)"
                    let result = try await readTool(name: healed.name, arguments: healed.arguments, taskID: parentTaskID, callID: hostCallID)
                    toolReceipts.append([
                        "role": "tool",
                        "tool_call_id": .string(modelID),
                        "content": .string(String(decoding: result.canonicalData(), as: UTF8.self))
                    ])
                case .failure(let validationError):
                    sanitizedCalls.append([
                        "id": .string(modelID), "type": "function",
                        "function": ["name": .string(normalizedName), "arguments": "{}"]
                    ])
                    let errPayload: JSONValue = ["status": "failed", "error": ["code": "invalidArguments", "message": .string(validationError.description)]]
                    toolReceipts.append([
                        "role": "tool",
                        "tool_call_id": .string(modelID),
                        "content": .string(String(decoding: errPayload.canonicalData(), as: UTF8.self))
                    ])
                }
            }
            subMessages.append(["role": "assistant", "content": "", "tool_calls": .array(sanitizedCalls)])
            subMessages.append(contentsOf: toolReceipts)
        }

        // Restore full query parameters against the subtask's own tool outputs BEFORE freeing `subMessages`.
        let restoredSummary = NativeReplyLinks.restoringQueryParameters(
            in: finalSummary.trimmingCharacters(in: .whitespacesAndNewlines),
            messages: subMessages,
            userText: userPrompt
        )
        let verifiedURLs = Self.collectSubtaskSourceURLs(from: subMessages)
        let verifiedImages = Array(NativeReplyImages.toolImageURLs(messages: subMessages)).map(\.absoluteString).sorted()

        return [
            "status": "completed",
            "output": [
                "goal": .string(goal),
                "stepsUsed": .number(Double(stepsUsed)),
                "text": .string(restoredSummary.isEmpty ? "子调研未能取得有效结论。" : restoredSummary),
                "results": .array(verifiedURLs.map { ["url": .string($0)] }),
                "images": .array(verifiedImages.map { ["url": .string($0)] })
            ]
        ]
    }

    private static func collectSubtaskSourceURLs(from messages: [JSONValue]) -> [String] {
        var urls: [String] = []
        var seen = Set<String>()
        func add(_ raw: String?) {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty else { return }
            if seen.insert(url.absoluteString).inserted, urls.count < 40 {
                urls.append(url.absoluteString)
            }
        }
        for message in messages where message["role"] == "tool" {
            guard let raw = message["content"]?.stringValue,
                  let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)),
                  decoded["status"] == "completed",
                  let output = decoded["output"] else { continue }
            add(output["url"]?.stringValue)
            add(output["finalURL"]?.stringValue)
            add(output["finalUrl"]?.stringValue)
            for row in output["results"]?.arrayValue ?? [] {
                add(row["url"]?.stringValue)
            }
        }
        return urls
    }

    private func emitMetric(
        taskID: String,
        sessionID: String,
        stepIndex: Int,
        phase: AgentStepPhase,
        startedAt: ContinuousClock.Instant,
        completion: NativeCompletion?,
        cumulativePrompt: inout Int,
        cumulativeCached: inout Int,
        cumulativeOutput: inout Int,
        status: String
    ) async {
        guard let handler = stepMetricHandler else { return }
        let elapsed = startedAt.duration(to: .now)
        let durationMs = max(0, Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
        let promptTok = completion?.promptTokens
        let cachedTok = completion?.cacheUsage?.hit
        let outputTok = completion?.outputTokens
        cumulativePrompt += promptTok ?? 0
        cumulativeCached += cachedTok ?? 0
        cumulativeOutput += outputTok ?? 0
        let toolNames = (completion?.calls ?? []).compactMap { $0["function"]?["name"]?.stringValue }
        let metric = AgentStepMetric(
            taskID: taskID,
            sessionID: sessionID,
            stepIndex: stepIndex,
            phase: phase,
            durationMs: durationMs,
            rawFinishReason: completion?.rawFinishReason,
            promptTokens: promptTok,
            cachedTokens: cachedTok,
            outputTokens: outputTok,
            cumulativePromptTokens: cumulativePrompt,
            cumulativeCachedTokens: cumulativeCached,
            cumulativeOutputTokens: cumulativeOutput,
            toolNames: toolNames,
            status: status
        )
        await handler(metric)
    }

    private func performCompaction(
        taskID: String,
        sessionID: String,
        messages: [JSONValue],
        plan: NativeContextCompactor.SplitPlan,
        config: RuntimeLaunchConfig,
        compactionSystem: JSONValue,
        stepIndex: inout Int,
        cumulativePrompt: inout Int,
        cumulativeCached: inout Int,
        cumulativeOutput: inout Int
    ) async throws -> ([JSONValue], String) {
        state(taskID, .compacting)
        let old: [JSONValue]
        switch plan {
        case .multiTurn(let boundary):
            old = Array(messages[..<boundary])
        case .singleTurn(let splitIndex):
            old = Array(messages[..<splitIndex])
        }
        let ledger = CompactionFactGuard.extract(from: old)
        let prepared = NativeContextCompactor.prepareCompactionInput(old)
        let summaryPrompt = NativeContextCompactor.summaryPrompt(with: ledger)
        stepIndex += 1
        let startedAt = ContinuousClock.now
        let summary = try await client.complete(
            config: config,
            messages: [compactionSystem] + (try await storage.materialize(prepared)) + [summaryPrompt],
            tools: [],
            phase: .compaction,
            delta: { _ in }
        )
        await emitMetric(
            taskID: taskID, sessionID: sessionID, stepIndex: stepIndex, phase: .compaction,
            startedAt: startedAt, completion: summary,
            cumulativePrompt: &cumulativePrompt, cumulativeCached: &cumulativeCached,
            cumulativeOutput: &cumulativeOutput, status: "completed"
        )
        guard !summary.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NativeModelError.failure(.compactionFailed)
        }
        let guardedSummary = CompactionFactGuard.reconcile(summaryText: summary.text, ledger: ledger)
        let compacted = NativeContextCompactor.applySummary(guardedSummary, to: messages, plan: plan)
        // Rebuild warm persistent CLI sessions cleanly when compaction alters history.
        codex.forget([sessionID])
        claude.forget([sessionID])
        let savedFile = try await storage.save(sessionID: sessionID, messages: compacted)
        state(taskID, .running, file: savedFile)
        return (compacted, savedFile)
    }

    private func steerCancellationReceipt() -> String {
        let receipt: JSONValue = [
            "status": "cancelled",
            "steered": true,
            "message": "用户刚发来新的实时转向指令，已跳过此旧工具调用；请停止旧计划，优先按下方最新用户指令行动。"
        ]
        return String(decoding: receipt.canonicalData(), as: UTF8.self)
    }

    private func budgetCancellationReceipt() -> String {
        let receipt: JSONValue = [
            "status": "cancelled",
            "message": "已达到本轮工具调用步数上限，已跳过此调用并即将转入阶段结论总结。"
        ]
        return String(decoding: receipt.canonicalData(), as: UTF8.self)
    }

    private func appendSteeredRequests(
        _ steers: [AgentRequest],
        to messages: inout [JSONValue],
        combinedUserText: inout String,
        sessionID: String
    ) async throws -> String {
        for steered in steers {
            messages.append(["role": "user", "content": try await storage.input(steered)])
            combinedUserText += "\n" + steered.text
        }
        return try await storage.save(sessionID: sessionID, messages: messages, checkpoint: true)
    }

    func run(_ request: AgentRequest, legacy: String?, config: RuntimeLaunchConfig, catalogue: [ToolDefinition], guidance: [String], promptConfig: AgentPromptConfiguration, limit: Int) async {
        let id = request.taskID
        var messages: [JSONValue] = []
        var file: String?
        var ownsSessionFile = false
        var persistentCodex = config.localProvider == .codex
        var continuingCodex = false
        let persistentClaude = config.localProvider == .claude
        var continuingClaude = false
        defer {
            if persistentCodex { codex.cancel(id) }
            if persistentClaude { claude.cancel(id) }
        }
        do {
            let reads = Set(catalogue.filter { $0.effect == .read }.map(\.name))
            messages = try await storage.load(sessionID: request.sessionID, legacyPath: legacy, readTools: reads)
            let wasFreshSession = messages.isEmpty
            try Task.checkCancellation()
            messages.append(["role": "user", "content": try await storage.input(request)])
            file = try await storage.save(sessionID: request.sessionID, messages: messages)
            if wasFreshSession, let file {
                AgentSessionStorage.cleanupToolOverflows(sessionID: request.sessionID, sessionFile: file)
            }
            ownsSessionFile = true
            state(id, .running, file: file)
            let capabilities = NativePromptCapabilities.from(catalogue: catalogue)
            let system: JSONValue = ["role": "system", "content": .string(NativeAgentPrompt.system(promptConfig: promptConfig, guidance: guidance, capabilities: capabilities))]
            let compactionSystem: JSONValue = ["role": "system", "content": .string(NativeAgentPrompt.compactionSystemPrompt)]
            var catalogue = catalogue
            var available = definitions(catalogue)
            let isMidRunFollowUp = request.context.contains { $0.sourceID == "mid-run-followup" }
            var combinedUserText = request.text
            var phase = ModelRequestPhase.initial
            var count = 0
            var stepIndex = 0
            var cumulativePromptTokens = 0
            var cumulativeCachedTokens = 0
            var cumulativeOutputTokens = 0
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
            var toolValidationFailures = 0
            var streamLoopRetries = 0
            var transientStreamLoopHint: String?
            var repeatGuard = RepeatCallGuard()
            var forceFinalSummary: ConvergenceReason?
            var didLengthConvergence = false
            let eventsContinuation = events
            let heartbeatFrame = try? checkedFrame(["type": "heartbeat", "taskID": .string(id)])
            let heartbeat = HeartbeatThrottle {
                if let heartbeatFrame {
                    eventsContinuation.yield(heartbeatFrame)
                }
            }

            func resetStateAfterSteer() {
                if continuingCodex {
                    codex.cancel(id)
                    continuingCodex = false
                }
                if continuingClaude {
                    claude.cancel(id)
                    continuingClaude = false
                }
                illustrationsFinished = false
                illustrationFallbackUsed = false
                illustrationFallbackPending = false
                illustrationFallbackSearchUsed = false
                illustrationFallbackSearchBlocked = false
                imageCorrection = nil
                calendarFormCorrection = nil
                transientStreamLoopHint = nil
                forceFinalSummary = nil
                didLengthConvergence = false
                repeatGuard.reset()
                count = 0
            }

            while true {
                try Task.checkCancellation()

                // Checkpoint 1 (top of main loop): fold any live steering request before starting the next model step.
                let topSteers = drainPendingSteers(for: id)
                if !topSteers.isEmpty {
                    file = try await appendSteeredRequests(
                        topSteers,
                        to: &messages,
                        combinedUserText: &combinedUserText,
                        sessionID: request.sessionID
                    )
                    resetStateAfterSteer()
                }

                // Proactive compaction: honors adaptive `(baseURL, model)` thresholds with byte-budget fallback.
                if !continuingCodex && !continuingClaude,
                   NativeContextCompactor.shouldCompact(
                       messages: messages,
                       lastPromptTokens: lastPromptTokens,
                       baseURL: config.baseURL,
                       model: config.model,
                       customLookup: watermarkLookup
                   ),
                   let plan = NativeContextCompactor.splitPlan(for: messages) {
                    (messages, file) = try await performCompaction(
                        taskID: id,
                        sessionID: request.sessionID,
                        messages: messages,
                        plan: plan,
                        config: config,
                        compactionSystem: compactionSystem,
                        stepIndex: &stepIndex,
                        cumulativePrompt: &cumulativePromptTokens,
                        cumulativeCached: &cumulativeCachedTokens,
                        cumulativeOutput: &cumulativeOutputTokens
                    )
                    lastPromptTokens = nil
                    aggressiveToolFold = false
                }

                let isInitialRound = (phase == .initial)
                let requestTools: [JSONValue] = forceFinalSummary != nil ? [] : available
                let requestPhase: ModelRequestPhase = forceFinalSummary != nil ? .finalSummary : phase
                let preview = OSAllocatedUnfairLock(initialState: (text: "", held: false))
                let response: NativeCompletion
                var reactiveCompacted = false

                while true {
                    stepIndex += 1
                    let stepStarted = ContinuousClock.now
                    if continuingCodex && forceFinalSummary == nil {
                        let completed = try await codex.complete(task: id, session: request.sessionID, config: config,
                            messages: Array(messages.suffix(1)), tools: requestTools, continuing: true,
                            onActivity: { heartbeat.pulse() })
                        continuingCodex = !completed.calls.isEmpty
                        await emitMetric(
                            taskID: id, sessionID: request.sessionID, stepIndex: stepIndex, phase: requestPhase.stepPhase,
                            startedAt: stepStarted, completion: completed,
                            cumulativePrompt: &cumulativePromptTokens, cumulativeCached: &cumulativeCachedTokens,
                            cumulativeOutput: &cumulativeOutputTokens,
                            status: completed.calls.isEmpty ? "completed" : "tool_calls"
                        )
                        response = completed
                        break
                    }
                    if continuingClaude && forceFinalSummary == nil {
                        let completed = try await claude.complete(
                            task: id,
                            session: request.sessionID,
                            config: config,
                            messages: Array(messages.suffix(1)),
                            tools: requestTools,
                            continuing: true,
                            delta: { _ in },
                            onActivity: { heartbeat.pulse() }
                        )
                        continuingClaude = !completed.calls.isEmpty
                        await emitMetric(
                            taskID: id, sessionID: request.sessionID, stepIndex: stepIndex, phase: requestPhase.stepPhase,
                            startedAt: stepStarted, completion: completed,
                            cumulativePrompt: &cumulativePromptTokens, cumulativeCached: &cumulativeCachedTokens,
                            cumulativeOutput: &cumulativeOutputTokens,
                            status: completed.calls.isEmpty ? "completed" : "tool_calls"
                        )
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
                    if let hint = transientStreamLoopHint {
                        completionMessages.append(["role": "system", "content": .string(hint)])
                        transientStreamLoopHint = nil
                    }
                    if let reason = forceFinalSummary {
                        completionMessages.append(["role": "system", "content": .string(reason.systemGuidance)])
                    }

                    do {
                        if persistentCodex {
                            do {
                                let completed = try await codex.complete(task: id, session: request.sessionID,
                                    config: config, messages: completionMessages, tools: requestTools,
                                    onActivity: { heartbeat.pulse() })
                                continuingCodex = !completed.calls.isEmpty
                                await emitMetric(
                                    taskID: id, sessionID: request.sessionID, stepIndex: stepIndex, phase: requestPhase.stepPhase,
                                    startedAt: stepStarted, completion: completed,
                                    cumulativePrompt: &cumulativePromptTokens, cumulativeCached: &cumulativeCachedTokens,
                                    cumulativeOutput: &cumulativeOutputTokens,
                                    status: completed.calls.isEmpty ? "completed" : "tool_calls"
                                )
                                response = completed
                                break
                            } catch CodexChat.Compatibility.legacy where count == 0 {
                                persistentCodex = false
                            }
                        }
                        if persistentClaude {
                            let completed = try await claude.complete(
                                task: id,
                                session: request.sessionID,
                                config: config,
                                messages: completionMessages,
                                tools: requestTools,
                                delta: { [self, toolFree = catalogue.isEmpty && forceFinalSummary == nil] part in
                                    guard toolFree, !part.isEmpty, !Task.isCancelled else { return }
                                    preview.withLock { state in
                                        guard !state.held else { return }
                                        let prefix = String(part.prefix { $0 != "[" && $0 != "!" })
                                        state.held = prefix != part
                                        guard !prefix.isEmpty, let frame = try? checkedFrame([
                                            "type": "textDelta", "taskID": .string(id), "text": .string(prefix)
                                        ]) else { return }
                                        state.text += prefix
                                        eventsContinuation.yield(frame)
                                    }
                                },
                                onActivity: { heartbeat.pulse() }
                            )
                            continuingClaude = !completed.calls.isEmpty
                            await emitMetric(
                                taskID: id, sessionID: request.sessionID, stepIndex: stepIndex, phase: requestPhase.stepPhase,
                                startedAt: stepStarted, completion: completed,
                                cumulativePrompt: &cumulativePromptTokens, cumulativeCached: &cumulativeCachedTokens,
                                cumulativeOutput: &cumulativeOutputTokens,
                                status: completed.calls.isEmpty ? "completed" : "tool_calls"
                            )
                            response = completed
                            break
                        }

                        let completed = try await client.complete(
                            config: config,
                            messages: completionMessages,
                            tools: requestTools,
                            phase: requestPhase,
                            allowRecoverableCompletion: true,
                            delta: { [self, toolFree = catalogue.isEmpty && forceFinalSummary == nil] part in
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
                            onActivity: { heartbeat.pulse() }
                        )
                        lastPromptTokens = completed.promptTokens
                        await emitMetric(
                            taskID: id, sessionID: request.sessionID, stepIndex: stepIndex, phase: requestPhase.stepPhase,
                            startedAt: stepStarted, completion: completed,
                            cumulativePrompt: &cumulativePromptTokens, cumulativeCached: &cumulativeCachedTokens,
                            cumulativeOutput: &cumulativeOutputTokens,
                            status: completed.loopAborted != nil ? "loop_aborted" : (completed.calls.isEmpty ? "completed" : "tool_calls")
                        )
                        response = completed
                        break
                    } catch let modelError as NativeModelError where modelError.failureReasonCategory == .contextTooLong {
                        // Record adaptive watermark rejection (`rejectedTokens * 0.85`) for `(baseURL, model)`.
                        let rejectedEstimate = lastPromptTokens
                            ?? max(NativeContextCompactor.minimumAdaptiveTokenThreshold, NativeContextCompactor.serializedBytes(completionMessages) / 3)
                        NativeContextCompactor.recordContextRejection(
                            baseURL: config.baseURL,
                            model: config.model,
                            rejectedTokens: rejectedEstimate,
                            onPersist: onWatermarkAdjustment
                        )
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
                                compactionSystem: compactionSystem,
                                stepIndex: &stepIndex,
                                cumulativePrompt: &cumulativePromptTokens,
                                cumulativeCached: &cumulativeCachedTokens,
                                cumulativeOutput: &cumulativeOutputTokens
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

                // Streaming infinite-loop circuit breaker recovery.
                if response.loopAborted != nil {
                    if streamLoopRetries < 1 && forceFinalSummary == nil {
                        streamLoopRetries += 1
                        transientStreamLoopHint = "上一轮流式输出在推理或工具参数阶段陷入周期复读，已被自动中止。请勿重复输出相同片段；用精简参数重试必要调用，或直接总结已掌握的结果回复用户。"
                        continue
                    } else if forceFinalSummary == nil {
                        forceFinalSummary = .streamLoopAbort
                        continue
                    }
                }

                // Checkpoint 2: check `pendingSteers[id]` immediately after `complete(...)` returns,
                // BEFORE executing any `response.calls` or finalizing a reply!
                let postCompleteSteers = drainPendingSteers(for: id)
                if !postCompleteSteers.isEmpty {
                    if !response.calls.isEmpty {
                        var recorded = response
                        recorded.text = ""
                        messages.append(recorded.message)
                        let receiptText = steerCancellationReceipt()
                        for skippedCall in response.calls {
                            messages.append([
                                "role": "tool",
                                "tool_call_id": skippedCall["id"] ?? "",
                                "content": .string(receiptText)
                            ])
                        }
                    } else {
                        let published = preview.withLock { $0.text }
                        if !published.isEmpty {
                            messages.append(NativeCompletion(text: published).message)
                        }
                    }
                    file = try await appendSteeredRequests(
                        postCompleteSteers,
                        to: &messages,
                        combinedUserText: &combinedUserText,
                        sessionID: request.sessionID
                    )
                    resetStateAfterSteer()
                    continue
                }

                if response.calls.isEmpty {
                    // Pure text hit `finish == "length"` -> run one bounded `tools: []` convergence pass
                    // instead of failing empty-handed!
                    if response.rawFinishReason == "length", !didLengthConvergence, forceFinalSummary == nil {
                        didLengthConvergence = true
                        let published = preview.withLock { $0.text }
                        let partialText = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let convergenceStarted = ContinuousClock.now
                        stepIndex += 1
                        let projected = NativeContextCompactor.projectForRequest(messages, aggressiveFold: aggressiveToolFold)
                        var convergenceMessages = [system] + (try await storage.materialize(projected))
                        if !partialText.isEmpty {
                            convergenceMessages.append(["role": "assistant", "content": .string(partialText)])
                        }
                        if published.isEmpty {
                            convergenceMessages.append(["role": "system", "content": .string(ConvergenceReason.outputLengthLimit.systemGuidance)])
                        } else {
                            convergenceMessages.append(["role": "system", "content": "你的回复因达到长度上限被截断，前半部分已经展示给用户。请紧接上面的内容简洁收尾，补完剩余核心结论，不要重复已输出部分。"])
                        }
                        let converged = try? await client.complete(
                            config: config,
                            messages: convergenceMessages,
                            tools: [],
                            phase: .finalSummary,
                            allowRecoverableCompletion: true,
                            delta: { _ in },
                            onActivity: { heartbeat.pulse() }
                        )
                        await emitMetric(
                            taskID: id, sessionID: request.sessionID, stepIndex: stepIndex, phase: .finalSummary,
                            startedAt: convergenceStarted, completion: converged,
                            cumulativePrompt: &cumulativePromptTokens, cumulativeCached: &cumulativeCachedTokens,
                            cumulativeOutput: &cumulativeOutputTokens,
                            status: converged == nil ? "failed" : "completed"
                        )
                        let convergedText = converged?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let mergedText: String
                        if !published.isEmpty {
                            mergedText = convergedText.isEmpty ? response.text : (response.text + "\n" + convergedText)
                        } else if !convergedText.isEmpty {
                            mergedText = convergedText
                        } else if !partialText.isEmpty {
                            mergedText = partialText
                        } else {
                            throw NativeModelError.failure(.outputLengthLimit)
                        }
                        let cleaned = NativeReplyLinks.restoringQueryParameters(
                            in: mergedText,
                            messages: messages,
                            userText: combinedUserText
                        )
                        let remaining = cleaned.hasPrefix(published) ? String(cleaned.dropFirst(published.count)) : ""
                        let deltaFrame = try checkedFrame(["type": "textDelta", "taskID": .string(id), "text": .string(remaining)])
                        let messageFrame = try checkedFrame(["type": "message", "taskID": .string(id), "text": .string(cleaned)])
                        messages.append(NativeCompletion(text: cleaned).message)
                        file = try await storage.save(sessionID: request.sessionID, messages: messages)
                        if !remaining.isEmpty { events.yield(deltaFrame) }
                        events.yield(messageFrame)
                        state(id, .completed, file: file); return
                    }

                    let images = Set(NativeReplyImages.images(in: response.text).map(\.url))
                    let allowed = NativeReplyImages.allowedURLs(messages: messages, userText: combinedUserText)
                    let invented = images.subtracting(allowed)
                    if !invented.isEmpty, imageCorrection == nil, forceFinalSummary == nil,
                       catalogue.contains(where: { $0.name == "web_read_page" }), count < limit {
                        imageCorrection = "上一份草稿使用了没有工具来源的图片链接，已被拦截且没有展示。只能原样使用工具 images 中的 url 或用户提供的直链，不得改写域名、尺寸、文件名或拼接 Wikimedia 路径。重新回答原问题，勿提及内部校验；没有真实候选就只回答文字。"
                        if allowed.isEmpty, !webCoolingDown, !illustrationsFinished {
                            imageCorrection! += "先用 web_read_page 从准确页面获取真实候选，需要时使用 web_search。"
                        } else {
                            imageCorrection! += "本轮不再联网，只从以下已有候选中选择相关图片（必须逐字复制 URL）：\n" + allowed.map(\.absoluteString).sorted().joined(separator: "\n")
                        }
                        phase = .correction
                        continue
                    }
                    let sourced = images.intersection(allowed)
                    let loaded = sourced.isEmpty ? Set<URL>() : try await imageValidator(Array(sourced))
                    try Task.checkCancellation()
                    let cleanedImages = NativeReplyImages.removing(images.subtracting(loaded), from: response.text)
                    let text = NativeReplyLinks.restoringQueryParameters(
                        in: cleanedImages,
                        messages: messages,
                        userText: combinedUserText
                    )
                    if forceFinalSummary == nil,
                       catalogue.contains(where: { $0.name == "calendar_list_calendars" }),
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
                            phase = .correction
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

                // Pre-heal tool names & arguments deterministically before recording the assistant message,
                // while resolving any deferred `mcp_*` direct calls monotonically into `catalogue`.
                enum PreparedCall {
                    case ready(modelID: String, name: String, arguments: JSONValue, canonicalJSON: String)
                    case validationFailed(modelID: String, name: String, reason: String)
                }

                var preparedCalls: [PreparedCall] = []
                var sanitizedToolCalls: [JSONValue] = []
                var catalogueExpanded = false

                for call in response.calls {
                    let modelID = call["id"]?.stringValue ?? UUID().uuidString
                    let rawName = call["function"]?["name"]?.stringValue ?? ""
                    let rawArgs = call["function"]?["arguments"]?.stringValue ?? "{}"
                    let known = knownToolNames(in: catalogue)
                    let (normalizedName, _) = NativeToolCallHealer.normalizeToolName(rawName, knownNames: known)

                    // Direct-call activation for deferred `mcp_*` tools: append monotonically to `catalogue`!
                    if ExternalMCPManager.owns(normalizedName),
                       !catalogue.contains(where: { $0.name == normalizedName }),
                       let resolved = await resolveDeferredMCPTool(normalizedName) {
                        if monotonicallyAppendMCPTools([resolved], into: &catalogue) {
                            catalogueExpanded = true
                        }
                    }

                    let schema = schemaForTool(normalizedName, in: catalogue)
                    switch NativeToolCallHealer.heal(
                        name: normalizedName,
                        rawArguments: rawArgs,
                        schema: schema,
                        knownNames: knownToolNames(in: catalogue)
                    ) {
                    case .success(let healed):
                        preparedCalls.append(.ready(modelID: modelID, name: healed.name, arguments: healed.arguments, canonicalJSON: healed.canonicalJSON))
                        sanitizedToolCalls.append([
                            "id": .string(modelID),
                            "type": "function",
                            "function": ["name": .string(healed.name), "arguments": .string(healed.canonicalJSON)]
                        ])
                    case .failure(let validationError):
                        toolValidationFailures += 1
                        if toolValidationFailures > 2 {
                            throw NativeModelError.failure(.invalidToolCall)
                        }
                        let safeArgsJSON: String
                        if let validJSON = try? JSONDecoder().decode(JSONValue.self, from: Data(rawArgs.utf8)),
                           validJSON.objectValue != nil {
                            safeArgsJSON = rawArgs
                        } else {
                            let placeholder: JSONValue = ["_malformedArguments": .string(String(rawArgs.prefix(500)))]
                            safeArgsJSON = String(decoding: placeholder.canonicalData(), as: UTF8.self)
                        }
                        preparedCalls.append(.validationFailed(modelID: modelID, name: normalizedName.isEmpty ? rawName : normalizedName, reason: validationError.description))
                        sanitizedToolCalls.append([
                            "id": .string(modelID),
                            "type": "function",
                            "function": ["name": .string(normalizedName.isEmpty ? rawName : normalizedName), "arguments": .string(safeArgsJSON)]
                        ])
                    }
                }

                if catalogueExpanded {
                    let updated = definitions(catalogue)
                    if continuingCodex && updated != available {
                        codex.cancel(id)
                        continuingCodex = false
                    }
                    if continuingClaude && updated != available {
                        claude.cancel(id)
                        continuingClaude = false
                    }
                    available = updated
                }

                let narration = AgentMessageSplit.strippingMarkers(
                    NativeReplyImages.removing(Set(NativeReplyImages.images(in: response.text).map(\.url)), from: response.text)
                )
                let emitNarration = NativeRuntime.shouldEmitPreToolNarration(
                    narration: narration,
                    calls: sanitizedToolCalls,
                    catalogue: catalogue,
                    isMidRunFollowUp: isMidRunFollowUp,
                    isInitialRound: isInitialRound,
                    alreadyEmitted: emittedPreToolNarration
                )
                var recordedResponse = response
                recordedResponse.calls = sanitizedToolCalls
                recordedResponse.text = emitNarration ? narration : ""
                messages.append(recordedResponse.message)
                file = try await storage.save(sessionID: request.sessionID, messages: messages, checkpoint: true)
                if emitNarration {
                    emittedPreToolNarration = true
                    events.yield(try checkedFrame(["type": "textDelta", "taskID": .string(id), "text": .string(narration)]))
                }

                let finalImageBatch = preparedCalls.allSatisfy { prepared in
                    guard case .ready(_, let name, let args, _) = prepared else { return false }
                    return name == "web_read_page" && args["imagesOnly"] == true
                }
                let roundCalledWebSearch = preparedCalls.contains {
                    if case .ready(_, let name, _, _) = $0 { return name == "web_search" }
                    return false
                }
                let roundCalledWebRead = preparedCalls.contains {
                    if case .ready(_, let name, _, _) = $0 { return name == "web_read_page" }
                    return false
                }

                var index = 0
                var interruptedBySteer = false
                var trippedConvergence: ConvergenceReason?

                callLoop: while index < preparedCalls.count {
                    // Check if we hit `maxToolRounds` (`limit`) before dispatching more tool calls.
                    if count >= limit {
                        let receipt = budgetCancellationReceipt()
                        for remainingCall in sanitizedToolCalls.dropFirst(index) {
                            messages.append(["role": "tool", "tool_call_id": remainingCall["id"] ?? "", "content": .string(receipt)])
                        }
                        trippedConvergence = .toolRoundLimit
                        break callLoop
                    }

                    // Adjacent, independent public-web reads may overlap (bounded by remaining `limit - count`).
                    let remainingBudget = max(0, limit - count)
                    let batch = Array(preparedCalls[index...].prefix(remainingBudget).prefix { item in
                        guard case .ready(_, let name, _, _) = item else { return false }
                        return !webCoolingDown && !illustrationsFinished
                            && !(illustrationFallbackSearchUsed && name == "web_search")
                            && ["web_search", "web_read_page"].contains(name)
                            && catalogue.contains {
                                $0.name == name && $0.source == .web && $0.effect == .read && $0.confirmation == .never
                            }
                    })
                    if batch.count > 1 {
                        try Task.checkCancellation()
                        let firstOrdinal = count + 1
                        count += batch.count
                        let batchInputs: [(modelID: String, name: String, arguments: JSONValue)] = batch.compactMap {
                            guard case .ready(let mid, let n, let a, _) = $0 else { return nil }
                            return (mid, n, a)
                        }
                        let results = try await withThrowingTaskGroup(of: (Int, JSONValue).self) { group in
                            for (offset, item) in batchInputs.prefix(3).enumerated() {
                                let cid = id + ":" + String(firstOrdinal + offset)
                                group.addTask { (offset, try await self.readTool(name: item.name, arguments: item.arguments, taskID: id, callID: cid)) }
                            }
                            var next = min(3, batchInputs.count)
                            var results: [(Int, JSONValue)] = []
                            for try await result in group {
                                results.append(result)
                                if next < batchInputs.count {
                                    let offset = next, item = batchInputs[next]
                                    next += 1
                                    let cid = id + ":" + String(firstOrdinal + offset)
                                    group.addTask { (offset, try await self.readTool(name: item.name, arguments: item.arguments, taskID: id, callID: cid)) }
                                }
                            }
                            return results.sorted { $0.0 < $1.0 }
                        }
                        for (offset, result) in results {
                            let item = batchInputs[offset]
                            webCoolingDown = webCoolingDown || NativeWebContext.allSourcesCoolingDown(result)
                            messages.append(["role": "tool", "tool_call_id": .string(item.modelID),
                                "content": .string(String(decoding: result.canonicalData(), as: UTF8.self))])
                            if repeatGuard.record(tool: item.name, arguments: item.arguments, result: result) {
                                trippedConvergence = .repeatedToolCall
                            }
                        }
                        index += batch.count
                        if trippedConvergence != nil {
                            let receipt = budgetCancellationReceipt()
                            for remainingCall in sanitizedToolCalls.dropFirst(index) {
                                messages.append(["role": "tool", "tool_call_id": remainingCall["id"] ?? "", "content": .string(receipt)])
                            }
                            break
                        }
                        if index < preparedCalls.count && hasPendingSteers(for: id) {
                            let receipt = steerCancellationReceipt()
                            for remainingCall in sanitizedToolCalls.dropFirst(index) {
                                messages.append(["role": "tool", "tool_call_id": remainingCall["id"] ?? "", "content": .string(receipt)])
                            }
                            interruptedBySteer = true
                            break
                        }
                        continue
                    }

                    try Task.checkCancellation()
                    let item = preparedCalls[index]
                    switch item {
                    case .validationFailed(let modelID, _, let reason):
                        let remainingTries = max(0, 2 - toolValidationFailures)
                        let errPayload: JSONValue = [
                            "status": "failed",
                            "error": [
                                "code": "invalidArguments",
                                "message": .string("工具参数校验失败：\(reason)。请对照工具 schema 修正参数后重试（剩余自纠次数：\(remainingTries)）。")
                            ]
                        ]
                        messages.append([
                            "role": "tool",
                            "tool_call_id": .string(modelID),
                            "content": .string(String(decoding: errPayload.canonicalData(), as: UTF8.self))
                        ])
                        index += 1
                        continue

                    case .ready(let modelID, let name, let arguments, _):
                        count += 1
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
                        } else if name == NativeRuntime.toolOutputReadToolName {
                            result = executeToolOutputRead(arguments: arguments, sessionID: request.sessionID, sessionFile: file, messages: messages)
                        } else if name == NativeRuntime.researchSubtaskToolName {
                            result = try await runResearchSubtask(
                                arguments: arguments,
                                parentTaskID: id,
                                parentOrdinal: count,
                                config: config,
                                catalogue: catalogue,
                                heartbeat: heartbeat
                            )
                        } else if let definition {
                            let callID = id + ":" + String(count)
                            var params = arguments.objectValue ?? [:]
                            let explicit = definition.effect == .write && (definition.confirmation == .never || params.removeValue(forKey: "userRequested") == true)
                            params.removeValue(forKey: "userRequested")
                            result = try await callTool([
                                "type": "toolCall", "taskID": .string(id), "callID": .string(callID),
                                "tool": .string(name), "arguments": .object(params),
                                "intent": .string(explicit ? "explicitRequest" : "aiSuggested")
                            ], id: callID)
                            if name == ExternalMCPManager.searchToolName, result["status"] == "completed", let toolsProvider {
                                // Monotonically append newly discovered MCP tools at the tail to keep prefix order stable.
                                let refreshed = await toolsProvider()
                                if monotonicallyAppendMCPTools(refreshed, into: &catalogue) {
                                    let updated = definitions(catalogue)
                                    if continuingCodex && updated != available {
                                        codex.cancel(id)
                                        continuingCodex = false
                                    }
                                    if continuingClaude && updated != available {
                                        claude.cancel(id)
                                        continuingClaude = false
                                    }
                                    available = updated
                                }
                            }
                        } else {
                            result = ["status": "failed", "error": ["message": "工具未启用或不存在"]]
                        }

                        if ["web_search", "web_read_page"].contains(name) {
                            webCoolingDown = webCoolingDown || NativeWebContext.allSourcesCoolingDown(result)
                        }
                        if name == "calendar_list_calendars" {
                            calendarListState = NativeCalendarFormGuard.calendarListState(from: result)
                            calendarFormCorrection = nil
                        }

                        // Spill large non-web tool outputs to `0600` overflow files for `tool_output_read`.
                        spillOverflowIfNeeded(
                            toolName: name,
                            modelCallID: modelID,
                            result: result,
                            sessionID: request.sessionID,
                            sessionFile: file
                        )

                        messages.append([
                            "role": "tool",
                            "tool_call_id": .string(modelID),
                            "content": .string(String(decoding: result.canonicalData(), as: UTF8.self))
                        ])
                        if definition?.effect == .write || Self.needsDurableCheckpoint(result) {
                            file = try await storage.save(sessionID: request.sessionID, messages: messages, checkpoint: true)
                        }
                        if let question {
                            for skipped in sanitizedToolCalls.dropFirst(index + 1) {
                                messages.append(["role": "tool", "tool_call_id": skipped["id"] ?? "", "content": "{\"status\":\"cancelled\",\"message\":\"等待用户补充，未执行\"}"])
                            }
                            file = try await storage.save(sessionID: request.sessionID, messages: messages)
                            send(["type": "clarification", "taskID": .string(id), "question": .string(question)])
                            state(id, .awaitingInput, file: file); return
                        }
                        if repeatGuard.record(tool: name, arguments: arguments, result: result) {
                            let receipt = budgetCancellationReceipt()
                            for remainingCall in sanitizedToolCalls.dropFirst(index + 1) {
                                messages.append(["role": "tool", "tool_call_id": remainingCall["id"] ?? "", "content": .string(receipt)])
                            }
                            trippedConvergence = .repeatedToolCall
                            break callLoop
                        }
                        index += 1
                        if index < preparedCalls.count && hasPendingSteers(for: id) {
                            let receipt = steerCancellationReceipt()
                            for remainingCall in sanitizedToolCalls.dropFirst(index) {
                                messages.append(["role": "tool", "tool_call_id": remainingCall["id"] ?? "", "content": .string(receipt)])
                            }
                            interruptedBySteer = true
                            break callLoop
                        }
                    }
                }

                // Persist read results once at the round boundary.
                file = try await storage.save(sessionID: request.sessionID, messages: messages, checkpoint: true)

                if interruptedBySteer {
                    let midSteers = drainPendingSteers(for: id)
                    if !midSteers.isEmpty {
                        file = try await appendSteeredRequests(
                            midSteers,
                            to: &messages,
                            combinedUserText: &combinedUserText,
                            sessionID: request.sessionID
                        )
                        resetStateAfterSteer()
                    }
                    continue
                }

                if let reason = trippedConvergence {
                    if continuingCodex { codex.cancel(id); continuingCodex = false }
                    if continuingClaude { claude.cancel(id); continuingClaude = false }
                    forceFinalSummary = reason
                    continue
                }

                if count >= limit {
                    if continuingCodex { codex.cancel(id); continuingCodex = false }
                    if continuingClaude { claude.cancel(id); continuingClaude = false }
                    forceFinalSummary = .toolRoundLimit
                    continue
                }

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
            if Task.isCancelled { messages = AgentSessionStorage.repair(messages, skipped: true) }
            if ownsSessionFile, let flushed = try? await storage.save(sessionID: request.sessionID, messages: messages) {
                file = flushed
            }
            if Task.isCancelled { state(id, .cancelled, file: file) }
            else {
                let reason = NativeModelError.userMessage(for: error, redacting: config.apiKey)
                send(["type": "error", "taskID": .string(id), "message": .string(reason)])
                state(id, .failed, file: file)
            }
        }
    }
}
