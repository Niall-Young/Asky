import Foundation
import Network
import Testing
import Contracts
import ToolService
@testable import AgentHost

/// Loopback HTTP/1.1 server that replays a scripted SSE body.
///
/// Real URLSession timeout enforcement is what has to be verified here, so the tests drive a real
/// socket and inject short timeout values instead of waiting for the production 120 second budgets.
final class ScriptedSSEServer: @unchecked Sendable {
    struct Script: Sendable {
        var chunks: [Data]
        /// Delay between two chunks.
        var interval: TimeInterval
        /// Close the write side once every chunk was sent, instead of keeping the response open.
        var closesAfterChunks: Bool

        init(chunks: [Data], interval: TimeInterval = 0.1, closesAfterChunks: Bool = false) {
            self.chunks = chunks
            self.interval = interval
            self.closesAfterChunks = closesAfterChunks
        }
    }

    /// Strict budget for a buffered request head; anything larger is rejected instead of buffered.
    private static let maxRequestHeadBytes = 64 * 1024
    /// `start()` must never wait forever if the listener never reaches a terminal state.
    private static let startTimeout: TimeInterval = 10

    private let queue = DispatchQueue(label: "ScriptedSSEServer")
    private let listener: NWListener
    private let script: Script
    private let gate = ContinuationGate()
    private let state = ServerState()

    init(script: Script) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        self.script = script
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    guard self.gate.claim() else { return }
                    guard let port = listener.port?.rawValue, let url = URL(string: "http://127.0.0.1:\(port)/v1") else {
                        continuation.resume(throwing: URLError(.badURL))
                        return
                    }
                    continuation.resume(returning: url)
                case .failed(let error):
                    guard self.gate.claim() else { return }
                    continuation.resume(throwing: error)
                case .cancelled:
                    guard self.gate.claim() else { return }
                    continuation.resume(throwing: URLError(.cancelled))
                default:
                    // .setup and .waiting are transient; the watchdog below still ends the wait.
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, self.state.register(connection) else { connection.cancel(); return }
                connection.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .failed, .cancelled: self?.state.forget(connection)
                    default: break
                    }
                }
                connection.start(queue: self.queue)
                self.receiveHead(connection, buffer: Data())
            }
            listener.start(queue: queue)
            // Guarantees the continuation resumes even if the listener never reports a terminal state.
            queue.asyncAfter(deadline: .now() + Self.startTimeout) {
                guard self.gate.claim() else { return }
                continuation.resume(throwing: URLError(.timedOut))
            }
        }
    }

    /// Releases the listener and every accepted connection, and stops any pending send chain.
    func stop() {
        listener.cancel()
        for connection in state.stopAll() { connection.cancel() }
    }

    /// A request head may arrive in several TCP segments, so keep reading until it is complete.
    private func receiveHead(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxRequestHeadBytes) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            guard error == nil, !self.state.isStopped else { self.close(connection); return }
            var head = buffer
            if let data, !data.isEmpty { head.append(data) }
            guard head.count <= Self.maxRequestHeadBytes else { self.close(connection); return }
            if head.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.send(connection, headers: true, index: 0)
                return
            }
            // The peer closed before the head was complete: nothing left to answer.
            guard !isComplete else { self.close(connection); return }
            self.receiveHead(connection, buffer: head)
        }
    }

    private func send(_ connection: NWConnection, headers: Bool, index: Int) {
        guard !state.isStopped else { close(connection); return }
        let payload: Data
        if headers {
            payload = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n\r\n".utf8)
        } else if index < script.chunks.count {
            payload = script.chunks[index]
        } else {
            if script.closesAfterChunks {
                connection.send(content: nil, completion: .contentProcessed { [weak self] _ in self?.close(connection) })
            }
            return
        }
        connection.send(content: payload, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            guard error == nil, !self.state.isStopped else { self.close(connection); return }
            if headers {
                self.send(connection, headers: false, index: 0)
            } else {
                self.queue.asyncAfter(deadline: .now() + self.script.interval) {
                    self.send(connection, headers: false, index: index + 1)
                }
            }
        })
    }

    private func close(_ connection: NWConnection) {
        state.forget(connection)
        connection.cancel()
    }
}

