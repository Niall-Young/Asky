import Contracts
import Foundation
import os
import ToolService

/// Both adapters suspend a real tool RPC until NativeRuntime supplies its matching receipt.
protocol LocalToolChat: Sendable {
    func complete(task: String, session: String, config: RuntimeLaunchConfig, messages: [JSONValue],
                  tools: [JSONValue], continuing: Bool, delta: (@Sendable (String) -> Void)?,
                  onActivity: (@Sendable () -> Void)?) async throws -> NativeCompletion
    func cancel(_ task: String)
}

extension ClaudeChat: LocalToolChat {}

final class AntigravityChat: LocalToolChat, Sendable {
    private struct State {
        var closed = false
        var lanes: [String: Lane] = [:]
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let executable: URL?
    private let factory: AgentBridgeFactory?

    init(executable: URL? = nil, bridge: AgentBridgeFactory? = nil) {
        self.executable = executable
        factory = bridge
    }

    func complete(task: String, session: String, config: RuntimeLaunchConfig, messages: [JSONValue],
                  tools: [JSONValue], continuing: Bool = false, delta: (@Sendable (String) -> Void)? = nil,
                  onActivity: (@Sendable () -> Void)? = nil) async throws -> NativeCompletion {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                state.withLock { state in
                    guard !state.closed, !Task.isCancelled else { waiter.resume(throwing: CancellationError()); return }
                    let lane = state.lanes[session] ?? Lane()
                    state.lanes[session] = lane
                    lane.idleSince.withLock { $0 = nil }
                    let flag = lane.prepare(task)
                    lane.queue.async { [self] in
                        lane.submit(task, config, messages, tools, continuing, delta, onActivity, waiter,
                                    executable: executable, factory: factory, flag: flag)
                        prune()
                    }
                }
            }
        } onCancel: { cancel(task) }
    }

    private func prune() {
        state.withLock { state in
            let idle = state.lanes.compactMapValues { $0.idleSince.withLock { $0 } }
            for (id, _) in idle.sorted(by: { $0.value < $1.value }).dropLast(4) {
                guard let lane = state.lanes[id] else { continue }
                state.lanes[id] = nil
                lane.cancel(nil)
            }
        }
    }

    func cancel(_ task: String) {
        state.withLock { state in
            for lane in state.lanes.values { lane.cancel(task) }
        }
    }

    func forget(_ sessions: Set<String>? = nil) {
        state.withLock { state in
            for (id, lane) in state.lanes where sessions?.contains(id) != false {
                state.lanes[id] = nil
                lane.cancel(nil)
            }
        }
    }

    func shutdown() async {
        let lanes = state.withLock { state in
            state.closed = true
            defer { state.lanes.removeAll() }
            return Array(state.lanes.values)
        }
        for lane in lanes { lane.cancel(nil) }
        for lane in lanes {
            await withCheckedContinuation { done in lane.queue.async { done.resume() } }
        }
    }

    /// The subagent owns its own read-only tool loop. A single model step can return
    /// one call, but cannot execute it or keep the parent's bridge open.
    func single(config: RuntimeLaunchConfig, messages: [JSONValue], tools: [JSONValue],
                delta: @escaping @Sendable (String) -> Void, onActivity: (@Sendable () -> Void)?) async throws -> NativeCompletion {
        let id = UUID().uuidString
        do {
            let result = try await complete(task: id, session: id, config: config, messages: messages,
                                            tools: tools, delta: delta, onActivity: onActivity)
            await remove(id)
            return result
        } catch {
            await remove(id)
            throw error
        }
    }

    private func remove(_ id: String) async {
        guard let lane = state.withLock({ $0.lanes.removeValue(forKey: id) }) else { return }
        lane.cancel(nil)
        await withCheckedContinuation { done in lane.queue.async { done.resume() } }
    }
}

/// One serial queue per session so a slow ACP handshake never stalls a sibling lane.
/// The private stdio link serializes calls and applies socket backpressure during approval.
private final class Lane: @unchecked Sendable {
    typealias Waiter = CheckedContinuation<NativeCompletion, Error>
    typealias Receipt = CheckedContinuation<JSONValue, Never>
    let queue = DispatchQueue(label: "asky.antigravity.lane")
    let idleSince = OSAllocatedUnfairLock<DispatchTime?>(initialState: nil)
    private let startup = OSAllocatedUnfairLock<(String, OSAllocatedUnfairLock<Bool>)?>(initialState: nil)
    private var acp: AntigravityACP?
    private var bridge: (any AgentSessionBridge)?
    private var reader: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var generation = UUID()
    private var model = ""
    private var effort: ReasoningEffort?
    private var tools: [JSONValue] = []
    private var instructions = ""
    private var transcript: [JSONValue] = []
    private var task: String?
    private var request: JSONValue?
    private var waiter: Waiter?
    private var pending: (id: JSONValue, receipt: Receipt)?
    private var text = ""
    private var received = 0
    private var delta: (@Sendable (String) -> Void)?
    private var activity: (@Sendable () -> Void)?
    private static let interrupted: JSONValue = ["isError": true, "content": [["type": "text", "text": "Cancelled"]]]

