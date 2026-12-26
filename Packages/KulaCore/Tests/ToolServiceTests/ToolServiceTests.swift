import Testing
import Foundation
import os
import Contracts
import LocalStore
@testable import ToolService

final class FakeAdapter: ToolAdapter, @unchecked Sendable {
    let definition: ToolDefinition
    let executions = OSAllocatedUnfairLock(initialState: 0)
    let delay: Duration
    let verify: Bool
    init(_ name: String, effect: ToolEffect = .write, kind: WriteKind? = .create,
         rule: ConfirmationRule = .createDirectOtherwiseConfirm, source: DataSourceID = .calendar,
         external: Bool = true, agent: Bool = true, delay: Duration = .zero, verify: Bool = true) {
        definition = ToolDefinition(name: name, summary: name, source: source, effect: effect,
                                    writeKind: effect == .write ? kind : nil, confirmation: effect == .read ? .never : rule,
                                    externallyExposable: external, agentExposable: agent)
        self.delay = delay
        self.verify = verify
    }
    var count: Int { executions.withLock { $0 } }
    func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        if a["fail"] != nil { throw ToolError(.ambiguousTarget, "choose") }
        return ConfirmationPreview(target: "T", changes: ["c"])
    }
    func execute(_ a: JSONValue) async throws -> AdapterOutput {
        executions.withLock { $0 += 1 }
        if delay > .zero { try await Task.sleep(for: delay) }
        return AdapterOutput(output: ["ok": true], targets: [TargetRef(kind: "x", identifier: "1")])
    }
    func readback(_ a: JSONValue, output: AdapterOutput?) async -> JSONValue? { verify ? ["ok": true] : nil }
}

private struct IdempotentCreate: ToolAdapter {
    let base: FakeAdapter
    var definition: ToolDefinition { base.definition }
    var deduplicatesArguments: Bool { true }
    func execute(_ arguments: JSONValue) async throws -> AdapterOutput { try await base.execute(arguments) }
}

final class Presenter: @unchecked Sendable {
    let calls = OSAllocatedUnfairLock<[ConfirmationRequest]>(initialState: [])
    let decision: ConfirmationDecision
    let onAsk: @Sendable () -> Void
    init(_ d: ConfirmationDecision, onAsk: @escaping @Sendable () -> Void = {}) { decision = d; self.onAsk = onAsk }
    var count: Int { calls.withLock { $0.count } }
    var fn: ConfirmationPresenter {
        { req in self.calls.withLock { $0.append(req) }; self.onAsk(); return self.decision }
    }
}

final class PolicyBox: Sendable {
    let m: OSAllocatedUnfairLock<PolicySnapshot>
    init(_ p: PolicySnapshot) { m = OSAllocatedUnfairLock(initialState: p) }
    var value: PolicySnapshot { m.withLock { $0 } }
}

func makeService(_ presenter: Presenter, policy: PolicyBox = PolicyBox(PolicySnapshot(enabledSources: Set(DataSourceID.allCases))),
                 timeout: Duration = .seconds(5)) throws -> ToolService {
    let store = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
    return ToolService(store: store, policy: { policy.value }, presenter: presenter.fn, timeout: timeout)
}

func req(_ tool: String, _ args: JSONValue = ["title": "x"], origin: CallerOrigin = .launcher,
         intent: UserIntent = .explicitRequest, id: String = UUID().uuidString) -> ActionRequest {
    ActionRequest(requestID: id, tool: tool, arguments: args, origin: origin, intent: intent)
}