/// Tracks accepted connections so teardown can release every one of them.
private final class ServerState: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    /// Registers a freshly accepted connection; `false` means the fixture is already stopping.
    func register(_ connection: NWConnection) -> Bool {
        lock.withLock {
            guard !stopped else { return false }
            connections[ObjectIdentifier(connection)] = connection
            return true
        }
    }

    func forget(_ connection: NWConnection) {
        lock.withLock { connections[ObjectIdentifier(connection)] = nil }
    }

    var isStopped: Bool { lock.withLock { stopped } }

    func stopAll() -> [NWConnection] {
        lock.withLock {
            stopped = true
            let all = Array(connections.values)
            connections.removeAll()
            return all
        }
    }
}

private final class ContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.withLock { if claimed { return false }; claimed = true; return true } }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    func append(_ data: Data) { lock.withLock { storage.append(data) } }
    var data: Data { lock.withLock { storage } }
}

/// Raw loopback client that writes a request head in several TCP segments, so the fixture's
/// header handling can be exercised with a legally fragmented request.
private final class FragmentedRequestClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "FragmentedRequestClient")
    private let connection: NWConnection
    private let gate = ContinuationGate()
    private let received = DataBox()
    private var continuation: CheckedContinuation<String, Error>?

    init?(port: UInt16) {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return nil }
        connection = NWConnection(host: .ipv4(.loopback), port: endpointPort, using: .tcp)
    }

    func run(pieces: [String], gap: TimeInterval = 0.05, timeout: TimeInterval = 10) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            connection.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state { self?.finish(.failure(error)) }
            }
            connection.start(queue: queue)
            send(pieces, index: 0, gap: gap)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(.failure(URLError(.timedOut)))
            }
        }
    }

    /// Releases the socket; a no-op once the run already finished.
    func cancel() { finish(.failure(URLError(.cancelled))) }

    private func send(_ pieces: [String], index: Int, gap: TimeInterval) {
        guard index < pieces.count else { receive(); return }
        connection.send(content: Data(pieces[index].utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let error { self.finish(.failure(error)); return }
            self.queue.asyncAfter(deadline: .now() + gap) { self.send(pieces, index: index + 1, gap: gap) }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error { self.finish(.failure(error)); return }
            if let data, !data.isEmpty { self.received.append(data) }
            let current = self.received.data
            if current.range(of: Data("data: [DONE]".utf8)) != nil || isComplete {
                self.finish(.success(String(decoding: current, as: UTF8.self)))
                return
            }
            guard current.count <= 1024 * 1024 else { self.finish(.failure(URLError(.dataLengthExceedsMaximum))); return }
            self.receive()
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard gate.claim() else { return }
        connection.cancel()
        continuation?.resume(with: result)
        continuation = nil
    }
}

private final class TextBox: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [String] = []
    func append(_ part: String) { lock.withLock { parts.append(part) } }
    var text: String { lock.withLock { parts.joined() } }
}

private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: URLRequest?
    func store(_ request: URLRequest) { lock.withLock { stored = request } }
    var request: URLRequest? { lock.withLock { stored } }
}

enum SSEChunk {
    static func delta(_ text: String) -> Data {
        Data("data: {\"choices\":[{\"delta\":{\"content\":\"\(text)\"}}]}\n\n".utf8)
    }
    static func finish() -> Data {
        Data("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n".utf8)
    }
    static let done = Data("data: [DONE]\n\n".utf8)
}

@Suite(.serialized)
struct ModelStreamTimeoutTests {
    private static func client(_ connection: ModelHTTPConnection) -> NativeModelClient {
        NativeModelClient(transport: { request, delta in
            try await NativeModelClient.send(request, session: connection.session, delta: delta)
        })
    }

    private static func config(_ base: URL) -> RuntimeLaunchConfig {
        RuntimeLaunchConfig(baseURL: base.absoluteString, model: "stub-model", apiKey: "stub-key")
    }

    private static let prompt: [JSONValue] = [["role": "user", "content": "hi"]]

    /// A streaming request with an explicit idle budget. URLRequest.timeoutInterval overrides the
    /// session's request timeout, so short budgets have to be injected here to stay testable.
    private static func streamingRequest(_ base: URL, idle: TimeInterval) throws -> URLRequest {
        var request = URLRequest(url: try ModelHTTPConnection.endpoint(base.absoluteString), timeoutInterval: idle)
        request.httpMethod = "POST"
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = Data("{}".utf8)
        return request
    }

    @Test func streamingPolicyKeepsTheStallTimerAndDropsTheFixedTotalCap() {
        let connection = ModelHTTPConnection(timeouts: .streaming)
        defer { connection.session.invalidateAndCancel() }
        #expect(connection.timeouts.total == nil)
        #expect(connection.timeouts.stall == 120)
        let configuration = connection.session.configuration
        // The idle timer stays; the whole-transfer timer falls back to URLSession's multi-day default.
        #expect(configuration.timeoutIntervalForRequest == 120)
        #expect(configuration.timeoutIntervalForResource >= 7 * 24 * 60 * 60)
    }

