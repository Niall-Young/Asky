import Foundation
import Contracts
import ToolService
import os

/// One app-server per native chat runtime. All process access and turn state is
/// confined to the serial I/O queue. A tool suspends only its own turn.
final class CodexChat: @unchecked Sendable {
    enum Compatibility: Error { case legacy }
    private typealias Waiter = CheckedContinuation<NativeCompletion, Error>
    private struct Thread {
        let id: String
        let lastTurn: String
        let model: String
        let effort: ReasoningEffort?
        let tools: [JSONValue]
        let messages: [JSONValue]
    }

    private final class Turn {
        let task: String
        let session: String
        let config: RuntimeLaunchConfig
        let tools: [JSONValue]
        let messages: [JSONValue]
        var thread: String?
        var previousTurn: String?
        var received = 0
        var id: String?
        var waiter: Waiter?
        var text = ""
        var final = ""
        var pending: JSONValue?
        var queued: [JSONValue] = []
        var seen = Set<JSONValue>()
        var calls = Set<String>()
        var request: JSONValue?
        var timer: DispatchSourceTimer?
        var canCache: Bool
        var onActivity: (@Sendable () -> Void)?

        init(_ task: String, session: String, config: RuntimeLaunchConfig, messages: [JSONValue],
             tools: [JSONValue], waiter: Waiter, onActivity: (@Sendable () -> Void)? = nil) {
            self.task = task
            self.session = session
            self.config = config
            self.tools = tools
            self.messages = messages
            self.waiter = waiter
            self.onActivity = onActivity
            canCache = messages.last?["role"] == "user" && messages.allSatisfy {
                guard let text = $0["content"]?.stringValue else { return false }
                return $0["role"] == "system" || ($0["role"] != "tool" && $0["tool_calls"] == nil && !text.contains("<attachment "))
            }
        }

        func resume(_ result: Result<NativeCompletion, Error>) {
            timer?.cancel()
            timer = nil
            waiter?.resume(with: result)
            waiter = nil
        }
    }

    private let queue = DispatchQueue(label: "asky.codex.chat", qos: .userInitiated)
    private let executable: URL?
    private let controlTimeout: TimeInterval
    private let progressTimeout: TimeInterval
    // The I/O queue may be inside a synchronous initialize/config/read. Allow a
    // pending caller to withdraw its waiter before that queue becomes available.
    private final class Startup: Sendable {
        let waiter: Waiter
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        init(_ waiter: Waiter) { self.waiter = waiter }
        func cancel() {
            cancelled.withLock { $0 = true }
            waiter.resume(throwing: CancellationError())
        }
    }

    private struct Lifecycle {
        var closed = false
        var pending: [String: Startup] = [:]
        var processCancellation: OSAllocatedUnfairLock<Bool>?
    }
    private let lifecycle = OSAllocatedUnfairLock(initialState: Lifecycle())
    private var cli: LocalAIProcess?
    private var reader: DispatchSourceRead?
    private var identity: JSONValue?
    private var turns: [String: Turn] = [:]
    private var threads: [String: Thread] = [:]
    private var interrupts = Set<String>()
    private var cancelledStarts: [JSONValue: String] = [:]
    private var sequence = 100
    private var generation = 0

    init(executable: URL? = nil, controlTimeout: TimeInterval = 15, progressTimeout: TimeInterval = 120) {
        self.executable = executable
        self.controlTimeout = controlTimeout
        self.progressTimeout = progressTimeout
    }