@Suite struct ToolServiceTests {
    @Test(arguments: [ApprovalMode.autoReview, .fullAccess])
    func subagentNeverPromptsOrExecutesWrites(mode: ApprovalMode) async throws {
        struct GatedRead: ToolAdapter {
            let definition = ToolDefinition(name: "gated", summary: "", source: .calendar,
                effect: .read, confirmation: .always, externallyExposable: false)
            func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
                Issue.record("Preview should be unreachable")
                return ConfirmationPreview(target: "", changes: [])
            }
            func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
                Issue.record("Gated read executed")
                return AdapterOutput(output: [:])
            }
        }
        let presenter = Presenter(.approved)
        let store = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let authorizations = OSAllocatedUnfairLock(initialState: [Bool]())
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: [.calendar], approvalMode: mode) },
            presenter: presenter.fn, authorize: { _, _ in
                authorizations.withLock { $0.append(SystemPermissions.allowPrompts) }
            })
        let origin = CallerOrigin.agent(sessionID: "test")
        await service.register(GatedRead())
        for tool in [FakeAdapter("calendar_delete_event", kind: .delete, rule: .always),
                     FakeAdapter("soul_update", rule: .never), FakeAdapter("research_subtask", effect: .read)] {
            await service.register(tool)
            let result = await service.submit(req(tool.definition.name, origin: origin, id: "p:sub1_" + tool.definition.name))
            #expect(result.status == .rejected && result.error?.code == .permissionDenied)
            #expect(tool.count == 0)
        }
        #expect(await service.submit(req("gated", origin: origin, id: "p:sub1_4")).status == .rejected)
        #expect(authorizations.withLock { $0.isEmpty })
        await service.register(FakeAdapter("read", effect: .read))
        #expect(await service.submit(req("read", origin: origin, id: "p:sub1_5")).status == .completed)
        #expect(await service.submit(req("read", origin: origin, id: "p:2")).status == .completed)
        #expect(authorizations.withLock { $0 } == [false, true])
        #expect(presenter.count == 0)
    }

    @Test func displayClientConsumesRetainedNewResult() {
        weak var weakClient: NSObject?
        autoreleasepool {
            let client = DisplayFeatureBridge.makeClient(NSObject.self)
            weakClient = client
            #expect(weakClient != nil)
        }
        #expect(weakClient == nil)
    }

    @Test func explicitCreateRunsWithoutConfirmation() async throws {
        let pres = Presenter(.approved)
        let svc = try makeService(pres)
        let a = FakeAdapter("create")
        await svc.register(a)
        let r = await svc.submit(req("create"))
        #expect(r.status == .completed && r.readback != nil)
        #expect(pres.count == 0 && a.count == 1)
    }

    @Test func modifyRequiresConfirmationAndRejectionDoesNotExecute() async throws {
        let pres = Presenter(.rejected)
        let svc = try makeService(pres)
        let a = FakeAdapter("modify", kind: .modify)
        await svc.register(a)
        let r = await svc.submit(req("modify"))
        #expect(r.status == .rejected && r.error?.code == .userRejected)
        #expect(pres.count == 1 && a.count == 0)
    }

    @Test func fullAccessSkipsAgentConfirmationAndSuggestion() async throws {
        let pres = Presenter(.rejected)
        let svc = try makeService(pres, policy: PolicyBox(PolicySnapshot(enabledSources: Set(DataSourceID.allCases),
                                                                         approvalMode: .fullAccess)))
        let a = FakeAdapter("delete", kind: .delete, rule: .always)
        await svc.register(a)
        let agent = CallerOrigin.agent(sessionID: "s")
        #expect(await svc.submit(req("delete", origin: agent)).status == .completed)
        #expect(await svc.submit(req("delete", ["title": "y"], origin: agent, intent: .aiSuggested)).status == .completed)
        #expect(pres.count == 0 && a.count == 2)
    }

    @Test func fullAccessDoesNotApplyOutsideAgent() async throws {
        let pres = Presenter(.rejected)
        let inst = MCPInstance(id: "i", name: "c", enabled: true, readOnly: false, sources: [.calendar])
        let svc = try makeService(pres, policy: PolicyBox(PolicySnapshot(enabledSources: [.calendar], mcpInstances: ["i": inst],
                                                                         approvalMode: .fullAccess)))
        let a = FakeAdapter("delete", kind: .delete, rule: .always)
        await svc.register(a)
        #expect(await svc.submit(req("delete", origin: .launcher)).status == .rejected)
        #expect(await svc.submit(req("delete", ["title": "y"], origin: .mcp(instanceID: "i"))).status == .rejected)
        #expect(pres.count == 2 && a.count == 0)
    }

    @Test func autoReviewStillConfirmsAgentDeletes() async throws {
        let pres = Presenter(.rejected)
        let svc = try makeService(pres)
        let a = FakeAdapter("delete", kind: .delete, rule: .always)
        await svc.register(a)
        #expect(await svc.submit(req("delete", origin: .agent(sessionID: "s"))).status == .rejected)
        #expect(pres.count == 1 && a.count == 0)
    }

    @Test func forgedConfirmationIsIgnoredForMCP() async throws {
        let pres = Presenter(.rejected)
        let inst = MCPInstance(id: "i", name: "c", enabled: true, readOnly: false, sources: [.calendar])
        let svc = try makeService(pres, policy: PolicyBox(PolicySnapshot(enabledSources: [.calendar], mcpInstances: ["i": inst])))
        let a = FakeAdapter("create")
        await svc.register(a)
        let r = await svc.submit(req("create", ["title": "x", "confirmed": true], origin: .mcp(instanceID: "i")))
        #expect(pres.count == 1)          // MCP creates always confirm
        #expect(r.status == .rejected && a.count == 0)
    }

    @Test func mcpPolicyChecks() async throws {
        let ro = MCPInstance(id: "ro", name: "r", enabled: true, readOnly: true, sources: [.calendar])
        let off = MCPInstance(id: "off", name: "o", enabled: false, readOnly: false, sources: [.calendar])
        let svc = try makeService(Presenter(.approved),
                                  policy: PolicyBox(PolicySnapshot(enabledSources: [.calendar, .memory], mcpInstances: ["ro": ro, "off": off])))
        await svc.register(FakeAdapter("w"))
        await svc.register(FakeAdapter("r", effect: .read))
        await svc.register(FakeAdapter("mem", effect: .read, source: .memory, external: false))
        #expect(await svc.submit(req("w", origin: .mcp(instanceID: "ro"))).error?.code == .permissionDenied)
        #expect(await svc.submit(req("r", origin: .mcp(instanceID: "ro"))).status == .completed)
        #expect(await svc.submit(req("r", origin: .mcp(instanceID: "off"))).error?.code == .permissionDenied)
        #expect(await svc.submit(req("r", origin: .mcp(instanceID: "ghost"))).error?.code == .permissionDenied)
        #expect(await svc.submit(req("mem", origin: .mcp(instanceID: "ro"))).error?.code == .notExposed)
        #expect(await svc.definitions(for: .mcp(instanceID: "ro")).map(\.name) == ["r"])
    }

    @Test func cancellingChromeLeavesOtherSourcesRunning() async throws {
        let service = try makeService(Presenter(.approved))
        let browser = FakeAdapter("tabs", effect: .read, source: .chrome, delay: .seconds(3))
        await service.register(browser)
        await service.register(FakeAdapter("events", effect: .read, delay: .milliseconds(120)))
        async let tabs = service.submit(req("tabs", origin: .agent(sessionID: "test")))
        async let events = service.submit(req("events"))
        for _ in 0..<200 where browser.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(browser.count == 1)
        await service.cancelRequests(for: .chrome)
        let results = await (tabs, events)
        #expect(results.0.error?.code == .cancelled)
        #expect(results.1.status == .completed)
    }

    @Test func disabledSourceAndUnknownTool() async throws {
        let svc = try makeService(Presenter(.approved), policy: PolicyBox(PolicySnapshot(enabledSources: [])))
        await svc.register(FakeAdapter("r", effect: .read))
        #expect(await svc.submit(req("r")).error?.code == .sourceDisabled)
        #expect(await svc.submit(req("nope")).error?.code == .unknownTool)
    }

    @Test func revocationDuringConfirmationBlocksExecution() async throws {
        let policy = PolicyBox(PolicySnapshot(enabledSources: [.calendar]))
        let pres = Presenter(.approved, onAsk: { policy.m.withLock { $0.enabledSources = [] } })
        let svc = try makeService(pres, policy: policy)
        let a = FakeAdapter("del", kind: .delete, rule: .always)
        await svc.register(a)
        let r = await svc.submit(req("del"))
        #expect(r.status == .rejected && r.error?.code == .sourceDisabled && a.count == 0)
    }

    @Test func aiSuggestedReturnsSuggestionWithoutExecuting() async throws {
        let pres = Presenter(.approved)
        let svc = try makeService(pres)
        let a = FakeAdapter("create")
        await svc.register(a)
        let r = await svc.submit(req("create", origin: .agent(sessionID: "s"), intent: .aiSuggested))
        #expect(r.status == .suggestion && r.confirmation?.target == "T")
        #expect(a.count == 0 && pres.count == 0)
    }

    @Test func dedupesSameRequestIDAndSameDigest() async throws {
        let svc = try makeService(Presenter(.approved))
        let a = FakeAdapter("create")
        await svc.register(IdempotentCreate(base: a))
        let r1 = await svc.submit(req("create", id: "same"))
        let r2 = await svc.submit(req("create", id: "same"))
        let r3 = await svc.submit(req("create", id: "other"))
        #expect(r1.status == .completed && r2 == r1)
        #expect(r3.status == .completed && r3.requestID == "other")
        #expect(a.count == 1)
    }

    @Test func repeatsStatefulWritesByDefault() async throws {
        let svc = try makeService(Presenter(.approved))
        let toggle = FakeAdapter("toggle", kind: .modify)
        await svc.register(toggle)
        for _ in 0..<2 {
            #expect(await svc.submit(req("toggle")).status == .completed)
        }
        #expect(toggle.count == 2)
    }

    @Test func cachedCreatesRequireConfirmationAndAreScopedToTheCaller() async throws {
        let presenter = Presenter(.approved)
        let instance = MCPInstance(id: "i", name: "c", enabled: true, readOnly: false, sources: [.calendar])
        let svc = try makeService(presenter, policy: PolicyBox(.init(enabledSources: [.calendar], mcpInstances: ["i": instance])))
        let create = FakeAdapter("create")
        await svc.register(IdempotentCreate(base: create))
        let external = CallerOrigin.mcp(instanceID: "i")
        #expect(await svc.submit(req("create", id: "local")).status == .completed)
        #expect(await svc.submit(req("create", origin: external, id: "local")).status == .rejected)
        for _ in 0..<2 {
            #expect(await svc.submit(req("create", origin: external)).status == .completed)
        }
        #expect(presenter.count == 2)
        #expect(create.count == 2)
    }

    @Test func previewErrorSurfacesWithoutExecuting() async throws {
        let svc = try makeService(Presenter(.approved))
        let a = FakeAdapter("create")
        await svc.register(a)
        let r = await svc.submit(req("create", ["fail": true]))
        #expect(r.error?.code == .ambiguousTarget && a.count == 0)
    }

    @Test func timeoutReadsBackOrMarksPendingVerification() async throws {
        let svc = try makeService(Presenter(.approved), timeout: .milliseconds(50))
        await svc.register(FakeAdapter("slowOK", delay: .seconds(2), verify: true))
        await svc.register(FakeAdapter("slowUnknown", delay: .seconds(2), verify: false))
        #expect(await svc.submit(req("slowOK")).status == .completed)
        let r = await svc.submit(req("slowUnknown"))
        #expect(r.status == .pendingVerification && r.error?.code == .timeout)
    }

    @Test func writesAreSerialized() async throws {
        let svc = try makeService(Presenter(.approved))
        let a = ConcurrencyProbe()
        await svc.register(a)
        await withTaskGroup(of: Void.self) { g in
            for i in 0..<6 { g.addTask { _ = await svc.submit(req("probe", ["n": .number(Double(i))])) } }
        }
        #expect(a.peak == 1)
    }

    @Test func independentSourcesAndPluginsWriteConcurrentlyWhileSameChannelSerializes() async throws {
        let svc = try makeService(Presenter(.approved))
        let pluginAlphaA = ChannelProbe(name: "plugin_alpha__create", source: .plugins, hold: .milliseconds(120))
        let pluginAlphaB = ChannelProbe(name: "plugin_alpha__update", source: .plugins, hold: .milliseconds(40), sharedCounter: pluginAlphaA.channelState)
        let pluginBeta = ChannelProbe(name: "plugin_beta__create", source: .plugins, hold: .milliseconds(120))
        let memoryWrite = ChannelProbe(name: "memory_save", source: .memory, hold: .milliseconds(120))
        await svc.register(pluginAlphaA)
        await svc.register(pluginAlphaB)
        await svc.register(pluginBeta)
        await svc.register(memoryWrite)

        let globalActive = OSAllocatedUnfairLock(initialState: (cur: 0, peak: 0))
        for probe in [pluginAlphaA, pluginBeta, memoryWrite] {
            probe.onEnter = { globalActive.withLock { $0.cur += 1; $0.peak = max($0.peak, $0.cur) } }
            probe.onLeave = { globalActive.withLock { $0.cur -= 1 } }
        }

        await withTaskGroup(of: Void.self) { g in
            g.addTask { _ = await svc.submit(req("plugin_alpha__create", ["k": "1"])) }
            g.addTask { _ = await svc.submit(req("plugin_alpha__update", ["k": "2"])) }
            g.addTask { _ = await svc.submit(req("plugin_beta__create", ["k": "3"])) }
            g.addTask { _ = await svc.submit(req("memory_save", ["k": "4"])) }
        }

        // Same plugin (`alpha`) never overlaps with itself, while `beta` and `memory` run concurrently instead of waiting in one global queue.
        #expect(pluginAlphaA.channelPeak == 1)
        #expect(globalActive.withLock { $0.peak } >= 2)
    }
}

