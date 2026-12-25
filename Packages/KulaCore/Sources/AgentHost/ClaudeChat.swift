import Foundation
import Contracts
import ToolService
import os

/// Persistent Claude Code CLI session manager aligned with `CodexChat`.
///
/// All process I/O and turn state are confined to a dedicated serial GCD queue using
/// non-blocking `DispatchSourceRead` (obeying E27) and `LocalAIProcess` / `PluginProcessTree`
/// process-group teardown (obeying E29).
///
/// Within one long-lived `claude` process, `control_request` (`tools/call`) frames are
/// suspended and handed to `AgentHost`/`ToolService` (preserving Asky's full permission &
/// confirmation flow), then answered back to the same process stdin via `control_response`.
/// Warm processes are reused across consecutive turns until `idleTimeout` expires or
/// context compaction / configuration changes trigger an automatic session rebuild.
final class ClaudeChat: @unchecked Sendable {
    private typealias Waiter = CheckedContinuation<NativeCompletion, Error>

    private struct PendingToolCall {
        let controlRequestID: JSONValue
        let rpcID: JSONValue
        let callID: String
        let toolName: String
        let arguments: JSONValue
    }

    private final class SessionSlot {
        let sessionID: String
        var cli: LocalAIProcess
        var reader: DispatchSourceRead?
        var idleTimer: DispatchSourceTimer?
        var model: String
        var effort: ReasoningEffort?
        var instructions: String
        var tools: [JSONValue]
        var lastTranscript: [JSONValue]
        var epoch: Int

        init(
            sessionID: String,
            cli: LocalAIProcess,
            model: String,
            effort: ReasoningEffort?,
            instructions: String,
            tools: [JSONValue],
            epoch: Int
        ) {
            self.sessionID = sessionID
            self.cli = cli
            self.model = model
            self.effort = effort
            self.instructions = instructions
            self.tools = tools
            self.lastTranscript = []
            self.epoch = epoch
        }

        func cancelTimers() {
            idleTimer?.cancel()
            idleTimer = nil
        }

        func teardown() {
            cancelTimers()
            reader?.cancel()
            reader = nil
            cli.cleanup()
        }
    }

    private final class Turn {
        let task: String
        let session: String
        let config: RuntimeLaunchConfig
        let tools: [JSONValue]
        let messages: [JSONValue]
        var waiter: Waiter?
        var delta: (@Sendable (String) -> Void)?
        var onActivity: (@Sendable () -> Void)?
        var text = ""
        var received = 0
        var pending: PendingToolCall?
        var queued: [PendingToolCall] = []
        var toolTranscript: [JSONValue] = []
        var timer: DispatchSourceTimer?
        var canReuseAfterCompletion = true

        init(
            task: String,
            session: String,
            config: RuntimeLaunchConfig,
            messages: [JSONValue],
            tools: [JSONValue],
            waiter: Waiter,
            delta: (@Sendable (String) -> Void)?,
            onActivity: (@Sendable () -> Void)?
        ) {
            self.task = task
            self.session = session
            self.config = config
            self.messages = messages
            self.tools = tools
            self.waiter = waiter
            self.delta = delta
            self.onActivity = onActivity
        }

