import Foundation
import Contracts
import ToolService

/// Observable helper-process lifecycle.
public enum RuntimeState: Sendable, Equatable {
    case notRunning
    case starting
    case ready
    case busy
    case stopping
}

/// Credentials and model selection, resolved by the app right before launch (from Keychain).
public struct RuntimeLaunchConfig: Sendable {
    public var baseURL: String
    public var model: String
    public var fastModel: String?
    public var apiKey: String
    public var localProvider: LocalAIProvider?
    public var reasoningEffort: ReasoningEffort?
    public init(baseURL: String, model: String, apiKey: String, reasoningEffort: ReasoningEffort? = nil,
                localProvider: LocalAIProvider? = nil, fastModel: String? = nil) {
        self.fastModel = fastModel
        self.localProvider = localProvider
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.reasoningEffort = reasoningEffort
    }
}

public struct AgentHostConfig: Sendable {
    public var idleTimeout: Duration = .seconds(60)
    public var codexIdleTimeout: Duration = .seconds(600)
    public var claudeIdleTimeout: Duration = .seconds(300)
    public var handshakeTimeout: Duration = .seconds(15)
    public var shutdownGrace: Duration = .seconds(2)
    public var maxConcurrentTasksPerSession = 3
    public var maxToolRounds = 50
    public var maxSubtaskToolCalls = 160
    public init() {}
}

public enum AgentHostError: LocalizedError, Equatable {
    case notConfigured
    case credentialMissing
    case sessionBusy
    case handshakeFailed(String)
    case protocolMismatch(Int)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: CoreLocalization.text("尚未配置模型，请在设置 › 模型中填写 API 地址、模型名与 Key")
        case .credentialMissing: CoreLocalization.text("模型 API Key 不存在或为空，请在设置 › 模型中重新保存 Key")
        case .sessionBusy: CoreLocalization.text("当前会话已有任务正在处理，请等待完成后再试")
        case .handshakeFailed: CoreLocalization.text("AI 服务连接失败，请稍后重试")
        case .protocolMismatch: CoreLocalization.text("AI 服务状态异常，请重启 Asky 后重试")
        case .launchFailed: CoreLocalization.text("AI 服务启动失败，请稍后重试或重启 Asky")
        }
    }
}

