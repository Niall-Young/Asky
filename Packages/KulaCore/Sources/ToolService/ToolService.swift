import Foundation
import Contracts
import LocalStore
import os

public enum ScriptTool: String, Sendable {
    case list = "scripts_list"
    case run = "scripts_run"
    case create = "scripts_create"
    case update = "scripts_update"

    // Only the approved call inherits this value. Re-resolve the draft under the database lock.
    @TaskLocal package static var approvedPreview: ConfirmationPreview?

    public static func requiresApproval(_ name: String) -> Bool {
        name == create.rawValue || name == update.rawValue || name == run.rawValue
    }
}

/// What an adapter returns after a successful write or read.
public struct AdapterOutput: Sendable, Hashable {
    public var output: JSONValue
    public var targets: [TargetRef]
    package var routeOutcome: OpenRouteOutcome?
    package init(route outcome: OpenRouteOutcome, url: String?, enabled: AskyFeature? = nil) {
        routeOutcome = outcome
        output = outcome.receipt(url: url, inChat: ToolAccess.inChat, enabled: enabled)
        if let url, outcome.succeeded { targets = [TargetRef(kind: "asky-route", identifier: url)] }
        else { targets = [] }
    }

    public init(output: JSONValue, targets: [TargetRef] = []) {
        self.output = output
        self.targets = targets
    }
}

/// Human-readable confirmation content, produced by the adapter after resolving the real target.
public struct ConfirmationPreview: Sendable, Hashable {
    // The binding is private to this invocation and never enters the confirmation UI or audit log.
    package var binding: String?
    package var stopped: OpenRouteOutcome?
    public var target: String
    public var changes: [String]
    public var note: String?
    public var title: String?
    public var details: String?
    public init(target: String, changes: [String], note: String? = nil, title: String? = nil, details: String? = nil) {
        self.target = target
        self.changes = changes
        self.note = note
        self.title = title
        self.details = details
    }
}

/// One system capability. Adapters never decide policy; ToolService does.
public protocol ToolAdapter: Sendable {
    var definition: ToolDefinition { get }
    func prepare(requestID: String) async throws
    func finish(requestID: String) async
    var executionTimeout: Duration? { get }
    var deduplicatesArguments: Bool { get }
    func execute(_ arguments: JSONValue, requestID: String) async throws -> AdapterOutput
    func execute(_ arguments: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput
    func readback(_ arguments: JSONValue, output: AdapterOutput?, requestID: String) async -> JSONValue?
    /// Validates arguments and resolves the target. Throw `ToolError(.ambiguousTarget, …)` when the user must choose.
    func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview
    func execute(_ arguments: JSONValue) async throws -> AdapterOutput
    /// Re-reads the target after a write (or after a timeout) to confirm the real state. nil = could not verify.
    func readback(_ arguments: JSONValue, output: AdapterOutput?) async -> JSONValue?
    /// Projected definition exposed to a caller during tool discovery (`definitions(for:)`).
    /// Defaults to `definition`; adapters like `asky_search` can expose internal-Agent-only scopes
    /// without altering the frozen external MCP schema.
    func definition(for origin: CallerOrigin) -> ToolDefinition
    /// Definition of the concrete operation these arguments resolve to.
    /// A domain tool that mixes reads and writes decodes its action here, so exposure, subagent
    /// limits, preview, confirmation and audit all run against the real effect.
    func resolvedDefinition(_ arguments: JSONValue, origin: CallerOrigin) -> ToolDefinition
    /// True when the resolved action must be approved one call at a time: neither full access nor a
    /// session-wide approval may stand in for the ConfirmationCenter prompt.
    ///
    /// Runs before exposure and authorization, so implementations must stay side-effect free and
    /// must only consult static catalogs — never user data, sources or the host.
    func requiresFreshApproval(_ arguments: JSONValue) async throws -> Bool
}

extension ToolAdapter {
    public func prepare(requestID: String) async throws {}
    public func finish(requestID: String) async {}
    public var executionTimeout: Duration? { nil }
    public var deduplicatesArguments: Bool { false }
    public func execute(_ arguments: JSONValue, requestID: String) async throws -> AdapterOutput { try await execute(arguments) }
    public func execute(_ arguments: JSONValue, requestID: String, origin: CallerOrigin) async throws -> AdapterOutput {
        try await execute(arguments, requestID: requestID)
    }
    public func readback(_ arguments: JSONValue, output: AdapterOutput?, requestID: String) async -> JSONValue? { await readback(arguments, output: output) }
    public func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        ConfirmationPreview(target: definition.summary, changes: [])
    }
    public func readback(_ arguments: JSONValue, output: AdapterOutput?) async -> JSONValue? { output?.output }
    public func definition(for origin: CallerOrigin) -> ToolDefinition { definition }
    public func resolvedDefinition(_ arguments: JSONValue, origin: CallerOrigin) -> ToolDefinition { definition(for: origin) }
    public func requiresFreshApproval(_ arguments: JSONValue) async throws -> Bool { false }
}