    @Test func bufferedPolicyKeepsAFiniteTotalBudget() {
        #expect(ModelHTTPConnection().timeouts == .buffered)
        let connection = ModelHTTPConnection(timeouts: .buffered)
        defer { connection.session.invalidateAndCancel() }
        let configuration = connection.session.configuration
        #expect(configuration.timeoutIntervalForRequest == 120)
        #expect(configuration.timeoutIntervalForResource == 120)
    }

    @Test func requestTimeoutIsTheStallBudgetNotAFixedTotalCap() async throws {
        let box = RequestBox()
        let client = NativeModelClient { request, _ in
            box.store(request)
            return NativeCompletion(text: "ok")
        }
        _ = try await client.complete(config: Self.config(URL(string: "https://proxy.example/v1")!),
                                      messages: Self.prompt, tools: [], phase: .initial) { _ in }
        let request = try #require(box.request)
        #expect(request.timeoutInterval == ModelHTTPConnection.Timeouts.streaming.stall)
    }

    @Test func healthyStreamOutlivesAFixedResourceCap() async throws {
        let chunks = ["a", "b", "c", "d", "e", "f", "g", "h"].map(SSEChunk.delta) + [SSEChunk.finish(), SSEChunk.done]
        let server = try ScriptedSSEServer(script: .init(chunks: chunks, interval: 0.15))
        let base = try await server.start()
        defer { server.stop() }
        let config = Self.config(base)

        // Pre-fix shape: a fixed whole-transfer cap cuts a stream that is still producing data.
        let capped = ModelHTTPConnection(timeouts: .init(stall: 120, total: 1))
        defer { capped.session.invalidateAndCancel() }
        await #expect(throws: (any Error).self) {
            _ = try await Self.client(capped).complete(config: config, messages: Self.prompt, tools: [], phase: .initial) { _ in }
        }