final class ChannelProbe: ToolAdapter, @unchecked Sendable {
    let definition: ToolDefinition
    let hold: Duration
    let channelState: OSAllocatedUnfairLock<(cur: Int, peak: Int)>
    var onEnter: (@Sendable () -> Void)?
    var onLeave: (@Sendable () -> Void)?

    init(name: String, source: DataSourceID, hold: Duration,
         sharedCounter: OSAllocatedUnfairLock<(cur: Int, peak: Int)> = .init(initialState: (0, 0))) {
        definition = ToolDefinition(name: name, summary: name, source: source, effect: .write,
                                    writeKind: .create, confirmation: .createDirectOtherwiseConfirm,
                                    externallyExposable: false)
        self.hold = hold
        self.channelState = sharedCounter
    }

    var channelPeak: Int { channelState.withLock { $0.peak } }

    func execute(_ a: JSONValue) async throws -> AdapterOutput {
        channelState.withLock { $0.cur += 1; $0.peak = max($0.peak, $0.cur) }
        onEnter?()
        try await Task.sleep(for: hold)
        onLeave?()
        channelState.withLock { $0.cur -= 1 }
        return AdapterOutput(output: ["ok": true])
    }
}

final class ConcurrencyProbe: ToolAdapter, @unchecked Sendable {
    let definition = ToolDefinition(name: "probe", summary: "p", source: .calendar, effect: .write, writeKind: .create,
                                     confirmation: .createDirectOtherwiseConfirm, externallyExposable: false)
    let state = OSAllocatedUnfairLock(initialState: (cur: 0, peak: 0))
    var peak: Int { state.withLock { $0.peak } }
    func execute(_ a: JSONValue) async throws -> AdapterOutput {
        state.withLock { $0.cur += 1; $0.peak = max($0.peak, $0.cur) }
        try await Task.sleep(for: .milliseconds(20))
        state.withLock { $0.cur -= 1 }
        return AdapterOutput(output: nil)
    }
}