    func complete(task: String, session: String, config: RuntimeLaunchConfig,
                  messages: [JSONValue], tools: [JSONValue], continuing: Bool = false,
                  onActivity: (@Sendable () -> Void)? = nil) async throws -> NativeCompletion {
        guard !config.model.isEmpty, !config.model.hasPrefix("-") else { throw LocalAIError.unavailable }
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                let startup = Startup(waiter)
                let registered = lifecycle.withLock { state in
                    guard !state.closed, !Task.isCancelled, state.pending[task] == nil else { return false }
                    state.pending[task] = startup
                    return true
                }
                guard registered else { startup.cancel(); return }
                queue.async {
                    guard self.lifecycle.withLock({ $0.pending[task] === startup }) else { return }
                    // Once claimed, normal queue-confined turn cancellation owns the waiter.
                    func claim() -> Bool {
                        self.lifecycle.withLock { state in
                            guard state.pending[task] === startup else { return false }
                            state.pending[task] = nil
                            return true
                        }
                    }
                    if let turn = self.turns[task] {
                        guard claim() else { return }
                        turn.onActivity = onActivity
                        self.answer(turn, messages: messages, waiter: waiter)
                        return
                    }
                    guard !continuing else {
                        if claim() { waiter.resume(throwing: LocalAIError.disconnected) }
                        return
                    }
                    if self.cli?.running != true {
                        self.reset(LocalAIError.disconnected)
                        do {
                            try self.launch(cancelled: startup.cancelled)
                        } catch {
                            if claim() { waiter.resume(throwing: error) }
                            return
                        }
                        guard claim() else { self.reset(CancellationError()); return }
                    } else if !claim() { return }
                    let turn = Turn(task, session: session, config: config, messages: messages, tools: tools, waiter: waiter, onActivity: onActivity)
                    self.turns[task] = turn
                    do {
                        try self.request(turn, "account/read", ["refreshToken": false])
                    } catch {
                        self.turns[task] = nil
                        turn.resume(.failure(error))
                    }
                }
            }
        } onCancel: { self.cancel(task) }
    }

    func cancel(_ task: String) {
        let startup = lifecycle.withLock { $0.pending.removeValue(forKey: task) }
        queue.async {
            if let turn = self.turns[task] { self.fail(turn, CancellationError()) }
        }
        startup?.cancel()
    }

    func forget(_ sessions: Set<String>? = nil) {
        queue.async {
            for (key, thread) in self.threads where sessions?.contains(key) != false {
                self.threads[key] = nil
                self.release(thread.id)
            }
            for turn in self.turns.values where sessions?.contains(turn.session) != false {
                turn.canCache = false
            }
        }
    }

    func shutdown() async {
        let pending = lifecycle.withLock { state in
            state.closed = true
            state.processCancellation?.withLock { $0 = true }
            defer { state.pending.removeAll() }
            return Array(state.pending.values)
        }
        for startup in pending { startup.cancel() }
        await withCheckedContinuation { continuation in
            queue.async {
                self.reset(CancellationError())
                continuation.resume()
            }
        }
    }

    private func launch(cancelled: OSAllocatedUnfairLock<Bool>) throws {
        guard let url = executable ?? LocalAIClient.locate(.codex) else { throw LocalAIError.missing }
        lifecycle.withLock { $0.processCancellation = cancelled }
        let process = try LocalAIProcess(url, timeout: controlTimeout, cancelled: cancelled)
        let session = try CodexSession(process, forChat: true, persistent: true)
        identity = session.identity
        guard let output = process.outputDescriptor else { throw LocalAIError.disconnected }
        let fd = dup(output)
        guard fd >= 0 else { throw LocalAIError.unavailable }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        cli = process
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let epoch = generation
        source.setEventHandler { [weak self] in self?.drain(epoch, readOutput: true) }
        source.setCancelHandler { close(fd) }
        reader = source
        source.resume()
    }

    private func reset(_ error: Error) {
        generation += 1
        reader?.cancel()
        reader = nil
        cli?.cleanup()
        cli = nil
        identity = nil
        threads.removeAll()
        interrupts.removeAll()
        cancelledStarts.removeAll()
        for turn in turns.values { turn.resume(.failure(error)) }
        turns.removeAll()
    }

    private func drain(_ epoch: Int, readOutput: Bool) {
        guard generation == epoch, let cli else { return }
        do {
            for frame in try cli.availableFrames(readOutput: readOutput) {
                guard generation == epoch else { return }
                route(frame)
            }
            if cli.outputDescriptor == nil { reset(LocalAIError.disconnected) }
        } catch { reset(error) }
    }

    private func send(_ frame: JSONValue) throws {
        guard let cli else { throw LocalAIError.disconnected }
        cli.resetDeadline()
        try cli.send(frame)
        // Large writes may have drained stdout to keep both pipes moving.
        let epoch = generation
        queue.async { self.drain(epoch, readOutput: false) }
    }

    private func arm(_ turn: Turn, _ delay: TimeInterval) {
        if turn.timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self, weak turn] in
                guard let self, let turn, self.turns[turn.task] === turn, turn.waiter != nil else { return }
                self.fail(turn, LocalAIError.timeout)
            }
            turn.timer = timer
            timer.resume()
        }
        turn.timer?.schedule(deadline: .now() + delay)
    }

    private func request(_ turn: Turn, _ method: String, _ params: JSONValue) throws {
        sequence += 1
        let id = JSONValue.number(Double(sequence))
        turn.request = id
        arm(turn, controlTimeout)
        try send(["id": id, "method": .string(method), "params": params])
    }

    private func start(_ turn: Turn, account: JSONValue) throws {
        guard account["account"]?.objectValue != nil || account["requiresOpenaiAuth"] == false else {
            reset(LocalAIError.signedOut)
            return
        }
        guard account["account"] == identity else {
            reset(LocalAIError.disconnected)
            return
        }
        if let old = threads.removeValue(forKey: turn.session) {
            if turn.canCache, old.model == turn.config.model, old.effort == turn.config.reasoningEffort,
               old.tools == turn.tools,
               turn.messages.dropLast().elementsEqual(old.messages) {
                turn.previousTurn = old.lastTurn
                try begin(turn, thread: old.id, messages: Array(turn.messages.suffix(1)))
                return
            }
            release(old.id)
        }
        guard let cli else { throw LocalAIError.disconnected }
        let instructions = turn.messages.filter { $0["role"] == "system" }
            .compactMap { $0["content"]?.stringValue }.joined(separator: "\n\n")
        try request(turn, "thread/start", [
            "model": .string(turn.config.model), "cwd": .string(cli.workspace.path),
            "sandbox": "read-only", "approvalPolicy": "untrusted", "ephemeral": true,
            "baseInstructions": .string(instructions), "dynamicTools": .array(CodexSession.toolSpecs(turn.tools))
        ])
    }

    private func begin(_ turn: Turn, thread: String, messages: [JSONValue]) throws {
        let prompt = try LocalAIPrompt(messages)
        turn.thread = thread
        var input: [JSONValue] = [["type": "text", "text": .string(prompt.text)]]
        input += prompt.images.map { ["type": "image", "url": .string($0)] }
        var params: [String: JSONValue] = ["threadId": .string(thread), "input": .array(input)]
        if let effort = turn.config.reasoningEffort { params["effort"] = .string(effort.rawValue) }
        try request(turn, "turn/start", .object(params))
    }

    private func route(_ frame: JSONValue) {
        guard let method = frame["method"]?.stringValue else {
            guard let id = frame["id"] else { return }
            guard let turn = turns.values.first(where: { $0.request == id }) else {
                // A cancelled start can still allocate an ephemeral thread or return
                // its turn ID after the host has already ended the response.
                if let thread = frame["result"]?["thread"]?["id"]?.stringValue,
                   !turns.values.contains(where: { $0.thread == thread }),
                   !threads.values.contains(where: { $0.id == thread }) {
                    release(thread)
                } else if let thread = cancelledStarts.removeValue(forKey: id), interrupts.remove(thread) != nil {
                    if let turnID = frame["result"]?["turn"]?["id"]?.stringValue { interrupt(thread, turnID) }
                    else { release(thread) }
                }
                return
            }
            turn.request = nil
            do {
                if let error = frame["error"] {
                    if turn.seen.isEmpty && (error["code"] == -32601 || error["code"] == -32602) {
                        throw Compatibility.legacy
                    }
                    throw LocalAIClient.failure(error)
                }
                guard let result = frame["result"] else { throw LocalAIError.unavailable }
                if turn.thread != nil {
                    turn.id = result["turn"]?["id"]?.stringValue ?? turn.id
                    if turn.waiter != nil { arm(turn, progressTimeout) }
                } else if let thread = result["thread"]?["id"]?.stringValue {
                    try begin(turn, thread: thread, messages: turn.messages)
                } else if result["account"] != nil || result["requiresOpenaiAuth"] != nil {
                    try start(turn, account: result)
                } else { throw LocalAIError.unavailable }
            } catch { fail(turn, error) }
            return
        }
        guard let event = frame["params"], let thread = event["threadId"]?.stringValue else {
            decline(frame)
            return
        }
        if interrupts.contains(thread) {
            if method == "turn/started", let id = event["turn"]?["id"]?.stringValue {
                interrupts.remove(thread)
                interrupt(thread, id)
            } else if method == "turn/completed" {
                interrupts.remove(thread)
                release(thread)
            }
            decline(frame)
            return
        }
        guard let turn = turns.values.first(where: { $0.thread == thread }) else { decline(frame); return }
        if let tid = event["turnId"]?.stringValue ?? event["turn"]?["id"]?.stringValue {
            if turn.previousTurn == tid { decline(frame); return }
            if let current = turn.id, current != tid { decline(frame); return }
            turn.id = tid
        }
        turn.received += frame.canonicalData().count
        guard turn.received <= 32 * 1024 * 1024 else { fail(turn, LocalAIError.tooLarge); return }
        switch method {
        case "turn/started": break
        case "item/agentMessage/delta":
            guard let part = event["delta"]?.stringValue, !part.isEmpty else { return }
            turn.text += part
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            guard event["delta"]?.stringValue?.isEmpty == false else { return }
        case "item/completed":
            guard event["item"]?["type"] == "agentMessage" else { return }
            turn.final = event["item"]?["text"]?.stringValue ?? ""
        case "item/tool/call":
            guard turn.id != nil else {
                decline(frame)
                release(thread)
                turns[turn.task] = nil
                turn.resume(.failure(Compatibility.legacy))
                return
            }
            guard let id = frame["id"], turn.seen.insert(id).inserted,
                  event["callId"]?.stringValue.map({ turn.calls.insert($0).inserted }) != false,
                  let name = event["tool"]?.stringValue,
                  turn.tools.contains(where: { $0["function"]?["name"] == .string(name) }),
                  event["arguments"]?.objectValue != nil, turn.seen.count <= 1024 else {
                decline(frame)
                fail(turn, NativeModelError.failure(.invalidToolCall))
                return
            }
            turn.canCache = false
            turn.queued.append(frame)
            deliverCall(turn)
            return
        case "turn/completed":
            guard event["turn"]?["status"] == "completed", turn.pending == nil, turn.queued.isEmpty else {
                fail(turn, LocalAIClient.failure(event["turn"]?["error"]))
                return
            }
            let response = NativeCompletion(text: turn.final.isEmpty ? turn.text : turn.final)
            if turn.canCache, let id = turn.id, !response.text.isEmpty {
                if threads.count >= 8, let key = threads.keys.first,
                   let removed = threads.removeValue(forKey: key) { release(removed.id) }
                threads[turn.session] = Thread(id: thread, lastTurn: id, model: turn.config.model,
                                               effort: turn.config.reasoningEffort, tools: turn.tools,
                                               messages: turn.messages + [response.message])
            } else { release(thread) }
            turns[turn.task] = nil
            turn.resume(.success(response))
            return
        case "error":
            if event["willRetry"] != true { fail(turn, LocalAIClient.failure(event["error"])) }
            return
        default: decline(frame); return
        }
        if turn.waiter != nil && turn.request == nil {
            turn.onActivity?()
            arm(turn, progressTimeout)
        }
    }

    private func decline(_ frame: JSONValue) {
        if let id = frame["id"] {
            try? send(["id": id, "error": ["code": -32601, "message": "Unsupported request"]])
        }
    }

    private func deliverCall(_ turn: Turn) {
        guard turn.pending == nil, !turn.queued.isEmpty, turn.waiter != nil else { return }
        let frame = turn.queued.removeFirst()
        let params = frame["params"]
        let args = params?["arguments"] ?? [:]
        turn.pending = frame["id"]
        let call: JSONValue = ["id": .string(UUID().uuidString), "type": "function",
                               "function": ["name": params?["tool"] ?? "", "arguments": .string(String(decoding: args.canonicalData(), as: UTF8.self))]]
        turn.resume(.success(NativeCompletion(text: turn.text, calls: [call])))
        turn.text = ""
        turn.final = ""
    }

    private func answer(_ turn: Turn, messages: [JSONValue], waiter: Waiter) {
        turn.waiter = waiter
        do {
            guard let id = turn.pending, let last = messages.last, last["role"] == "tool",
                  let text = last["content"]?.stringValue else { throw LocalAIError.disconnected }
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
            turn.pending = nil
            try send(["id": id, "result": ["success": .bool(value["status"] == "completed"),
                       "contentItems": [["type": "inputText", "text": .string(text)]]]])
            arm(turn, progressTimeout)
            deliverCall(turn)
        } catch { fail(turn, error) }
    }

    private func fail(_ turn: Turn, _ error: Error) {
        guard turns.removeValue(forKey: turn.task) != nil else { return }
        if let cached = threads.removeValue(forKey: turn.session) { release(cached.id) }
        turn.resume(.failure(error))
        guard let thread = turn.thread else { return }
        if let id = turn.id { interrupt(thread, id) }
        else {
            interrupts.insert(thread)
            if let request = turn.request { cancelledStarts[request] = thread }
        }
    }

    private func release(_ thread: String) {
        sequence += 1
        try? send(["id": .number(Double(sequence)), "method": "thread/unsubscribe",
                   "params": ["threadId": .string(thread)]])
    }

    private func interrupt(_ thread: String, _ id: String) {
        sequence += 1
        try? send(["id": .number(Double(sequence)), "method": "turn/interrupt",
                   "params": ["threadId": .string(thread), "turnId": .string(id)]])
        release(thread)
    }
}