/// Global approval mode for Asky's own AI conversations. Launcher and external MCP callers are never affected.
public enum ApprovalMode: String, Sendable, Codable, CaseIterable {
    /// Only operations the confirmation rules flag as risky ask the user.
    case autoReview
    /// Agent writes skip ordinary approval rules. Executable script changes still require confirmation.
    case fullAccess
}

/// Snapshot of user-controlled policy, read at every call so revocations apply immediately.
public struct PolicySnapshot: Sendable {
    public var enabledSources: Set<DataSourceID>
    public var mcpInstances: [String: MCPInstance]
    public var disabledFeatures: Set<AskyFeature>
    public var approvalMode: ApprovalMode
    public init(enabledSources: Set<DataSourceID>, mcpInstances: [String: MCPInstance] = [:],
                approvalMode: ApprovalMode = .autoReview, disabledFeatures: Set<AskyFeature> = []) {
        self.disabledFeatures = disabledFeatures
        self.enabledSources = enabledSources.subtracting(disabledFeatures.compactMap(\.source))
        self.mcpInstances = mcpInstances
        self.approvalMode = approvalMode
    }
}

/// Multi-source adapters must check the current policy for each read, including after suspension.
public enum ToolAccess {
    @TaskLocal package static var policy: (@Sendable () -> PolicySnapshot)?
    @TaskLocal package static var origin: CallerOrigin?
    @TaskLocal package static var approvedBinding: String?
    @TaskLocal package static var approvedFeatureRequest: ActionRequest?
    @TaskLocal package static var approvedDestination: String?

    public static var confirmedFeatureURL: String? {
        guard inChat, approvedFeatureRequest != nil else { return nil }
        return approvedDestination
    }

    public static var inChat: Bool {
        if case .agent = origin { return true }
        return false
    }

    public static func denial(for source: DataSourceID?, feature: AskyFeature? = nil) -> OpenRouteOutcome? {
        guard let snapshot = policy?() else { return nil }
        if let feature, snapshot.disabledFeatures.contains(feature) { return .featureDisabled(feature) }
        guard let source else { return nil }
        if !snapshot.enabledSources.contains(source) { return .sourceDisabled(source) }
        if case .mcp(let id) = origin {
            guard let instance = snapshot.mcpInstances[id], instance.enabled, instance.sources.contains(source) else {
                return .sourceDisabled(source)
            }
        }
        return nil
    }
}

public typealias ConfirmationPresenter = @Sendable (ConfirmationRequest) async -> ConfirmationDecision