@Suite struct PermissionGateTests {
    @Test func deniedPermissionPreventsPreviewAndExecution() async throws {
        let store = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let presenter = Presenter(.approved)
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: [.calendar]) },
                                  presenter: presenter.fn, authorize: { _, _ in
            throw ToolError(.permissionDenied, "denied")
        })
        let adapter = FakeAdapter("modify", kind: .modify)
        await service.register(adapter)
        let result = await service.submit(req("modify"))
        #expect(result.error?.code == .permissionDenied)
        #expect(adapter.count == 0 && presenter.count == 0)
    }

    @Test func disabledSourceDoesNotRequestSystemPermission() async throws {
        let store = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let called = OSAllocatedUnfairLock(initialState: false)
        let service = ToolService(store: store, policy: { PolicySnapshot(enabledSources: []) },
                                  presenter: Presenter(.approved).fn, authorize: { _, _ in
            called.withLock { $0 = true }
        })
        await service.register(FakeAdapter("read", effect: .read))
        #expect(await service.submit(req("read")).error?.code == .sourceDisabled)
        #expect(!called.withLock { $0 })
    }

    @Test func revocationWhileRequestingPermissionBlocksRead() async throws {
        let store = try LocalStore(inMemoryWithRoot: FileManager.default.temporaryDirectory)
        let policy = PolicyBox(PolicySnapshot(enabledSources: [.calendar]))
        let service = ToolService(store: store, policy: { policy.value },
                                  presenter: Presenter(.approved).fn, authorize: { _, _ in
            policy.m.withLock { $0.enabledSources = [] }
        })
        let adapter = FakeAdapter("read", effect: .read)
        await service.register(adapter)
        #expect(await service.submit(req("read")).error?.code == .sourceDisabled)
        #expect(adapter.count == 0)
    }
}