        // Fixed: the same stream, still producing data past that mark, completes.
        let streaming = ModelHTTPConnection(timeouts: .streaming)
        defer { streaming.session.invalidateAndCancel() }
        let box = TextBox()
        let reply = try await Self.client(streaming).complete(config: config, messages: Self.prompt, tools: [], phase: .initial) { box.append($0) }
        #expect(reply.text == "abcdefgh")
        #expect(box.text == "abcdefgh")
    }

    @Test func proxyCommentsDoNotExtendTheModelDeadlineOrSignalActivity() async throws {
        let comments = Array(repeating: Data(": keep-alive\n\n".utf8), count: 150)
        let server = try ScriptedSSEServer(script: .init(chunks: comments + [SSEChunk.delta("late"), SSEChunk.done],
                                                        interval: 0.1))
        let base = try await server.start()
        defer { server.stop() }
        let connection = ModelHTTPConnection(timeouts: .streaming)
        defer { connection.session.invalidateAndCancel() }
        let request = try Self.streamingRequest(base, idle: 1.0)
        let activity = TextBox()
        let start = ContinuousClock.now
        do {
            _ = try await NativeModelClient.send(request, session: connection.session, delta: { _ in },
                                                 onActivity: { activity.append("pulse") })
            Issue.record("Comment-only stream should time out")
        } catch {
            #expect(NativeModelError.userMessage(for: error) == ModelFailureReason.timeout.userMessage)
        }
        #expect(activity.text.isEmpty)
        #expect(start.duration(to: .now) < .seconds(8))
    }

    @Test func stalledStreamStillFailsAfterTheStallTimeout() async throws {
        let server = try ScriptedSSEServer(script: .init(chunks: [SSEChunk.delta("a")], interval: 0.05))
        let base = try await server.start()
        defer { server.stop() }
        // No total cap, short idle budget: the stream only ends when data stops arriving.
        let connection = ModelHTTPConnection(timeouts: .init(stall: 0.5, total: nil))
        defer { connection.session.invalidateAndCancel() }
        let request = try Self.streamingRequest(base, idle: 0.5)
        let started = ContinuousClock.now
        do {
            _ = try await NativeModelClient.send(request, session: connection.session) { _ in }
            Issue.record("A stream that stops producing data must not complete")
        } catch {
            #expect(NativeModelError.userMessage(for: error) == ModelFailureReason.timeout.userMessage)
        }
        let elapsed = started.duration(to: .now)
        #expect(elapsed < .seconds(15))
    }

    @Test func streamThatKeepsProducingDataOutlivesTheIdleBudget() async throws {
        let parts = (0..<14).map { "chunk\($0);" }
        let chunks = parts.map { SSEChunk.delta($0) } + [SSEChunk.finish(), SSEChunk.done]
        let server = try ScriptedSSEServer(script: .init(chunks: chunks, interval: 0.15))
        let base = try await server.start()
        defer { server.stop() }
        // The transfer lasts longer than the idle budget, but no gap between chunks does.
        let connection = ModelHTTPConnection(timeouts: .init(stall: 1.5, total: nil))
        defer { connection.session.invalidateAndCancel() }
        let request = try Self.streamingRequest(base, idle: 1.5)
        let box = TextBox()
        let reply = try await NativeModelClient.send(request, session: connection.session) { box.append($0) }
        let expected = parts.joined()
        #expect(reply.text == expected)
        #expect(box.text == expected)
    }

    @Test func cancellingAStreamStopsTheTransfer() async throws {
        let chunks = (0..<40).map { SSEChunk.delta("chunk\($0)") } + [SSEChunk.finish(), SSEChunk.done]
        let server = try ScriptedSSEServer(script: .init(chunks: chunks, interval: 0.2))
        let base = try await server.start()
        defer { server.stop() }
        let connection = ModelHTTPConnection(timeouts: .streaming)
        defer { connection.session.invalidateAndCancel() }
        let task = Task {
            try await Self.client(connection).complete(config: Self.config(base), messages: Self.prompt, tools: [], phase: .initial) { _ in }
        }
        try await Task.sleep(for: .milliseconds(400))
        let cancelledAt = ContinuousClock.now
        task.cancel()
        let result = await task.result
        #expect(cancelledAt.duration(to: .now) < .seconds(5))
        if case .success = result { Issue.record("An explicitly cancelled stream must not complete") }
    }

    @Test func cancellingAStalledStreamReleasesItImmediately() async throws {
        // A stream with no total cap and a long idle budget: only explicit cancellation can end it
        // once the server stops sending, and it has to do so without waiting for the idle timer.
        let server = try ScriptedSSEServer(script: .init(chunks: [SSEChunk.delta("a")], interval: 0.05))
        let base = try await server.start()
        defer { server.stop() }
        let connection = ModelHTTPConnection(timeouts: .init(stall: 30, total: nil))
        defer { connection.session.invalidateAndCancel() }
        let request = try Self.streamingRequest(base, idle: 30)
        let task = Task { try await NativeModelClient.send(request, session: connection.session) { _ in } }
        try await Task.sleep(for: .milliseconds(400))
        let cancelledAt = ContinuousClock.now
        task.cancel()
        let result = await task.result
        #expect(cancelledAt.duration(to: .now) < .seconds(5))
        if case .success = result { Issue.record("An explicitly cancelled stream must not complete") }
    }

    @Test func serverAnswersRequestHeadSplitAcrossSegments() async throws {
        let chunks = [SSEChunk.delta("ok"), SSEChunk.finish(), SSEChunk.done]
        let server = try ScriptedSSEServer(script: .init(chunks: chunks, interval: 0.05))
        let base = try await server.start()
        defer { server.stop() }
        let port = try #require(base.port.flatMap { UInt16(exactly: $0) })
        let client = try #require(FragmentedRequestClient(port: port))
        defer { client.cancel() }
        // Each write is a separate segment, so no single read can contain the whole head.
        let response = try await client.run(pieces: [
            "POST /v1/chat/completions HTTP/1.1\r\n",
            "Host: 127.0.0.1\r\nContent-Length: 2\r\n",
            "\r\n{}",
        ])
        #expect(response.contains("HTTP/1.1 200 OK"))
        #expect(response.contains("data: [DONE]"))
    }

    @Test func defaultClientStreamsWithoutAFixedTotalCap() async throws {
        let chunks = ["x", "y", "z"].map(SSEChunk.delta) + [SSEChunk.finish(), SSEChunk.done]
        let server = try ScriptedSSEServer(script: .init(chunks: chunks, interval: 0.1, closesAfterChunks: true))
        let base = try await server.start()
        defer { server.stop() }
        let box = TextBox()
        let reply = try await NativeModelClient().complete(config: Self.config(base), messages: Self.prompt, tools: [], phase: .initial) { box.append($0) }
        #expect(reply.text == "xyz")
        #expect(box.text == "xyz")
    }
}
