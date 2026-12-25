import Foundation
import CryptoKit
import Contracts
import ToolService
import os

extension NativeAgentEngine {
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

    func schemaForTool(_ name: String, in catalogue: [ToolDefinition]) -> JSONValue? {
        if name == "ask_user" { return Self.askUserSchema }
        if name == NativeRuntime.toolOutputReadToolName { return Self.toolOutputReadSchema }
        if name == NativeRuntime.researchSubtaskToolName { return Self.researchSubtaskSchema }
        return catalogue.first(where: { $0.name == name })?.inputSchema
    }

    func knownToolNames(in catalogue: [ToolDefinition], includeBuiltins: Bool = true) -> [String] {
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
    func resolveDeferredMCPTool(_ name: String) async -> ToolDefinition? {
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
    func monotonicallyAppendMCPTools(_ incoming: [ToolDefinition], into catalogue: inout [ToolDefinition]) -> Bool {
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

    func readTool(name: String, arguments: JSONValue, taskID: String, callID: String) async throws -> JSONValue {
        try Task.checkCancellation()
        var params = arguments.objectValue ?? [:]
        params.removeValue(forKey: "userRequested")
        return try await callTool([
            "type": "toolCall", "taskID": .string(taskID), "callID": .string(callID),
            "tool": .string(name), "arguments": .object(params), "intent": "aiSuggested"
        ], id: callID)
    }

    func spillOverflowIfNeeded(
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

    func executeToolOutputRead(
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
    func runResearchSubtask(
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

    func emitMetric(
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

    func performCompaction(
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

    func steerCancellationReceipt() -> String {
        let receipt: JSONValue = [
            "status": "cancelled",
            "steered": true,
            "message": "用户刚发来新的实时转向指令，已跳过此旧工具调用；请停止旧计划，优先按下方最新用户指令行动。"
        ]
        return String(decoding: receipt.canonicalData(), as: UTF8.self)
    }

    func budgetCancellationReceipt() -> String {
        let receipt: JSONValue = [
            "status": "cancelled",
            "message": "已达到本轮工具调用步数上限，已跳过此调用并即将转入阶段结论总结。"
        ]
        return String(decoding: receipt.canonicalData(), as: UTF8.self)
    }

    func appendSteeredRequests(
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

}