    func prepare(_ id: String) -> OSAllocatedUnfairLock<Bool> {
        let flag = OSAllocatedUnfairLock(initialState: false)
        startup.withLock { $0 = (id, flag) }
        return flag
    }

    func cancel(_ id: String?) {
        startup.withLock { current in
            if id == nil || current?.0 == id { current?.1.withLock { $0 = true } }
        }
        queue.async { [self] in
            if id == nil || task == id { close(CancellationError()) }
        }
    }

    func submit(_ id: String, _ config: RuntimeLaunchConfig, _ messages: [JSONValue], _ tools: [JSONValue],
                _ continuing: Bool, _ delta: (@Sendable (String) -> Void)?, _ activity: (@Sendable () -> Void)?,
                _ waiter: Waiter, executable: URL?, factory: AgentBridgeFactory?, flag: OSAllocatedUnfairLock<Bool>) {
        defer { startup.withLock { if $0?.0 == id { $0 = nil } } }
        guard !flag.withLock({ $0 }) else { waiter.resume(throwing: CancellationError()); return }
        if continuing {
            guard task == id, self.waiter == nil, self.tools == tools, let pending,
                  let message = messages.last(where: { $0["role"] == "tool" }),
                  message["tool_call_id"] == pending.id, let value = message["content"]?.stringValue else {
                waiter.resume(throwing: LocalAIError.disconnected)
                if task == id { close(LocalAIError.disconnected) }
                return
            }
            self.waiter = waiter
            self.delta = delta
            self.activity = activity
            self.pending = nil
            transcript.append(message)
            arm(120)
            let status = (try? JSONDecoder().decode(JSONValue.self, from: Data(value.utf8)))?["status"]?.stringValue ?? ""
            pending.receipt.resume(returning: [
                "content": [["type": "text", "text": .string(value)]],
                "isError": .bool(["failed", "rejected", "cancelled", "pendingVerification"].contains(status))
            ])
            return
        }
        guard task == nil else { waiter.resume(throwing: LocalAIError.unavailable); return }
        do {
            let prompt = try LocalAIPrompt(messages, model: config.model)
            guard prompt.images.isEmpty else { throw NativeModelError.failure(.unsupportedImage) }
            let history = messages.filter { $0["role"] != "system" }
            let warm = acp?.cli.running == true && model == config.model && effort == config.reasoningEffort
                && self.tools == tools && instructions == prompt.instructions && !transcript.isEmpty
                && history.dropLast().elementsEqual(transcript) && history.last?["role"] == "user"
            if !warm { close(CancellationError()) }
            idleSince.withLock { $0 = nil }
            task = id
            self.waiter = waiter
            self.delta = delta
            self.activity = activity
            transcript = history
            received = 0
            if !warm {
                model = config.model
                effort = config.reasoningEffort
                self.tools = tools
                instructions = prompt.instructions
                try start(config, executable: executable, factory: factory, flag: flag)
            }
            guard let acp else { throw LocalAIError.disconnected }
            let input = warm ? try LocalAIPrompt(Array(history.suffix(1))).text : prompt.text
            let body = (!warm && !instructions.isEmpty ? instructions + "\n\n" : "") + "Asky:\n" + input
            request = try acp.send("session/prompt", ["sessionId": acp.session, "prompt": [["type": "text", "text": .string(body)]]])
            arm(120)
            drain(acp, read: false)
        } catch {
            let failure = error is DecodingError ? NativeModelError.failure(.malformedResponse) : error
            if self.waiter == nil { waiter.resume(throwing: failure) }
            close(failure)
        }
    }

