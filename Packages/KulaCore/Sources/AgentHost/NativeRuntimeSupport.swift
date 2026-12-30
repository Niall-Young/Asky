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
            ],
            "depth": [
                "type": "string", "enum": ["quick", "deep"],
                "description": "quick（默认，8 轮只读检索 + 1 轮总结，45 秒）用于常规核实；deep（15 轮 + 1 轮总结，90 秒）用于多源交叉深挖"
            ]
        ],
        "required": ["goal"],
        "additionalProperties": false
    ]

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
                if !NativeSubagentRunner.eligibleTools(from: catalogue).isEmpty {
                    specs.append([
                        "type": "function",
                        "function": [
                            "name": .string(NativeRuntime.researchSubtaskToolName),
                            "description": "在独立隔离上下文中执行只读检索调研，可在同轮并行派发多个独立目标，汇总高信噪比结论并保留真实 [来源](URL)，海量中间网页原文不污染主会话。",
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
                if !NativeSubagentRunner.eligibleTools(from: catalogue).isEmpty {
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
        let frame: JSONValue = [
            "type": "toolCall", "taskID": .string(taskID), "callID": .string(callID),
            "tool": .string(name), "arguments": .object(params), "intent": "aiSuggested"
        ]
        guard callID.hasPrefix(taskID + ":sub") else { return try await callTool(frame, id: callID) }
        // A local research deadline must also cancel the host-side handler.
        // Keep the leaf permit until its receipt arrives.
        return try await withTaskCancellationHandler {
            try await callTool(frame, id: callID)
        } onCancel: {
            Task { await self.send(["type": "cancelSubtaskRead", "taskID": .string(taskID), "callID": .string(callID)]) }
        }
    }

    func spillOverflowIfNeeded(
        toolName: String,
        modelCallID: String,
        result: JSONValue,
        sessionID: String,
        sessionFile: String?
    ) {
        guard let sessionFile, !modelCallID.isEmpty else { return }
        // Web tools have their own `NativeWebContext` prose budgeter; spill non-web tools (skill_run, mcp_*, plugin_*, etc.).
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
        cliSessionID: String,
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
        codex.forget([cliSessionID])
        claude.forget([cliSessionID])
        antigravity.forget([cliSessionID])
        let savedFile = try await laneCoordinator.checkpoint(taskID, messages: compacted, compacted: true)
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
        taskID: String
    ) async throws -> String {
        for steered in steers {
            messages.append(["role": "user", "content": try await storage.input(steered)])
            combinedUserText += "\n" + steered.text
        }
        return try await laneCoordinator.checkpoint(taskID, messages: messages)
    }

}

struct DesktopDiscovery {
    private var active: [String: (expiry: ContinuousClock.Instant, names: Set<String>)] = [:]

    mutating func project(_ definitions: [ToolDefinition], session: String) -> [ToolDefinition] {
        active = active.filter { $0.value.expiry > .now }
        let enabled = active[session]?.names ?? []
        return definitions.filter { !DesktopToolNames.operations.contains($0.name) || enabled.contains($0.name) }
    }

    mutating func append(_ result: JSONValue, session: String, available: [ToolDefinition],
                         into catalogue: inout [ToolDefinition]) -> Bool {
        guard !session.isEmpty, let entries = result["output"]?["results"]?.arrayValue else { return false }
        let allowed = Set(entries.filter { $0["kind"] == "capability" }.compactMap { $0["tool"]?.stringValue })
            .intersection(DesktopToolNames.operations)
        let additions = available.filter { allowed.contains($0.name) && $0.agentExposable }
        guard !additions.isEmpty else { return false }
        let names = Set(additions.map(\.name))
        active[session] = (.now + .seconds(300), names.union(active[session]?.names ?? []))
        let current = Set(catalogue.map(\.name))
        catalogue += additions.filter { !current.contains($0.name) }
        return !names.isSubset(of: current)
    }
}