/// Single authority for every system read/write requested by Launcher, Agent (Pi) or external MCP.
public actor ToolService {
    public static let dedupeWindow: TimeInterval = 10 * 60
    public static let defaultTimeout: Duration = .seconds(20)
    public static let defaultAuthorizeTimeout: Duration = .seconds(15)

    private struct SessionApprovalKey: Hashable {
        let sessionID: String
        let toolName: String
    }

    private struct PendingConfirmation {
        let sessionKey: SessionApprovalKey
        let continuation: CheckedContinuation<ConfirmationDecision, Never>
        let presenterTask: Task<Void, Never>
    }

    public nonisolated let externalMCP: ExternalMCPManager
    public nonisolated let plugins: PluginManager
    public nonisolated let capabilities: AICapabilityManager
    private var adapters: [String: any ToolAdapter] = [:]
    private let executions: ExecutionStore
    private let policy: @Sendable () -> PolicySnapshot
    private let presenter: ConfirmationPresenter
    private let authorize: @Sendable (DataSourceID, CallerOrigin) async throws -> Void
    private let timeout: Duration
    private let authorizeTimeout: Duration
    private var writeLocks: [String: AsyncLock] = [:]
    private var inFlight: [String: (request: ActionRequest, task: Task<ExecutionResult, Never>)] = [:]
    private var inFlightSources: [String: DataSourceID] = [:]
    private var inFlightSessions: [String: String] = [:]
    private var sessionApprovedTools: Set<SessionApprovalKey> = []
    private var pendingConfirmations: [UUID: PendingConfirmation] = [:]
    public var activeAgentSessionIDs: Set<String> { Set(inFlightSessions.values) }

    public init(store: LocalStore, policy: @escaping @Sendable () -> PolicySnapshot,
                presenter: @escaping ConfirmationPresenter, timeout: Duration = ToolService.defaultTimeout,
                authorizeTimeout: Duration = ToolService.defaultAuthorizeTimeout,
                pluginRuntime: PluginRuntimeConfiguration = .init(),
                externalMCPSecrets: (any ExternalMCPSecretStore)? = nil,
                authorize: @escaping @Sendable (DataSourceID, CallerOrigin) async throws -> Void = { _, _ in }) {
        executions = ExecutionStore(store)
        externalMCP = ExternalMCPManager(store: store, secrets: externalMCPSecrets)
        plugins = PluginManager(store: store, runtime: pluginRuntime)
        capabilities = AICapabilityManager(store: store)
        self.policy = policy
        self.presenter = presenter
        self.timeout = timeout
        self.authorizeTimeout = authorizeTimeout
        self.authorize = authorize
    }

    public func clearSessionApprovals(for sessionID: String) {
        sessionApprovedTools = sessionApprovedTools.filter { $0.sessionID != sessionID }
    }

    public func hasSessionApproval(sessionID: String, toolName: String) -> Bool {
        sessionApprovedTools.contains(SessionApprovalKey(sessionID: sessionID, toolName: toolName))
    }

    public func register(_ adapter: any ToolAdapter) {
        adapters[adapter.definition.name] = adapter
    }

    /// Tools visible to a caller under the current policy.
    public func definitions(for origin: CallerOrigin) async -> [ToolDefinition] {
        let p = policy()
        let builtins = ToolAccess.$policy.withValue({ p }) {
            adapters.values.map { $0.definition(for: origin) }
        }
        let exposed = (builtins + (await capabilities.definitions()) + (await plugins.definitions())
                + (await externalMCP.definitions()))
            .filter { def in
                guard exposureError(def, origin: origin, policy: p) == nil else { return false }
                if def.name == DesktopToolNames.system, case .agent = origin {
                    let actionsAllowed = !p.disabledFeatures.contains(.systemActions) && p.enabledSources.contains(.systemActions)
                    let settingsAllowed = !p.disabledFeatures.contains(.systemSettings) && p.enabledSources.contains(.launcher)
                    return actionsAllowed || settingsAllowed
                }
                return true
            }
        // The Agent gets one entry per capability: when a domain tool is available, the legacy
        // fine-grained tools it supersedes are not offered in the same turn. They stay callable.
        guard case .agent = origin else { return exposed.sorted { $0.name < $1.name } }
        let names = Set(exposed.map(\.name))
        return exposed
            .filter { def in
                guard let domain = DesktopToolNames.supersededByDomainTool[def.name] else { return true }
                return !names.contains(domain)
            }
            .sorted { $0.name < $1.name }
    }

    package func resourceSnapshot(for origin: CallerOrigin,
                                  read: @Sendable () async -> JSONValue) async -> JSONValue {
        await ToolAccess.$policy.withValue(policy) {
            await ToolAccess.$origin.withValue(origin) { await read() }
        }
    }

    /// Evaluates whether an external MCP caller may read a resource belonging to `source`.
    public func isSourceAllowed(_ source: DataSourceID, for origin: CallerOrigin) -> Bool {
        let p = policy()
        guard p.enabledSources.contains(source) else { return false }
        switch origin {
        case .launcher, .agent:
            return true
        case .mcp(let instanceID):
            guard let inst = p.mcpInstances[instanceID], inst.enabled else { return false }
            return inst.sources.contains(source)
        }
    }

    public func cancelRequests(for source: DataSourceID) {
        for (id, activeSource) in inFlightSources where activeSource == source {
            inFlight[id]?.task.cancel()
        }
    }

    public func submit(_ request: ActionRequest) async -> ExecutionResult {
        // An idempotency key belongs only to the original caller and arguments.
        func conflict() -> ExecutionResult {
            .failure(request.requestID, .invalidArguments, CoreLocalization.text("请求标识已被使用"), status: .rejected)
        }
        if let running = inFlight[request.requestID] {
            guard running.request == request else { return conflict() }
            return await running.task.value
        }
        if let prior = executions.record(requestID: request.requestID) {
            guard prior.origin == Self.originTag(request.origin), prior.tool == request.tool,
                  prior.argumentsDigest == request.argumentsDigest else { return conflict() }
            if let result = prior.result, prior.status != .awaitingConfirmation { return result }
        }
        let task = Task {
            let result = await ToolAccess.$policy.withValue(policy) {
                await ToolAccess.$origin.withValue(request.origin) { await self.process(request) }
            }
            ToolExecutionProgress.current?.finished(result)
            return result
        }
        inFlight[request.requestID] = (request, task)
        inFlightSources[request.requestID] = adapters[request.tool]?.definition.source
        if case .agent(let id) = request.origin { inFlightSessions[request.requestID] = id }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        inFlight[request.requestID] = nil
        inFlightSources[request.requestID] = nil
        inFlightSessions[request.requestID] = nil
        return result
    }

    // MARK: pipeline

    private func process(_ request: ActionRequest) async -> ExecutionResult {
        var candidate = adapters[request.tool]
        if ExternalMCPManager.owns(request.tool) {
            candidate = await externalMCP.adapter(named: request.tool, origin: request.origin)
        } else if candidate == nil { candidate = await plugins.adapter(named: request.tool, origin: request.origin) }
        if candidate == nil, AICapabilityManager.owns(request.tool) {
            candidate = await capabilities.adapter(named: request.tool, origin: request.origin)
        }
        guard let adapter = candidate else {
            return .failure(request.requestID, .unknownTool, CoreLocalization.format("未知工具：%@", String(describing: request.tool)))
        }
        let def = adapter.resolvedDefinition(request.arguments, origin: request.origin)
        let operation = DesktopToolNames.operations.contains(def.name)
        if operation, ToolAccess.inChat {
            let feature = AskyFeature.allCases.first { $0.source == def.source }
            if let denial = ToolAccess.denial(for: def.source, feature: feature) {
                return failure(request, DesktopStop(denial))
            }
            if def.name == DesktopToolNames.terminal && request.intent != .explicitRequest {
                return .failure(request.requestID, .permissionDenied, def.summary, status: .rejected)
            }
        }
        let backgroundRead = request.isSubagentRequest
        let confirmScript = ScriptTool.requiresApproval(def.name)
        // High-impact actions are approved one call at a time, whatever route reached them.
        let adapterFreshApproval: Bool
        do { adapterFreshApproval = try await adapter.requiresFreshApproval(request.arguments) }
        catch { return failure(request, error) }
        var freshApproval = confirmScript || def.name == "shortcuts_run" || def.name == AskyFeature.enableTool || adapterFreshApproval
        if backgroundRead && (!def.agentExposable || def.effect != .read || def.confirmation != .never
            || def.name.hasSuffix("_subtask") || def.name.hasSuffix("_subagent")
            || needsConfirmation(def, request) || ["research_subtask", "ask_user", "tool_output_read", "soul_update",
                "file_create", "memory_save", "memory_correct", "memory_forget"].contains(def.name)) {
            return .failure(request.requestID, .permissionDenied, CoreLocalization.text("agent.subtask.denied"), status: .rejected)
        }
        if def.name == "soul_update" && (request.intent != .explicitRequest || request.requestID.contains(":sub")) {
            return .failure(request.requestID, .permissionDenied, CoreLocalization.text("memory.soul.update"), status: .rejected)
        }
        if inFlight[request.requestID] != nil, !ExternalMCPManager.owns(def.name) {
            inFlightSources[request.requestID] = def.source
        }
        do { try await adapter.prepare(requestID: request.requestID) } catch { return failure(request, error) }
        defer { Task { await adapter.finish(requestID: request.requestID) } }
        let p = policy()
        if let err = exposureError(def, origin: request.origin, policy: p) {
            return .failure(request.requestID, err.code, err.message, status: .rejected)
        }
        do {
            if !Self.builtInAgentTools.contains(def.name) && !AICapabilityManager.owns(def.name) && !ExternalMCPManager.owns(def.name) {
                let source = def.source
                let origin = request.origin
                let authorizeFn = self.authorize
                do {
                    try await withTimeout(authorizeTimeout) {
                        try await SystemPermissions.$allowPrompts.withValue(!backgroundRead && !operation && def.name != "contacts_search") {
                            try await authorizeFn(source, origin)
                        }
                    }
                } catch let e as ToolError where e.code == .permissionDenied && (operation || def.name == "contacts_search") {
                    if let permission = DesktopPermission(rawValue: source.rawValue) {
                        return failure(request, DesktopStop(.missingPermission(permission), output: DesktopPermissionReceipt.denied(permission)))
                    }
                    throw e
                } catch let e as ToolError where e.code == .timeout {
                    if !backgroundRead { await SystemPermissions.cancelPending(for: source) }
                    throw ToolError(.timeout, CoreLocalization.text("操作超时，请重试"))
                }
            }
        } catch { return failure(request, error) }
        if let err = exposureError(def, origin: request.origin, policy: policy()) {
            return .failure(request.requestID, err.code, err.message, status: .rejected)
        }
        if def.effect == .read && !needsConfirmation(def, request) {
            return await MemoryWriteContext.$allowsHistory.withValue(p.enabledSources.contains(.conversations)) {
                await runRead(adapter, request)
            }
        }

        if Task.isCancelled { return failure(request, CancellationError()) }
        let preview: ConfirmationPreview
        let writeAdapter: any ToolAdapter
        do {
            if let planner = adapter as? DesktopWritePlanning {
                let plan = try await withTimeout(timeout) { try await planner.plan(request.arguments) }
                preview = plan.confirmationPreview
                freshApproval = freshApproval || plan.fresh
                writeAdapter = plan
            } else {
                preview = try await adapter.preview(request.arguments)
                writeAdapter = adapter
            }
        } catch {
            return failure(request, error)
        }
        if let stopped = preview.stopped {
            return ExecutionResult(requestID: request.requestID, status: stopped.executionStatus,
                                   output: stopped.receipt(url: nil, inChat: ToolAccess.inChat))
        }
        let confirmation = ConfirmationRequest(requestID: request.requestID, tool: def.name, target: preview.target,
                                               changes: preview.changes, note: preview.note,
                                               argumentsDigest: request.argumentsDigest, origin: request.origin,
                                               title: preview.title, details: preview.details,
                                               requiresFreshApproval: freshApproval)

        // Full access only applies to Asky's own AI conversations, never Launcher or external MCP callers.
        let fullAccess: Bool
        if case .agent = request.origin { fullAccess = p.approvalMode == .fullAccess } else { fullAccess = false }

        // A fresh approval may never be satisfied by a session-wide approval recorded earlier.
        let sessionKey = freshApproval ? nil : Self.sessionApprovalKey(for: def, origin: request.origin)
        let alreadyApprovedForSession = sessionKey.map { sessionApprovedTools.contains($0) } ?? false

        let requiresMemoryRequest = def.source == .memory && def.effect == .write
        if !freshApproval && def.confirmation != .never && request.intent == .aiSuggested &&
            (operation || def.name == DesktopToolNames.capture || requiresMemoryRequest || (!fullAccess && !alreadyApprovedForSession)) {
            return ExecutionResult(requestID: request.requestID, status: .suggestion, confirmation: confirmation)
        }

        if freshApproval || (!fullAccess && !alreadyApprovedForSession && needsConfirmation(def, request)) {
            if Task.isCancelled { return failure(request, CancellationError()) }
            persist(request, status: .awaitingConfirmation, result: nil)
            let decision = await requestConfirmation(confirmation, sessionKey: sessionKey)
            if Task.isCancelled { return failure(request, CancellationError()) }
            // Re-check policy after waiting: a source or instance may have been revoked meanwhile.
            if let err = exposureError(def, origin: request.origin, policy: policy()) {
                return record(request, .failure(request.requestID, err.code, err.message, status: .rejected))
            }
            guard decision.isApproval else {
                let baseMessage = CoreLocalization.text("用户未确认，操作未执行")
                let message: String
                if let reason = decision.rejectionReason {
                    message = CoreLocalization.format("%@：%@", baseMessage, reason)
                } else {
                    message = baseMessage
                }
                return record(request, ExecutionResult(requestID: request.requestID, status: .rejected,
                                                       error: ToolError(.userRejected, message),
                                                       confirmation: confirmation))
            }
        }
        if def.name == AskyFeature.enableTool {
            return await ToolAccess.$approvedFeatureRequest.withValue(request) {
                await runWrite(adapter, request, definition: def)
            }
        }
        if confirmScript {
            return await ScriptTool.$approvedPreview.withValue(preview) {
                await runWrite(adapter, request, definition: def)
            }
        }
        return await ToolAccess.$approvedBinding.withValue(preview.binding) {
            await runWrite(writeAdapter, request, definition: def)
        }
    }

    private nonisolated static func sessionApprovalKey(for def: ToolDefinition, origin: CallerOrigin) -> SessionApprovalKey? {
        guard case .agent(let sessionID) = origin,
              def.name != AskyFeature.enableTool, !ScriptTool.requiresApproval(def.name), def.writeKind != .delete, def.name != AICapabilityManager.skillRunToolName else { return nil }
        return SessionApprovalKey(sessionID: sessionID, toolName: def.name)
    }

    private func requestConfirmation(
        _ confirmation: ConfirmationRequest,
        sessionKey: SessionApprovalKey?
    ) async -> ConfirmationDecision {
        if let sessionKey, sessionApprovedTools.contains(sessionKey) {
            return .approvedForSession
        }
        guard let sessionKey else {
            return await presenter(confirmation)
        }
        let waiterID = UUID()
        let presenter = self.presenter
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if self.sessionApprovedTools.contains(sessionKey) {
                    continuation.resume(returning: .approvedForSession)
                    return
                }
                let presenterTask = Task { [weak self] in
                    let decision = await presenter(confirmation)
                    await self?.resolveConfirmationWaiter(
                        id: waiterID,
                        sessionKey: sessionKey,
                        decision: decision
                    )
                }
                self.pendingConfirmations[waiterID] = PendingConfirmation(
                    sessionKey: sessionKey,
                    continuation: continuation,
                    presenterTask: presenterTask
                )
            }
        } onCancel: {
            Task { await self.cancelConfirmationWaiter(id: waiterID) }
        }
    }

    private func resolveConfirmationWaiter(
        id: UUID,
        sessionKey: SessionApprovalKey,
        decision: ConfirmationDecision
    ) {
        if decision == .approvedForSession {
            sessionApprovedTools.insert(sessionKey)
            let matchingIDs = pendingConfirmations.compactMap { entry in
                entry.value.sessionKey == sessionKey ? entry.key : nil
            }
            for waiterID in matchingIDs {
                guard let waiter = pendingConfirmations.removeValue(forKey: waiterID) else { continue }
                if waiterID != id { waiter.presenterTask.cancel() }
                waiter.continuation.resume(returning: .approvedForSession)
            }
            return
        }
        guard let waiter = pendingConfirmations.removeValue(forKey: id) else { return }
        waiter.continuation.resume(returning: decision)
    }

    private func cancelConfirmationWaiter(id: UUID) {
        guard let waiter = pendingConfirmations.removeValue(forKey: id) else { return }
        waiter.presenterTask.cancel()
        waiter.continuation.resume(returning: .rejected)
    }

    private func runRead(_ adapter: any ToolAdapter, _ request: ActionRequest) async -> ExecutionResult {
        do {
            let out = try await withTimeout(adapter.executionTimeout ?? timeout) {
                try await adapter.execute(request.arguments, requestID: request.requestID, origin: request.origin)
            }
            try Task.checkCancellation()
            let result = ExecutionResult(
                requestID: request.requestID,
                status: out.routeOutcome?.executionStatus ?? .completed,
                targets: out.targets,
                output: out.output
            )
            if request.tool == "web_search" || request.tool == "web_read_page" {
                ChatLinkService.shared.seed(fromTool: request.tool, output: out.output)
                if !request.isSubagentRequest, let compactOutput = Self.compactWebPreviewOutput(tool: request.tool, output: out.output) {
                    let storedResult = ExecutionResult(requestID: request.requestID, status: .completed, output: compactOutput)
                    persist(request, status: .completed, result: storedResult)
                }
            }
            return result
        } catch {
            return failure(request, error)
        }
    }

    private static func compactWebPreviewOutput(tool: String, output: JSONValue?) -> JSONValue? {
        guard let output else { return nil }
        switch tool {
        case "web_search":
            let rows = (output["results"]?.arrayValue ?? []).compactMap { row -> JSONValue? in
                guard let url = row["url"]?.stringValue, !url.isEmpty else { return nil }
                var item: [String: JSONValue] = ["url": .string(url)]
                if let title = row["title"]?.stringValue { item["title"] = .string(title) }
                if let siteName = row["siteName"]?.stringValue { item["siteName"] = .string(siteName) }
                if let publishedAt = row["publishedAt"]?.stringValue { item["publishedAt"] = .string(publishedAt) }
                return .object(item)
            }
            guard !rows.isEmpty else { return nil }
            return .object(["results": .array(rows)])
        case "web_read_page":
            guard let url = output["url"]?.stringValue, !url.isEmpty else { return nil }
            var item: [String: JSONValue] = ["url": .string(url)]
            if let title = output["title"]?.stringValue { item["title"] = .string(title) }
            return .object(item)
        default:
            return nil
        }
    }

    static func writeLockKey(for definition: ToolDefinition) -> String {
        if ExternalMCPManager.owns(definition.name), let separator = definition.name.range(of: "__") {
            return "mcp:" + definition.name[..<separator.lowerBound].dropFirst(4)
        }
        if definition.source == .plugins,
           definition.name.hasPrefix("plugin_"),
           let separator = definition.name.range(of: "__") {
            let pluginID = definition.name[definition.name.index(definition.name.startIndex, offsetBy: 7)..<separator.lowerBound]
            if !pluginID.isEmpty {
                return "plugin:\(pluginID)"
            }
        }
        return "source:\(definition.source.rawValue)"
    }

    private func writeLock(for definition: ToolDefinition) -> AsyncLock {
        let key = Self.writeLockKey(for: definition)
        if let existing = writeLocks[key] { return existing }
        let created = AsyncLock()
        writeLocks[key] = created
        return created
    }

    private func runWrite(_ adapter: any ToolAdapter, _ request: ActionRequest, definition def: ToolDefinition) async -> ExecutionResult {
        // Interactive selection owns its own busy gate. Never queue a second capture behind it
        // or block unrelated Launcher actions while waiting for the user to select an area.
        if def.name == DesktopToolNames.capture {
            return await runWriteLocked(adapter, request, definition: def)
        }
        let lock = writeLock(for: def)
        await lock.lock()
        let result = await runWriteLocked(adapter, request, definition: def)
        await lock.unlock()
        return result
    }

    private func runWriteLocked(_ adapter: any ToolAdapter, _ request: ActionRequest, definition def: ToolDefinition) async -> ExecutionResult {
        if Task.isCancelled { return failure(request, CancellationError()) }
        if let error = exposureError(def, origin: request.origin, policy: policy()) {
            return record(request, .failure(request.requestID, error.code, error.message, status: .rejected))
        }
        // Only explicitly idempotent adapters may reuse a result, after confirmation and
        // policy revalidation, under the same lock as the write.
        if adapter.deduplicatesArguments,
           let dup = executions.recent(digest: request.argumentsDigest, origin: Self.originTag(request.origin),
                                       within: Self.dedupeWindow),
           dup.requestID != request.requestID, var prior = dup.result {
            prior.requestID = request.requestID
            return record(request, prior)
        }
        guard !Task.isCancelled, ToolExecutionProgress.current?.beginWrite() != false else {
            return record(request, failure(request, CancellationError()))
        }
        persist(request, status: .pendingVerification, result: nil)
        do {
            let out = try await withTimeout(adapter.executionTimeout ?? timeout) {
                try await MemoryWriteContext.$userRequested.withValue(request.intent == .explicitRequest) {
                    try await adapter.execute(request.arguments, requestID: request.requestID, origin: request.origin)
                }
            }
            let readback = await adapter.readback(request.arguments, output: out, requestID: request.requestID)
            let status = out.routeOutcome?.executionStatus ?? (readback == nil ? ExecutionStatus.pendingVerification : .completed)
            return record(request, ExecutionResult(requestID: request.requestID, status: status, targets: out.targets,
                                                   output: out.output, readback: readback))
        } catch let e as ToolError where e.code == .timeout {
            // Unknown outcome: read back before reporting; never retry blindly.
            if let rb = await adapter.readback(request.arguments, output: nil, requestID: request.requestID) {
                return record(request, ExecutionResult(requestID: request.requestID, status: .completed, readback: rb))
            }
            return record(request, ExecutionResult(requestID: request.requestID, status: .pendingVerification, error: e))
        } catch is CancellationError {
            let rb = await adapter.readback(request.arguments, output: nil, requestID: request.requestID)
            return record(request, ExecutionResult(requestID: request.requestID, status: rb == nil ? .pendingVerification : .completed,
                                                   readback: rb, error: ToolError(.cancelled, CoreLocalization.text("已取消，结果需核实"))))
        } catch {
            if adapter.definition.source == .plugins, !ExternalMCPManager.owns(request.tool), (error as? ToolError)?.code != .invalidArguments {
                let rb = await adapter.readback(request.arguments, output: nil, requestID: request.requestID)
                return record(request, ExecutionResult(requestID: request.requestID, status: rb == nil ? .pendingVerification : .completed,
                                                       readback: rb, error: ToolError(.adapterFailure, error.localizedDescription)))
            }
            return record(request, failure(request, error))
        }
    }

    // MARK: policy

    private static let builtInAgentTools: Set<String> = ["history_search", "history_read", FileCreateTool.toolName]

    nonisolated func exposureError(_ def: ToolDefinition, origin: CallerOrigin, policy p: PolicySnapshot) -> ToolError? {
        if ExternalMCPManager.owns(def.name) {
            if case .agent = origin { return nil }
            return ToolError(.notExposed, CoreLocalization.text("该工具不向 AI 以外的调用方开放"))
        }
        if def.name == AskyFeature.enableTool || ScriptTool(rawValue: def.name) != nil {
            guard case .agent = origin else {
                return ToolError(.notExposed, CoreLocalization.text("该工具不向 AI 以外的调用方开放"))
            }
        }
        if def.name == FileCreateTool.toolName {
            if case .agent = origin { return nil }
            return ToolError(.notExposed, CoreLocalization.text("生成文件仅向应用内 Agent 开放"))
        }
        // Desktop domain projections are internal-Agent only; external MCP keeps the approved legacy tools.
        if DesktopToolNames.agentOnly.contains(def.name) {
            guard case .agent = origin else {
                return ToolError(.notExposed, CoreLocalization.text("该工具不向 AI 以外的调用方开放"))
            }
        }
        if def.name == "history_search" || def.name == "history_read" {
            if case .agent = origin { return nil }
            if case .launcher = origin {
                return ToolError(.notExposed, CoreLocalization.text("聊天历史仅向应用内 Agent 开放"))
            }
            // External MCP callers fall through to standard per-instance `.conversations` policy checks.
        }
        // Only the read tool can be shared with opt-in MCP instances.
        if AICapabilityManager.owns(def.name) {
            if case .agent = origin { return nil }
            if case .launcher = origin {
                return ToolError(.notExposed, CoreLocalization.text("该工具不向 AI 以外的调用方开放"))
            }
        }
        if let feature = p.disabledFeatures.first(where: { $0.source == def.source }) {
            let inChat = if case .agent = origin { true } else { false }
            return ToolError(.sourceDisabled, feature.disabledMessage(inChat: inChat))
        }
        guard p.enabledSources.contains(def.source) else {
            return ToolError(.sourceDisabled, CoreLocalization.format("数据源未启用：%@", String(describing: def.source.rawValue)))
        }
        switch origin {
        case .launcher:
            return nil
        case .agent:
            return def.agentExposable ? nil : ToolError(.notExposed, CoreLocalization.text("该工具不向 AI 开放"))
        case .mcp(let instanceID):
            guard def.externallyExposable else { return ToolError(.notExposed, CoreLocalization.text("该工具不向外部 MCP 开放")) }
            guard let inst = p.mcpInstances[instanceID], inst.enabled else {
                return ToolError(.permissionDenied, CoreLocalization.text("MCP 实例未启用或已撤销"))
            }
            guard inst.sources.contains(def.source) else {
                return ToolError(.permissionDenied, CoreLocalization.format("该实例未获准访问 %@", String(describing: def.source.rawValue)))
            }
            if inst.readOnly && def.effect == .write {
                return ToolError(.permissionDenied, CoreLocalization.text("该实例为只读"))
            }
            return nil
        }
    }

    nonisolated func needsConfirmation(_ def: ToolDefinition, _ request: ActionRequest) -> Bool {
        switch def.confirmation {
        case .never: return false
        case .explicitDirectOtherwiseConfirm:
            if case .mcp = request.origin { return true }
            return request.intent != .explicitRequest
        case .always: return true
        case .createDirectOtherwiseConfirm:
            if case .mcp = request.origin { return true }
            return def.writeKind != .create || request.intent != .explicitRequest
        }
    }

    // MARK: persistence helpers

    private func persist(_ request: ActionRequest, status: ExecutionStatus, result: ExecutionResult?) {
        let now = Date()
        let created = executions.record(requestID: request.requestID)?.createdAt ?? now
        var result = result
        if request.tool == DesktopToolNames.capture || DesktopToolNames.operations.contains(request.tool) ||
            (ToolAccess.inChat && DesktopToolNames.supersededByDomainTool[request.tool] == DesktopToolNames.browser) {
            // Keep the idempotency record but never persist OCR, image references or color history.
            result?.output = nil
            result?.readback = nil
            result?.confirmation = nil
        }
        try? executions.upsert(ExecutionRecord(requestID: request.requestID, tool: request.tool,
                                               argumentsDigest: request.argumentsDigest, origin: Self.originTag(request.origin),
                                               taskID: request.taskID, status: status, result: result,
                                               createdAt: created, updatedAt: now))
    }

    private func record(_ request: ActionRequest, _ result: ExecutionResult) -> ExecutionResult {
        persist(request, status: result.status, result: result)
        if result.status == .completed {
            ChatLinkService.shared.seed(fromTool: request.tool, output: result.output)
        }
        return result
    }

    private static let maxSeededConversationCache = 512
    private static let seededWebPreviewConversations = OSAllocatedUnfairLock(initialState: (seen: Set<String>(), order: [String]()))

    /// Hydrate ChatLinkService from saved web_search / web_read_page results for the opened conversations.
    public static func seedChatLinkPreviews(conversationIDs: [String], in store: LocalStore, into service: ChatLinkService = .shared) {
        let pending: [String]
        if service === ChatLinkService.shared {
            pending = seededWebPreviewConversations.withLock { state in
                var fresh: [String] = []
                for id in conversationIDs where !id.isEmpty && state.seen.insert(id).inserted {
                    state.order.append(id)
                    fresh.append(id)
                }
                while state.order.count > maxSeededConversationCache {
                    let evicted = state.order.removeFirst()
                    state.seen.remove(evicted)
                }
                return fresh
            }
        } else {
            pending = Array(Set(conversationIDs.filter { !$0.isEmpty }))
        }
        guard !pending.isEmpty else { return }
        let origins = pending.map { "agent:\($0)" }
        for entry in ExecutionStore(store).completedWebOutputs(origins: origins) {
            service.seed(fromTool: entry.tool, output: entry.output)
        }
    }

    private nonisolated func failure(_ request: ActionRequest, _ error: Error) -> ExecutionResult {
        if let stop = error as? DesktopStop {
            return ExecutionResult(requestID: request.requestID, status: stop.outcome.executionStatus, output: stop.output)
        }
        if let e = error as? ToolError {
            return ExecutionResult(requestID: request.requestID, status: .failed, error: e)
        }
        if error is CancellationError {
            return .failure(request.requestID, .cancelled, CoreLocalization.text("已取消"), status: .cancelled)
        }
        return .failure(request.requestID, .adapterFailure, String(describing: error))
    }

    static func originTag(_ o: CallerOrigin) -> String {
        switch o {
        case .launcher: "launcher"
        case .agent(let s): "agent:\(s)"
        case .mcp(let i): "mcp:\(i)"
        }
    }
}

/// FIFO async mutex used to serialize writes across suspension points.
actor AsyncLock {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func unlock() {
        if waiters.isEmpty {
            locked = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

func withTimeout<T: Sendable>(_ limit: Duration, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await op() }
        group.addTask {
            try await Task.sleep(for: limit)
            throw ToolError(.timeout, CoreLocalization.text("操作超时"))
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw ToolError(.timeout, CoreLocalization.text("操作超时")) }
        return first
    }
}

private extension ActionRequest {
    var isSubagentRequest: Bool {
        if case .agent = origin { return requestID.contains(":sub") }
        return false
    }
}