    private func start(_ config: RuntimeLaunchConfig, executable: URL?, factory: AgentBridgeFactory?,
                       flag: OSAllocatedUnfairLock<Bool>) throws {
        guard let url = executable ?? LocalAIClient.locate(.antigravity) else { throw LocalAIError.missing }
        let cli = try LocalAIProcess(url, timeout: 20, cancelled: flag)
        let acp = AntigravityACP(cli)
        self.acp = acp
        let epoch = generation
        if !tools.isEmpty {
            guard let factory else { throw LocalAIError.unavailable }
            bridge = try factory(tools) { [weak self] name, args in
                guard let self else { return Lane.interrupted }
                return await withCheckedContinuation { receipt in
                    self.queue.async { self.call(epoch, name, args, receipt) }
                }
            }
        }
        try acp.start(config, server: bridge?.server)
        guard let fd = cli.outputDescriptor else { throw LocalAIError.disconnected }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, generation == epoch, let current = self.acp else { return }
            drain(current, read: true)
        }
        reader = source
        source.activate()
    }

    private func call(_ epoch: UUID, _ name: String, _ args: JSONValue, _ receipt: Receipt) {
        guard epoch == generation, request != nil, pending == nil, let waiter,
              args.objectValue != nil, tools.contains(where: { $0["function"]?["name"] == .string(name) }) else {
            receipt.resume(returning: Self.interrupted)
            return
        }
        let id = JSONValue.string(UUID().uuidString)
        let call: JSONValue = ["id": id, "type": "function", "function": [
            "name": .string(name), "arguments": .string(String(decoding: args.canonicalData(), as: UTF8.self))
        ]]
        let result = NativeCompletion(text: text, calls: [call], rawFinishReason: "tool_calls")
        transcript.append(result.message)
        pending = (id, receipt)
        self.waiter = nil
        text = ""
        arm(590)
        waiter.resume(returning: result)
    }

    private func drain(_ acp: AntigravityACP, read: Bool) {
        do {
            for frame in try acp.cli.availableFrames(readOutput: read) {
                received += frame.canonicalData().count
                guard received <= 32 * 1024 * 1024 else { throw LocalAIError.tooLarge }
                if try acp.handleRequest(frame, active: request != nil) { continue }
                if frame["method"] == "session/update", let params = frame["params"],
                   params["sessionId"] == acp.session, let update = params["update"] {
                    if update["sessionUpdate"] == "config_option_update" {
                        try acp.validate(update["configOptions"]?.arrayValue ?? [])
                    }
                    guard request != nil, pending == nil else { continue }
                    arm(120)
                    activity?()
                    if update["sessionUpdate"] == "agent_message_chunk", update["content"]?["type"] == "text",
                       let part = update["content"]?["text"]?.stringValue {
                        text += part
                        delta?(part)
                    }
                } else if let request, frame["id"] == request, frame["method"] == nil {
                    try finish(AntigravityACP.result(frame))
                }
            }
            if acp.cli.outputDescriptor == nil { close(LocalAIError.disconnected) }
        } catch { close(error) }
    }

    private func finish(_ result: JSONValue) throws {
        guard pending == nil, let waiter else { throw LocalAIError.disconnected }
        let reason: String
        switch result["stopReason"] {
        case "end_turn": reason = "stop"
        case "max_tokens": reason = "length"
        case "max_turn_requests": throw NativeModelError.failure(.toolRoundLimit)
        case "refusal": throw NativeModelError.failure(.contentFiltered)
        case "cancelled": throw CancellationError()
        default: throw NativeModelError.failure(.malformedResponse)
        }
        guard !text.isEmpty else { throw NativeModelError.failure(.emptyResponse) }
        let completion = NativeCompletion(text: text, rawFinishReason: reason)
        transcript.append(completion.message)
        clearTurn()
        arm(300)
        waiter.resume(returning: completion)
    }

    private func arm(_ seconds: Int) {
        if timer == nil {
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.setEventHandler { [weak self] in self?.close(LocalAIError.timeout) }
            timer = source
            source.activate()
        }
        timer?.schedule(deadline: .now() + .seconds(seconds))
    }

    private func clearTurn() {
        task = nil
        request = nil
        waiter = nil
        activity = nil
        delta = nil
        text = ""
        idleSince.withLock { $0 = .now() }
    }

    private func close(_ error: Error) {
        generation = UUID()
        timer?.cancel()
        timer = nil
        reader?.cancel()
        reader = nil
        pending?.receipt.resume(returning: Self.interrupted)
        pending = nil
        bridge?.stop()
        bridge = nil
        acp?.close(cancel: request != nil)
        acp = nil
        transcript.removeAll()
        let abandoned = waiter
        clearTurn()
        abandoned?.resume(throwing: error)
    }
}