@Suite struct ToolExecutionProgressTests {
    @Test func stopBeforeApprovalPreventsExecution() async throws {
        let progress = ToolExecutionProgress(assumeWriting: false)
        let service = try makeService(Presenter(.approved) {
            #expect(progress.stop(requestID: "before").status == .cancelled)
        })
        let adapter = FakeAdapter("update", kind: .modify, rule: .always)
        await service.register(adapter)
        let result = await ToolExecutionProgress.$current.withValue(progress) {
            await service.submit(req("update", id: "before"))
        }
        #expect(result.status == .cancelled)
        #expect(adapter.count == 0)
    }

    @Test func interruptionIsUncertainOnlyUntilReadback() async throws {
        let progress = ToolExecutionProgress(assumeWriting: false)
        let service = try makeService(Presenter(.approved))
        let adapter = FakeAdapter("create", delay: .seconds(10))
        await service.register(adapter)
        let task = Task {
            await ToolExecutionProgress.$current.withValue(progress) {
                await service.submit(req("create", id: "during"))
            }
        }
        for _ in 0..<400 where adapter.count == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(adapter.count == 1)
        #expect(progress.stop(requestID: "during").status == .pendingVerification)
        task.cancel()
        #expect(await task.value.status == .completed)
        #expect(progress.stop(requestID: "during").readback == ["ok": true])
        #expect(adapter.count == 1)
    }
}