/// Manages an on-demand runtime: start only on explicit AI submission, coalesced starts,
/// keep-alive during work and confirmation, provider-specific idle exit and teardown.
public actor AgentHost {
    public typealias Launcher = @Sendable () throws -> any RuntimeProcess
    public typealias ToolHandler = @Sendable (ActionRequest) async -> ExecutionResult

    public enum TurnLifecycleEvent: Sendable, Equatable {
        case started(taskID: String, sessionID: String, model: String)
        case finished(taskID: String, sessionID: String, state: AgentTaskState, errorCategory: String?)
    }

    public typealias LateResultHandler = @Sendable (ActionRequest, ExecutionResult) async -> Void
    public typealias StepMetricHandler = @Sendable (AgentStepMetric) async -> Void
    public typealias MCPToolActivator = @Sendable (String) async -> ToolDefinition?
    public typealias TurnLifecycleHandler = @Sendable (TurnLifecycleEvent) async -> Void
    public typealias WatermarkLookup = @Sendable (String, String, Int) -> Int
    public typealias WatermarkAdjustmentHandler = @Sendable (ContextWatermarkAdjustment) -> Void
    private let launcher: Launcher
    private let tracksWriteStart: Bool
    private var usesCodex = false
    private var usesToolChat = false
    private var activeModelName = ""
    private let toolHandler: ToolHandler
    private let configProvider: @Sendable () async throws -> RuntimeLaunchConfig?
    private let toolsProvider: @Sendable () async -> [ToolDefinition]
    private let guidanceProvider: @Sendable () async -> [String]
    private let promptConfigProvider: @Sendable () async -> AgentPromptConfiguration
    private var stepMetricHandler: StepMetricHandler?
    private var mcpToolActivator: MCPToolActivator?
    private var turnLifecycleHandler: TurnLifecycleHandler?
    private var watermarkLookup: WatermarkLookup?
    private var watermarkAdjustmentHandler: WatermarkAdjustmentHandler?
    private var toolTasks: [String: Task<Void, Never>] = [:]
    private let config: AgentHostConfig

    private var process: (any RuntimeProcess)?
    private var startTask: Task<any RuntimeProcess, Error>?
    private var stopTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var readyWaiter: CheckedContinuation<Void, Error>?

    private struct TaskContext {
        var sessionID: String
        var memoryContext: MemoryWriteContext
        var continuation: AsyncStream<AgentEvent>.Continuation
        var toolRounds = 0
        var subtaskToolCalls = 0
        var effects: [String: ToolEffect] = [:]
        var pending: [String: ToolExecutionProgress] = [:]
        var hasUnverifiedWrite = false
        var startedWrite = false
        var onLateResult: LateResultHandler?
        var state: AgentTaskState = .starting
        var dispatched = false
        var lastErrorCategory: String?
    }
    private var submissionOrder: [String] = []
    private var tasks: [String: TaskContext] = [:]
    private var pendingSteers: [String: [AgentRequest]] = [:]
    private var sessionFiles: [String: String] = [:]

    public private(set) var state: RuntimeState = .notRunning
    public private(set) var launchCount = 0

    public init(config: AgentHostConfig = .init(), launcher: @escaping Launcher,
                configProvider: @escaping @Sendable () async throws -> RuntimeLaunchConfig?,
                toolsProvider: @escaping @Sendable () async -> [ToolDefinition],
                guidanceProvider: @escaping @Sendable () async -> [String] = { [] },
                promptConfigProvider: @escaping @Sendable () async -> AgentPromptConfiguration = { .default },
                tracksWriteStart: Bool = false,
                mcpToolActivator: MCPToolActivator? = nil,
                onStepMetric: StepMetricHandler? = nil,
                onTurnLifecycle: TurnLifecycleHandler? = nil,
                watermarkLookup: WatermarkLookup? = nil,
                onWatermarkAdjustment: WatermarkAdjustmentHandler? = nil,
                toolHandler: @escaping ToolHandler) {
        self.config = config
        self.launcher = launcher
        self.configProvider = configProvider
        self.toolsProvider = toolsProvider
        self.tracksWriteStart = tracksWriteStart
        self.mcpToolActivator = mcpToolActivator
        self.stepMetricHandler = onStepMetric
        self.turnLifecycleHandler = onTurnLifecycle
        self.watermarkLookup = watermarkLookup
        self.watermarkAdjustmentHandler = onWatermarkAdjustment
        self.toolHandler = toolHandler
        self.guidanceProvider = guidanceProvider
        self.promptConfigProvider = promptConfigProvider
    }

    deinit {
        idleTask?.cancel()
        readTask?.cancel()
        for task in toolTasks.values { task.cancel() }
        for context in tasks.values { context.continuation.finish() }
        process?.closeInput()
        process?.terminate(force: true)
    }

    public func setStepMetricHandler(_ handler: StepMetricHandler?) async {
        stepMetricHandler = handler
        if let native = process as? NativeRuntime {
            await native.setStepMetricHandler(handler)
        }
    }

    public func setMCPToolActivator(_ activator: MCPToolActivator?) async {
        mcpToolActivator = activator
        if let native = process as? NativeRuntime {
            await native.setMCPToolActivator(activator)
        }
    }

    public func setTurnLifecycleHandler(_ handler: TurnLifecycleHandler?) {
        turnLifecycleHandler = handler
    }

    public func setWatermarkHooks(lookup: WatermarkLookup?, onAdjustment: WatermarkAdjustmentHandler?) async {
        watermarkLookup = lookup
        watermarkAdjustmentHandler = onAdjustment
        if let native = process as? NativeRuntime {
            await native.setWatermarkHooks(lookup: lookup, onAdjustment: onAdjustment)
        }
    }

    public var runningPID: Int32? { process.flatMap { $0.pid > 0 ? $0.pid : nil } }

    /// Restores the runtime session file reference persisted in the conversation projection.
    public func setSessionFile(_ path: String?, for sessionID: String) {
        sessionFiles[sessionID] = path
    }

    public func sessionFile(for sessionID: String) -> String? { sessionFiles[sessionID] }

    public func invalidateCodexThreads() {
        (process as? NativeRuntime)?.codex.forget()
        (process as? NativeRuntime)?.claude.forget()
        (process as? NativeRuntime)?.antigravity.forget()
    }

    public func detachSuspendedSession(_ id: String) async -> [JSONValue] {
        guard !tasks.values.contains(where: { $0.sessionID == id }), let runtime = process as? NativeRuntime else { return [] }
        sessionFiles[id] = nil
        return await runtime.detachSession(id)
    }

    public func forgetSessions(_ ids: Set<String>) {
        (process as? NativeRuntime)?.codex.forget(ids)
        (process as? NativeRuntime)?.claude.forget(ids)
        (process as? NativeRuntime)?.antigravity.forget(ids)
        for id in ids where !tasks.values.contains(where: { $0.sessionID == id }) {
            if let file = sessionFiles.removeValue(forKey: id) {
                AgentSessionStorage.cleanupToolOverflows(sessionID: id, sessionFile: file)
            }
        }
    }

    // MARK: submit / steer / cancel

    /// Injects a live mid-turn steering request into the active task (`taskID`) or the active task
    /// currently running for `request.sessionID`.
    @discardableResult
    public func steer(taskID explicitTaskID: String? = nil, request: AgentRequest) -> Bool {
        let targetID: String?
        if let explicitTaskID {
            targetID = tasks[explicitTaskID]?.sessionID == request.sessionID ? explicitTaskID : nil
        } else {
            targetID = submissionOrder.last { tasks[$0]?.sessionID == request.sessionID && tasks[$0]?.state.isTerminal == false }
        }
        guard let taskID = targetID, let ctx = tasks[taskID], !ctx.state.isTerminal else {
            return false
        }
        tasks[taskID]?.memoryContext = MemoryWriteContext(request: request)
        pendingSteers[taskID, default: []].append(request)
        if ctx.dispatched, let p = process, state != .stopping {
            flushPendingSteers(for: taskID, to: p)
        }
        return true
    }

    /// Returns any queued steers not yet flushed to the runtime (primarily for diagnostics/testing).
    public func queuedSteers(for taskID: String) -> [AgentRequest] {
        pendingSteers[taskID] ?? []
    }

    private func flushPendingSteers(for taskID: String, to p: any RuntimeProcess) {
        guard let queued = pendingSteers.removeValue(forKey: taskID), !queued.isEmpty else { return }
        for request in queued {
            if let frame = try? HostMessage.steer(taskID: taskID, request: request).encoded() {
                try? p.write(frame)
            }
        }
    }

    public func submit(_ request: AgentRequest, onLateResult: LateResultHandler? = nil) -> AsyncStream<AgentEvent> {
        // Use unbounded buffering so slow consumers never drop `.textDelta` or control events
        // (`.toolCall`, `.toolResult`, `.confirmationRequired`, `.taskState`).
        let (stream, cont) = AsyncStream<AgentEvent>.makeStream(bufferingPolicy: .unbounded)
        let active = tasks.values.filter { $0.sessionID == request.sessionID && !$0.state.isTerminal }
        if tasks[request.taskID] != nil || active.count >= config.maxConcurrentTasksPerSession {
            cont.yield(.error(taskID: request.taskID, CoreLocalization.text("当前同时运行的任务已达上限，请稍候再发")))
            cont.finish()
            return stream
        }
        idleTask?.cancel()
        idleTask = nil
        submissionOrder.append(request.taskID)
        tasks[request.taskID] = TaskContext(sessionID: request.sessionID, memoryContext: .init(request: request), continuation: cont, onLateResult: onLateResult)
        if let handler = turnLifecycleHandler {
            let taskID = request.taskID
            let sessionID = request.sessionID
            let model = activeModelName
            Task { await handler(.started(taskID: taskID, sessionID: sessionID, model: model)) }
        }
        cont.yield(.taskState(taskID: request.taskID, .starting))
        Task { await self.dispatch(request) }
        return stream
    }

    /// Check the write boundary and cancel in one actor turn, before another tool can start.
    public func cancelIfReadOnly(taskID: String) -> Bool {
        guard let ctx = tasks[taskID], !ctx.startedWrite else { return false }
        finish(taskID, .cancelled, interrupt: true)
        return true
    }

    public func cancel(taskID: String) async {
        finish(taskID, .cancelled, interrupt: true)
    }

    /// Updates reasoning effort on the live runtime immediately without restarting the helper.
    public func setReasoningEffort(_ effort: ReasoningEffort?) {
        guard let p = process, state != .stopping, state != .starting else { return }
        try? p.write(HostMessage.reasoningEffort(effort).encoded())
    }

    /// App quit: cancel everything and make sure no helper process survives.
    public func shutdown(grace: Duration? = nil) async {
        for id in Array(tasks.keys) { await cancel(taskID: id) }
        await stopProcess(grace: grace)
    }

    // MARK: internals

    private func dispatch(_ request: AgentRequest) async {
        do {
            let p = try await ensureRunning()
            guard tasks[request.taskID] != nil else { return }
            let definitions = await toolsProvider()
            tasks[request.taskID]?.effects = Dictionary(definitions.map { ($0.name, $0.effect) }, uniquingKeysWith: { first, _ in first })
            let resources = HostMessage.resources(tools: definitions,
                                                  capabilityGuidance: await guidanceProvider(),
                                                  promptConfig: await promptConfigProvider())
            guard tasks[request.taskID] != nil else { return }
            state = .busy
            try p.write(resources.encoded())
            try p.write(HostMessage.prompt(request, sessionFile: sessionFiles[request.sessionID]).encoded())
            tasks[request.taskID]?.dispatched = true
            flushPendingSteers(for: request.taskID, to: p)
        } catch {
            let message: String
            let errorCategory: String
            if let hostError = error as? AgentHostError {
                switch hostError {
                case .notConfigured: errorCategory = "not_configured"
                case .credentialMissing: errorCategory = "credential_missing"
                case .sessionBusy: errorCategory = "session_busy"
                case .handshakeFailed: errorCategory = "handshake_failed"
                case .protocolMismatch: errorCategory = "protocol_mismatch"
                case .launchFailed: errorCategory = "launch_failed"
                }
            } else {
                errorCategory = String(describing: type(of: error))
            }
            tasks[request.taskID]?.lastErrorCategory = errorCategory
            if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
                message = description
            } else {
                message = ModelFailureReason.unknown.userMessage
            }
            emit(request.taskID, .error(taskID: request.taskID, message))
            finish(request.taskID, .failed)
        }
    }

    private func ensureRunning() async throws -> any RuntimeProcess {
        while let stopping = stopTask { await stopping.value }
        // Join an in-flight launch first: `process` is set before the handshake/configure completes.
        if let t = startTask { return try await t.value }
        if let p = process, state != .stopping, state != .starting { return p }
        let t = Task { try await self.launch() }
        startTask = t
        defer { startTask = nil }
        return try await t.value
    }

    private func launch() async throws -> any RuntimeProcess {
        guard let cfg = try await configProvider() else { throw AgentHostError.notConfigured }
        state = .starting
        let p: any RuntimeProcess
        do { p = try launcher() } catch {
            state = .notRunning
            throw AgentHostError.launchFailed(String(describing: error))
        }
        usesCodex = cfg.localProvider == .codex
        usesToolChat = cfg.localProvider == .claude || cfg.localProvider == .antigravity
        activeModelName = cfg.model
        launchCount += 1
        process = p
        readTask = readLoop(p)
        do {
            try p.write(HostMessage.hello(protocolVersion: WireProtocol.version).encoded())
            try await waitForReady()
            if let native = p as? NativeRuntime {
                await native.setToolsProvider(toolsProvider)
                if let mcpToolActivator { await native.setMCPToolActivator(mcpToolActivator) }
                if let stepMetricHandler { await native.setStepMetricHandler(stepMetricHandler) }
                if watermarkLookup != nil || watermarkAdjustmentHandler != nil {
                    await native.setWatermarkHooks(lookup: watermarkLookup, onAdjustment: watermarkAdjustmentHandler)
                }
            }
            let tools = await toolsProvider()
            try p.write(HostMessage.configure(baseURL: cfg.baseURL, model: cfg.model, apiKey: cfg.apiKey,
                                              reasoningEffort: cfg.reasoningEffort, localProvider: cfg.localProvider, fastModel: cfg.fastModel,
                                              tools: tools, maxToolRounds: config.maxToolRounds,
                                              capabilityGuidance: await guidanceProvider(),
                                              promptConfig: await promptConfigProvider()).encoded())
        } catch {
            await stopProcess()
            throw error
        }
        state = .ready
        return p
    }

    private func waitForReady() async throws {
        let timeout = config.handshakeTimeout
        let timer = Task {
            try? await Task.sleep(for: timeout)
            self.failReady(AgentHostError.handshakeFailed("timeout"))
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { readyWaiter = $0 }
    }

    private func failReady(_ e: Error) {
        readyWaiter?.resume(throwing: e)
        readyWaiter = nil
    }

    /// Holding the host across the next read keeps both the host and its CLI
    /// alive when the last window or test fixture releases it.
    private func readLoop(_ p: any RuntimeProcess) -> Task<Void, Never> {
        Task { [weak self] in
            var framer = LineFramer()
            for await chunk in p.output {
                guard let self else { return }
                for frame in framer.push(chunk) {
                    switch frame {
                    case .success(let line):
                        if let msg = try? RuntimeMessage.decode(line) { await self.handle(msg, from: p) }
                    case .failure:
                        await self.emitAll(.error(taskID: nil, CoreLocalization.text("AI 通信出现异常，无法接收完整回复，请重试")))
                    }
                }
            }
            guard !Task.isCancelled else { return }
            let code = await p.waitForExit()
            await self?.processExited(p, code: code)
        }
    }

    private func handle(_ msg: RuntimeMessage, from p: any RuntimeProcess) async {
        switch msg {
        case .ready(let v, _):
            if v == WireProtocol.version {
                readyWaiter?.resume()
            } else {
                readyWaiter?.resume(throwing: AgentHostError.protocolMismatch(v))
            }
            readyWaiter = nil
        case .taskState(let id, let st, let sessionFile):
            if let sessionFile, let sid = tasks[id]?.sessionID { sessionFiles[sid] = sessionFile }
            if st.isTerminal {
                finish(id, st)
            } else {
                tasks[id]?.state = st
                emit(id, .taskState(taskID: id, st))
            }
        case .heartbeat(let id): emit(id, .heartbeat(taskID: id))
        case .textDelta(let id, let t): emit(id, .textDelta(taskID: id, t))
        case .message(let id, let t): emit(id, .message(taskID: id, t))
        case .clarification(let id, let q):
            // The question ends this turn; the answer is submitted as a new task in the same session,
            // so a pending clarification never keeps the helper process alive.
            emit(id, .clarification(taskID: id, question: q))
            finish(id, .awaitingInput)
        case .error(let id, let m):
            if let id {
                if tasks[id]?.lastErrorCategory == nil {
                    tasks[id]?.lastErrorCategory = "runtime_error"
                }
                emit(id, .error(taskID: id, m))
            } else {
                emitAll(.error(taskID: nil, m))
            }
        case .cancelSubtaskRead(let id, let callID):
            guard callID.hasPrefix(id + ":sub"), tasks[id]?.pending[callID] != nil else { return }
            toolTasks[callID]?.cancel()
        case .toolCall(let id, let callID, let tool, let args, let intent):
            await runTool(taskID: id, callID: callID, tool: tool, arguments: args, intent: intent, process: p)
        }
    }

    private func runTool(taskID: String, callID: String, tool: String, arguments: JSONValue,
                         intent: UserIntent, process p: any RuntimeProcess) async {
        guard var ctx = tasks[taskID] else {
            try? p.write(HostMessage.toolResult(callID: callID, .failure(callID, .cancelled, CoreLocalization.text("任务已结束"))).encoded())
            return
        }
        if ctx.effects[tool] == nil {
            let refreshed = await toolsProvider()
            // Other reads can complete or the task can be cancelled while refreshing.
            guard let current = tasks[taskID] else { return }
            ctx = current
            for def in refreshed where ctx.effects[def.name] == nil {
                ctx.effects[def.name] = def.effect
            }
        }
        let isReadSubtaskCall = callID.hasPrefix(taskID + ":sub")
        if isReadSubtaskCall {
            guard ctx.effects[tool] == .read else {
                try? p.write(HostMessage.toolResult(callID: callID, .failure(callID, .permissionDenied,
                    CoreLocalization.text("agent.subtask.denied"), status: .rejected)).encoded())
                return
            }
            ctx.subtaskToolCalls += 1
            if ctx.subtaskToolCalls > config.maxSubtaskToolCalls {
                tasks[taskID] = ctx
                try? p.write(HostMessage.toolResult(callID: callID, .failure(callID, .cancelled,
                    CoreLocalization.text("已达到自动工具轮数上限，请用户确认后继续"), status: .cancelled)).encoded())
                return
            }
        } else {
            ctx.toolRounds += 1
            if ctx.toolRounds > config.maxToolRounds {
                tasks[taskID] = ctx
                try? p.write(HostMessage.toolResult(callID: callID, .failure(callID, .cancelled,
                    CoreLocalization.text("已达到自动工具轮数上限，请用户确认后继续"), status: .cancelled)).encoded())
                emit(taskID, .error(taskID: taskID, String(format: CoreLocalization.text("已达到 %d 轮自动工具上限"), config.maxToolRounds)))
                return
            }
        }
        // Custom handlers that cannot report the write boundary remain conservative.
        let progress = ToolExecutionProgress(assumeWriting: !tracksWriteStart && ctx.effects[tool] != .read)
        if ctx.effects[tool] != .read { ctx.startedWrite = true }
        ctx.pending[callID] = progress
        tasks[taskID] = ctx
        let request = ActionRequest(requestID: callID, tool: tool, arguments: arguments, taskID: taskID,
                                    origin: .agent(sessionID: ctx.sessionID), intent: intent)
        if !isReadSubtaskCall { emit(taskID, .toolCall(taskID: taskID, request)) }
        // Run off the actor so text deltas and other tasks keep flowing while confirmation is pending.
        let handler = toolHandler
        let reconcile = ctx.onLateResult
        let memoryContext = ctx.memoryContext
        toolTasks[callID] = Task { [weak self] in
            let result = await MemoryWriteContext.$current.withValue(memoryContext) {
                await ToolExecutionProgress.$current.withValue(progress) { await handler(request) }
            }
            await self?.receivedToolResult(result, request: request, progress: progress, taskID: taskID,
                                           isReadSubtaskCall: isReadSubtaskCall, reconcile: reconcile, process: p)
        }
    }

    private func receivedToolResult(_ result: ExecutionResult, request: ActionRequest,
                                    progress: ToolExecutionProgress, taskID: String, isReadSubtaskCall: Bool,
                                    reconcile: LateResultHandler?, process p: any RuntimeProcess) async {
        let tool = request.tool, callID = request.requestID
        if result.status == .completed, !["memory_save", "memory_correct", "memory_forget", "soul_update"].contains(tool) {
            let source = MemoryExtractionSanitizer.sourceForTool(tool) ?? "tool"
            tasks[taskID]?.memoryContext.externalSource = source
        }
        guard tasks[taskID]?.pending[callID] === progress else {
            toolTasks[callID] = nil
            if !isReadSubtaskCall, result.readback != nil || result.status == .failed || result.status == .rejected {
                await reconcile?(request, result)
            }
            return
        }
        self.toolFinished(taskID: taskID, callID: callID, result: result, process: p)
    }

    private func toolFinished(taskID: String, callID: String, result: ExecutionResult, process p: any RuntimeProcess) {
        toolTasks[callID] = nil
        tasks[taskID]?.pending[callID] = nil
        if result.status == .pendingVerification { tasks[taskID]?.hasUnverifiedWrite = true }
        if !callID.hasPrefix(taskID + ":sub") {
            if let c = result.confirmation, result.status == .awaitingConfirmation {
                emit(taskID, .confirmationRequired(taskID: taskID, c))
            }
            emit(taskID, .toolResult(taskID: taskID, result))
        }
        do {
            let frame: Data
            do {
                frame = try HostMessage.toolResult(callID: callID, result).encoded()
            } catch {
                let summary = result.status == .completed && result.readback != nil
                    ? ExecutionResult(requestID: callID, status: .completed, readback: ["verified": true])
                    : ExecutionResult.failure(callID, .protocolError, error.localizedDescription,
                        status: result.status == .pendingVerification ? .pendingVerification : .failed)
                frame = try HostMessage.toolResult(callID: callID, summary).encoded()
            }
            try p.write(frame)
        } catch {
            p.terminate(force: true)
        }
    }

    private func emit(_ taskID: String, _ e: AgentEvent) {
        tasks[taskID]?.continuation.yield(e)
    }

    private func emitAll(_ e: AgentEvent) {
        tasks.values.forEach { $0.continuation.yield(e) }
    }

    private func finish(_ taskID: String, _ final: AgentTaskState, interrupt: Bool = false) {
        pendingSteers.removeValue(forKey: taskID)
        guard let ctx = tasks.removeValue(forKey: taskID) else { return }
        submissionOrder.removeAll { $0 == taskID }
        let outcomes = ctx.pending.map { callID, progress in
            let result = progress.stop(requestID: callID)
            toolTasks[callID]?.cancel()
            if !callID.hasPrefix(taskID + ":sub") { ctx.continuation.yield(.toolResult(taskID: taskID, result)) }
            return result
        }
        if interrupt {
            let cancel = HostMessage.cancel(taskID: taskID, outcomes: outcomes)
            if let frame = try? cancel.encoded() { try? process?.write(frame) }
            else {
                let statuses = outcomes.map { ExecutionResult(requestID: $0.requestID, status: $0.status) }
                try? process?.write(HostMessage.cancel(taskID: taskID, outcomes: statuses).encoded())
            }
        }
        let uncertain = outcomes.contains { $0.status == .pendingVerification }
            || (ctx.hasUnverifiedWrite && (final == .cancelled || final == .failed))
        let finalState: AgentTaskState = uncertain ? .pendingVerification : final
        ctx.continuation.yield(.taskState(taskID: taskID, finalState))
        ctx.continuation.finish()
        if let handler = turnLifecycleHandler {
            let sessionID = ctx.sessionID
            let errorCategory = ctx.lastErrorCategory
            Task { await handler(.finished(taskID: taskID, sessionID: sessionID, state: finalState, errorCategory: errorCategory)) }
        }
        if tasks.isEmpty, process != nil, state != .stopping {
            state = .ready
            scheduleIdleExit()
        }
    }

    private func scheduleIdleExit() {
        idleTask?.cancel()
        let delay: Duration
        if usesCodex { delay = config.codexIdleTimeout }
        else if usesToolChat { delay = config.claudeIdleTimeout }
        else { delay = config.idleTimeout }
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.idleExpired()
        }
    }

    private func idleExpired() async {
        guard tasks.isEmpty else { return }
        await stopProcess()
    }

    private func stopProcess(grace: Duration? = nil) async {
        if let stopping = stopTask { return await stopping.value }
        let stopping = Task {
            await self.finishStopping(grace: grace)
            self.stopTask = nil
        }
        stopTask = stopping
        await stopping.value
    }

    private func finishStopping(grace graceOverride: Duration? = nil) async {
        idleTask?.cancel()
        idleTask = nil
        guard let p = process else {
            state = .notRunning
            return
        }
        state = .stopping
        try? p.write(HostMessage.shutdown.encoded())
        p.closeInput()
        let grace = graceOverride ?? config.shutdownGrace
        let killDelay: Duration = grace < .seconds(1) ? .milliseconds(400) : .milliseconds(500)
        // waitForExit uses a continuation and cannot be cancelled. Racing it in a
        // task group would wait forever for the losing child before reaching kill.
        let escalation = Task {
            do { try await Task.sleep(for: grace) } catch { return }
            p.terminate(force: false)
            do { try await Task.sleep(for: killDelay) } catch { return }
            p.terminate(force: true)
        }
        _ = await p.waitForExit()
        escalation.cancel()
        // Leader exited; still sweep any descendants left in the group.
        p.terminate(force: true)
        if process?.pid == p.pid {
            readTask?.cancel()
            readTask = nil
            process = nil
            state = .notRunning
        }
    }

    private func processExited(_ p: any RuntimeProcess, code: Int32) {
        guard process?.pid == p.pid else { return }
        process = nil
        failReady(AgentHostError.handshakeFailed("exited \(code)"))
        p.terminate(force: true)
        let wasStopping = state == .stopping
        state = .notRunning
        idleTask?.cancel()
        idleTask = nil
        guard !wasStopping else { return }
        for (id, ctx) in tasks {
            ctx.continuation.yield(.runtimeExited(code: code))
            finish(id, .failed)
        }
    }
}
