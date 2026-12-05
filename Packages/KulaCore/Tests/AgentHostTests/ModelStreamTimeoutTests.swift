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

    private let queue = DispatchQueue(label: "ScriptedSSEServer")
    private let listener: NWListener
    private let script: Script
    private let gate = ContinuationGate()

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
                    guard self.gate.claim(), let port = listener.port?.rawValue,
                          let url = URL(string: "http://127.0.0.1:\(port)/v1") else { return }
                    continuation.resume(returning: url)
                case .failed(let error), .waiting(let error):
                    guard self.gate.claim() else { return }
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connection.start(queue: self.queue)
                self.serve(connection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, !data.isEmpty,
                  String(decoding: data, as: UTF8.self).contains("\r\n\r\n") else {
                connection.cancel()
                return
            }
            self.send(connection, headers: true, index: 0)
        }
    }

    private func send(_ connection: NWConnection, headers: Bool, index: Int) {
        let payload: Data
        if headers {
            payload = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n\r\n".utf8)
        } else if index < script.chunks.count {
            payload = script.chunks[index]
        } else {
            if script.closesAfterChunks {
                connection.send(content: nil, completion: .contentProcessed { _ in connection.cancel() })
            }
            return
        }
        connection.send(content: payload, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            guard error == nil else { connection.cancel(); return }
            if headers {
                self.send(connection, headers: false, index: 0)
            } else {
                self.queue.asyncAfter(deadline: .now() + self.script.interval) {
                    self.send(connection, headers: false, index: index + 1)
                }
            }
        })
    }
}

private final class ContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.withLock { if claimed { return false }; claimed = true; return true } }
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
        let chunks = (0..<12).map { SSEChunk.delta("chunk\($0);") } + [SSEChunk.finish(), SSEChunk.done]
        let server = try ScriptedSSEServer(script: .init(chunks: chunks, interval: 0.2))
        let base = try await server.start()
        defer { server.stop() }
        // The transfer lasts longer than the idle budget, but no gap between chunks does.
        let connection = ModelHTTPConnection(timeouts: .init(stall: 1, total: nil))
        defer { connection.session.invalidateAndCancel() }
        let request = try Self.streamingRequest(base, idle: 1)
        let box = TextBox()
        let reply = try await NativeModelClient.send(request, session: connection.session) { box.append($0) }
        let expected = (0..<12).map { "chunk\($0);" }.joined()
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