@Suite struct InterruptedSessionTests {
    @Test func lateReadbackBelongsOnlyToOriginalSession() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = ExecutionStore(try LocalStore(inMemoryWithRoot: root))
        let storage = AgentSessionStorage(root: root, executions: ledger)
        let call: JSONValue = ["id":"c", "function":["name":"calendar_create_event"]]
        let unknown: JSONValue = ["role":"tool", "tool_call_id":"c",
                                  "content": "{\"requestID\":\"t:1\",\"status\":\"pendingVerification\"}"]
        for session in ["original", "other"] {
            _ = try await storage.save(sessionID: session, messages: [["role":"assistant", "tool_calls": [call]], unknown])
        }
        let result = ExecutionResult(requestID: "t:1", status: .completed, readback: ["id":"event-1"])
        try ledger.upsert(ExecutionRecord(requestID: result.requestID, tool: "calendar_create_event",
            argumentsDigest: "digest", origin: "agent:original", taskID: "t", status: .completed,
            result: result, createdAt: Date(), updatedAt: Date()))
        let original = try await storage.load(sessionID: "original", legacyPath: nil)
        #expect(original.last?["content"]?.stringValue?.contains("event-1") == true)
        let other = try await storage.load(sessionID: "other", legacyPath: nil)
        #expect(other.last == unknown)
    }
}