        func resume(_ result: Result<NativeCompletion, Error>) {
            timer?.cancel()
            timer = nil
            waiter?.resume(with: result)
            waiter = nil
        }
    }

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
        var activeCancellations: [String: OSAllocatedUnfairLock<Bool>] = [:]
    }

    private let queue = DispatchQueue(label: "asky.claude.chat", qos: .userInitiated)
    private let executable: URL?
    private let controlTimeout: TimeInterval
    private let progressTimeout: TimeInterval
    private let idleTimeout: TimeInterval
    private let maxWarmSessions = 4
    private let lifecycle = OSAllocatedUnfairLock(initialState: Lifecycle())

    private var slots: [String: SessionSlot] = [:]
    private var slotOrder: [String] = []
    private var turns: [String: Turn] = [:]
    private var generation = 0

    init(
        executable: URL? = nil,
        controlTimeout: TimeInterval = 20,
        progressTimeout: TimeInterval = 120,
        idleTimeout: TimeInterval = 300
    ) {
        self.executable = executable
        self.controlTimeout = controlTimeout
        self.progressTimeout = progressTimeout
        self.idleTimeout = idleTimeout
    }

    func complete(
        task: String,
        session: String,
        config: RuntimeLaunchConfig,
        messages: [JSONValue],
        tools: [JSONValue],
        continuing: Bool = false,
        delta: (@Sendable (String) -> Void)? = nil,
        onActivity: (@Sendable () -> Void)? = nil
    ) async throws -> NativeCompletion {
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
                    func claim() -> Bool {
                        self.lifecycle.withLock { state in
                            guard state.pending[task] === startup else { return false }
                            state.pending[task] = nil
                            return true
                        }
                    }

                    if let turn = self.turns[task] {
                        guard claim() else { return }
                        turn.delta = delta
                        turn.onActivity = onActivity
                        self.answer(turn, messages: messages, waiter: waiter)
                        return
                    }

                    guard !continuing else {
                        if claim() { waiter.resume(throwing: LocalAIError.disconnected) }
                        return
                    }

                    guard claim() else { return }
                    let turn = Turn(
                        task: task,
                        session: session,
                        config: config,
                        messages: messages,
                        tools: tools,
                        waiter: waiter,
                        delta: delta,
                        onActivity: onActivity
                    )
                    self.turns[task] = turn
                    self.startTurn(turn, cancelled: startup.cancelled)
                }
            }
        } onCancel: {
            self.cancel(task)
        }
    }

    func cancel(_ task: String) {
        let startup = lifecycle.withLock { $0.pending.removeValue(forKey: task) }
        queue.async {
            if let turn = self.turns[task] {
                self.fail(turn, CancellationError(), dropSession: true)
            }
        }
        startup?.cancel()
    }

    /// Invalidates cached warm processes for the given sessions (or all sessions when `nil`),
    /// e.g. after context compaction or conversation deletion.
    func forget(_ sessions: Set<String>? = nil) {
        queue.async {
            for (sid, slot) in self.slots where sessions?.contains(sid) != false {
                // Only tear down immediately if no turn is currently running on that slot;
                // an active turn is marked non-reusable so it rebuilds cleanly on next turn.
                if let activeTurn = self.turns.values.first(where: { $0.session == sid }) {
                    activeTurn.canReuseAfterCompletion = false
                } else {
                    slot.teardown()
                    self.slots.removeValue(forKey: sid)
                    self.slotOrder.removeAll { $0 == sid }
                }
            }
        }
    }

    func shutdown() async {
        let pending = lifecycle.withLock { state in
            state.closed = true
            for flag in state.activeCancellations.values { flag.withLock { $0 = true } }
            state.activeCancellations.removeAll()
            defer { state.pending.removeAll() }
            return Array(state.pending.values)
        }
        for startup in pending { startup.cancel() }
        await withCheckedContinuation { continuation in
            queue.async {
                self.resetAll(CancellationError())
                continuation.resume()
            }
        }
    }

    // MARK: - Queue-Confined Process Management

    private func startTurn(_ turn: Turn, cancelled: OSAllocatedUnfairLock<Bool>) {
        do {
            let instructions = turn.messages
                .filter { $0["role"] == "system" }
                .compactMap { $0["content"]?.stringValue }
                .joined(separator: "\n\n")
            let nonSystem = turn.messages.filter { $0["role"] != "system" }

            let slot: SessionSlot
            let promptMessages: [JSONValue]
            if let existing = slots[turn.session],
               existing.cli.running,
               existing.model == turn.config.model,
               existing.effort == turn.config.reasoningEffort,
               existing.instructions == instructions,
               existing.tools == turn.tools,
               !existing.lastTranscript.isEmpty,
               nonSystem.count == existing.lastTranscript.count + 1,
               nonSystem.dropLast().elementsEqual(existing.lastTranscript),
               nonSystem.last?["role"] == "user" {
                // Warm process reuse: send only the latest user message!
                existing.cancelTimers()
                slot = existing
                promptMessages = [nonSystem.last!]
                touchSlotOrder(turn.session)
            } else {
                // Cold start or automatic rebuild after compaction / model change / config change.
                if let old = slots.removeValue(forKey: turn.session) {
                    old.teardown()
                    slotOrder.removeAll { $0 == turn.session }
                }
                slot = try launchSession(
                    sessionID: turn.session,
                    config: turn.config,
                    instructions: instructions,
                    tools: turn.tools,
                    cancelled: cancelled
                )
                promptMessages = turn.messages
            }

            let prompt = try LocalAIPrompt(promptMessages, model: turn.config.model)
            var content: [JSONValue] = [["type": "text", "text": .string(prompt.text)]]
            for url in prompt.images {
                let parts = url.dropFirst(5).components(separatedBy: ";base64,")
                guard parts.count == 2 else { throw NativeModelError.failure(.unsupportedImage) }
                content.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": .string(parts[0]),
                        "data": .string(parts[1])
                    ]
                ])
            }
            armProgress(turn, progressTimeout)
            try sendFrame(slot, ["type": "user", "message": ["role": "user", "content": .array(content)]])
        } catch {
            fail(turn, error, dropSession: true)
        }
    }

    private func launchSession(
        sessionID: String,
        config: RuntimeLaunchConfig,
        instructions: String,
        tools: [JSONValue],
        cancelled: OSAllocatedUnfairLock<Bool>
    ) throws -> SessionSlot {
        guard let url = executable ?? LocalAIClient.locate(.claude) else {
            throw LocalAIError.missing
        }
        // Evict oldest idle warm session if over cap.
        while slots.count >= maxWarmSessions,
              let evictID = slotOrder.first(where: { sid in !turns.values.contains { $0.session == sid } }),
              let evicted = slots.removeValue(forKey: evictID) {
            evicted.teardown()
            slotOrder.removeAll { $0 == evictID }
        }

        lifecycle.withLock { $0.activeCancellations[sessionID] = cancelled }
        let process = try LocalAIProcess(url, timeout: controlTimeout, cancelled: cancelled)
        var args = LocalAIClient.claudeFlags + ["--model", config.model, "--include-partial-messages"]
        if let effort = config.reasoningEffort {
            args += ["--effort", effort.rawValue]
        }
        var initRequest: [String: JSONValue] = [
            "subtype": "initialize",
            "systemPrompt": .string(instructions)
        ]
        if !tools.isEmpty {
            args += [
                "--mcp-config", #"{"mcpServers":{"asky":{"type":"sdk","name":"asky"}}}"#,
                "--allowedTools", "mcp__asky__*"
            ]
            initRequest["sdkMcpServers"] = ["asky"]
        }
        try process.start(args)
        try process.send(["type": "control_request", "request_id": "asky-init", "request": .object(initRequest)])

        guard let output = process.outputDescriptor else {
            process.cleanup()
            throw LocalAIError.disconnected
        }
        let fd = dup(output)
        guard fd >= 0 else {
            process.cleanup()
            throw LocalAIError.unavailable
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        generation += 1
        let epoch = generation
        let slot = SessionSlot(
            sessionID: sessionID,
            cli: process,
            model: config.model,
            effort: config.reasoningEffort,
            instructions: instructions,
            tools: tools,
            epoch: epoch
        )
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.drain(sessionID: sessionID, epoch: epoch, readOutput: true)
        }
        source.setCancelHandler { close(fd) }
        slot.reader = source
        slots[sessionID] = slot
        touchSlotOrder(sessionID)
        source.resume()
        return slot
    }

    private func drain(sessionID: String, epoch: Int, readOutput: Bool) {
        guard let slot = slots[sessionID], slot.epoch == epoch else { return }
        do {
            for frame in try slot.cli.availableFrames(readOutput: readOutput) {
                guard slots[sessionID]?.epoch == epoch else { return }
                route(frame, slot: slot)
            }
            if slot.cli.outputDescriptor == nil {
                dropSlot(sessionID: sessionID, error: LocalAIError.disconnected)
            }
        } catch {
            dropSlot(sessionID: sessionID, error: error)
        }
    }

    private func sendFrame(_ slot: SessionSlot, _ frame: JSONValue) throws {
        slot.cli.resetDeadline()
        try slot.cli.send(frame)
        let sid = slot.sessionID
        let epoch = slot.epoch
        queue.async { [weak self] in
            self?.drain(sessionID: sid, epoch: epoch, readOutput: false)
        }
    }

    private func route(_ frame: JSONValue, slot: SessionSlot) {
        guard let turn = turns.values.first(where: { $0.session == slot.sessionID }) else {
            return
        }
        turn.received += frame.canonicalData().count
        guard turn.received <= 32 * 1024 * 1024 else {
            fail(turn, LocalAIError.tooLarge, dropSession: true)
            return
        }
        turn.onActivity?()

        switch frame["type"]?.stringValue {
        case "control_response":
            if frame["response"]?["subtype"] == "error" {
                fail(turn, LocalAIError.unavailable, dropSession: true)
                return
            }
        case "control_request":
            handleControlRequest(frame, turn: turn, slot: slot)
            return
        case "stream_event":
            if frame["event"]?["delta"]?["type"] == "text_delta",
               let part = frame["event"]?["delta"]?["text"]?.stringValue, !part.isEmpty {
                turn.text += part
                turn.delta?(part)
            }
        case "result":
            guard frame["is_error"] != true else {
                fail(turn, LocalAIClient.failure(frame["result"]), dropSession: true)
                return
            }
            guard turn.pending == nil, turn.queued.isEmpty else {
                fail(turn, LocalAIError.disconnected, dropSession: true)
                return
            }
            let finalText = frame["result"]?.stringValue ?? turn.text
            let completion = NativeCompletion(text: finalText.isEmpty ? turn.text : finalText, rawFinishReason: "stop")
            turns.removeValue(forKey: turn.task)
            if turn.canReuseAfterCompletion {
                let nonSystem = turn.messages.filter { $0["role"] != "system" }
                slot.lastTranscript = nonSystem + turn.toolTranscript + [completion.message]
                armIdleTimer(slot)
            } else {
                dropSlot(sessionID: slot.sessionID, error: nil)
            }
            turn.resume(.success(completion))
            return
        default:
            break
        }
        if turn.waiter != nil {
            armProgress(turn, progressTimeout)
        }
    }

    private func handleControlRequest(_ frame: JSONValue, turn: Turn, slot: SessionSlot) {
        guard let request = frame["request"],
              request["subtype"] == "mcp_message",
              request["server_name"] == "asky",
              let rpc = request["message"],
              let controlID = frame["request_id"] else {
            fail(turn, LocalAIError.unavailable, dropSession: true)
            return
        }

        let entries = turn.tools.compactMap { $0["function"] }
        let rpcID = rpc["id"] ?? .null
        let method = rpc["method"]?.stringValue ?? ""

        switch method {
        case "initialize":
            let result: JSONValue = [
                "protocolVersion": rpc["params"]?["protocolVersion"] ?? "2025-03-26",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "asky", "version": "1"]
            ]
            respondControl(slot: slot, turn: turn, controlID: controlID, rpcID: rpcID, result: result)
        case "notifications/initialized", "ping":
            respondControl(slot: slot, turn: turn, controlID: controlID, rpcID: rpcID, result: [:])
        case "tools/list":
            let result: JSONValue = [
                "tools": .array(entries.map {
                    [
                        "name": $0["name"] ?? "",
                        "description": $0["description"] ?? "",
                        "inputSchema": $0["parameters"] ?? [:]
                    ]
                })
            ]
            respondControl(slot: slot, turn: turn, controlID: controlID, rpcID: rpcID, result: result)
        case "tools/call":
            guard let rawName = rpc["params"]?["name"]?.stringValue,
                  let arguments = rpc["params"]?["arguments"], arguments.objectValue != nil else {
                fail(turn, NativeModelError.failure(.invalidToolCall), dropSession: true)
                return
            }
            let normalized = NativeToolCallHealer.normalizeToolName(
                rawName,
                knownNames: entries.compactMap { $0["name"]?.stringValue }
            ).name
            let pendingCall = PendingToolCall(
                controlRequestID: controlID,
                rpcID: rpcID,
                callID: UUID().uuidString,
                toolName: normalized,
                arguments: arguments
            )
            turn.queued.append(pendingCall)
            deliverNextCall(turn)
        default:
            fail(turn, LocalAIError.unavailable, dropSession: true)
        }
    }

    private func respondControl(
        slot: SessionSlot,
        turn: Turn,
        controlID: JSONValue,
        rpcID: JSONValue,
        result: JSONValue
    ) {
        let mcpResponse: JSONValue = ["jsonrpc": "2.0", "id": rpcID, "result": result]
        do {
            try sendFrame(slot, [
                "type": "control_response",
                "response": [
                    "subtype": "success",
                    "request_id": controlID,
                    "response": ["mcp_response": mcpResponse]
                ]
            ])
            if turn.waiter != nil {
                armProgress(turn, progressTimeout)
            }
        } catch {
            fail(turn, error, dropSession: true)
        }
    }

    private func deliverNextCall(_ turn: Turn) {
        guard turn.pending == nil, !turn.queued.isEmpty, turn.waiter != nil else { return }
        let next = turn.queued.removeFirst()
        turn.pending = next
        let call: JSONValue = [
            "id": .string(next.callID),
            "type": "function",
            "function": [
                "name": .string(next.toolName),
                "arguments": .string(String(decoding: next.arguments.canonicalData(), as: UTF8.self))
            ]
        ]
        // Pause progress timeout while Asky executes the tool (may await user confirmation).
        let response = NativeCompletion(text: turn.text, calls: [call], rawFinishReason: "tool_calls")
        turn.toolTranscript.append(response.message)
        turn.text = ""
        turn.resume(.success(response))
    }

    private func answer(_ turn: Turn, messages: [JSONValue], waiter: Waiter) {
        turn.waiter = waiter
        do {
            guard let slot = slots[turn.session], slot.cli.running,
                  let pending = turn.pending,
                  let last = messages.last, last["role"] == "tool",
                  let toolText = last["content"]?.stringValue else {
                throw LocalAIError.disconnected
            }
            turn.toolTranscript.append(last)
            let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(toolText.utf8))
            let status = decoded?["status"]?.stringValue ?? ""
            let isError = ["failed", "rejected", "cancelled"].contains(status)
            let mcpResult: JSONValue = [
                "content": [["type": "text", "text": .string(toolText)]],
                "isError": .bool(isError)
            ]
            turn.pending = nil
            respondControl(
                slot: slot,
                turn: turn,
                controlID: pending.controlRequestID,
                rpcID: pending.rpcID,
                result: mcpResult
            )
            deliverNextCall(turn)
        } catch {
            fail(turn, error, dropSession: true)
        }
    }

    private func armProgress(_ turn: Turn, _ delay: TimeInterval) {
        if turn.timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self, weak turn] in
                guard let self, let turn, self.turns[turn.task] === turn, turn.waiter != nil else { return }
                self.fail(turn, LocalAIError.timeout, dropSession: true)
            }
            turn.timer = timer
            timer.resume()
        }
        turn.timer?.schedule(deadline: .now() + delay)
    }

    private func armIdleTimer(_ slot: SessionSlot) {
        slot.cancelTimers()
        let sid = slot.sessionID
        let epoch = slot.epoch
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in
            guard let self, let current = self.slots[sid], current.epoch == epoch else { return }
            guard !self.turns.values.contains(where: { $0.session == sid }) else { return }
            self.dropSlot(sessionID: sid, error: nil)
        }
        timer.schedule(deadline: .now() + idleTimeout)
        slot.idleTimer = timer
        timer.resume()
    }

    private func touchSlotOrder(_ sessionID: String) {
        slotOrder.removeAll { $0 == sessionID }
        slotOrder.append(sessionID)
    }

    private func fail(_ turn: Turn, _ error: Error, dropSession: Bool) {
        guard turns.removeValue(forKey: turn.task) != nil else { return }
        if dropSession {
            dropSlot(sessionID: turn.session, error: nil)
        }
        turn.resume(.failure(error))
    }

    private func dropSlot(sessionID: String, error: Error?) {
        if let slot = slots.removeValue(forKey: sessionID) {
            slot.teardown()
            slotOrder.removeAll { $0 == sessionID }
        }
        lifecycle.withLock { _ = $0.activeCancellations.removeValue(forKey: sessionID) }
        if let error {
            let affected = turns.values.filter { $0.session == sessionID }
            for turn in affected {
                turns.removeValue(forKey: turn.task)
                turn.resume(.failure(error))
            }
        }
    }

    private func resetAll(_ error: Error) {
        generation += 1
        for slot in slots.values { slot.teardown() }
        slots.removeAll()
        slotOrder.removeAll()
        for turn in turns.values { turn.resume(.failure(error)) }
        turns.removeAll()
    }
}
