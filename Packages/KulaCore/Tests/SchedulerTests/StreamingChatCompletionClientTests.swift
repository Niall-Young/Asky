import Testing
import Foundation
import Network
import os
@testable import Scheduler

/// Minimal local HTTP/1.1 loopback server built on Apple's `Network` framework so `ChatCompletionClient`
/// is exercised end-to-end over real `ModelHTTPConnection` + `URLSession.bytes(for:)` sockets.
private final class LoopbackMockHTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (_ requestBody: Data, _ attempt: Int, _ send: @escaping @Sendable (Data) -> Void, _ finish: @escaping @Sendable () -> Void) -> Void

    private let listener: NWListener
    private let queue = DispatchQueue(label: "asky.test.loopback-http")
    private let handler: Handler
    private let state = OSAllocatedUnfairLock(initialState: (requests: 0, bodies: [Data]()))
    private(set) var port: UInt16 = 0

    var requestCount: Int { state.withLock { $0.requests } }
    var capturedBodies: [Data] { state.withLock { $0.bodies } }
    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)/v1")! }

    init(handler: @escaping Handler) throws {
        self.handler = handler
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        self.listener = try NWListener(using: params, on: .any)
        let readySem = DispatchSemaphore(value: 0)
        let errorBox = OSAllocatedUnfairLock<Error?>(initialState: nil)

        listener.stateUpdateHandler = { newState in
            switch newState {
            case .ready:
                readySem.signal()
            case .failed(let err):
                errorBox.withLock { $0 = err }
                readySem.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(connection: conn)
        }
        listener.start(queue: queue)
        readySem.wait()
        if let err = errorBox.withLock({ $0 }) {
            throw err
        }
        guard let boundPort = listener.port?.rawValue, boundPort > 0 else {
            throw URLError(.cannotOpenFile)
        }
        self.port = boundPort
    }

    func stop() {
        listener.cancel()
    }

    deinit {
        listener.cancel()
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, _ in
            guard let self else { connection.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }
            let delimiter = Data("\r\n\r\n".utf8)
            if let range = acc.range(of: delimiter) {
                let headerText = String(decoding: acc[..<range.lowerBound], as: UTF8.self)
                let contentLength = headerText.components(separatedBy: "\r\n").compactMap { line -> Int? in
                    let parts = line.split(separator: ":", maxSplits: 1)
                    guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
                    return Int(parts[1].trimmingCharacters(in: .whitespaces))
                }.first ?? 0
                let bodyStart = range.upperBound
                let bodyBytes = acc[bodyStart...]
                if bodyBytes.count >= contentLength || isComplete {
                    let body = Data(bodyBytes.prefix(contentLength))
                    let attempt = self.state.withLock { s -> Int in
                        s.requests += 1
                        s.bodies.append(body)
                        return s.requests
                    }
                    let send: @Sendable (Data) -> Void = { chunk in
                        connection.send(content: chunk, completion: .idempotent)
                    }
                    let finish: @Sendable () -> Void = {
                        connection.send(content: Data(), isComplete: true, completion: .contentProcessed { _ in
                            connection.cancel()
                        })
                    }
                    self.handler(body, attempt, send, finish)
                    return
                }
            }
            if isComplete {
                connection.cancel()
                return
            }
            self.receiveHTTPRequest(on: connection, buffer: acc)
        }
    }
}

private func httpResponseHeader(status: Int, reason: String = "OK", contentType: String, contentLength: Int? = nil) -> Data {
    var lines = [
        "HTTP/1.1 \(status) \(reason)",
        "Content-Type: \(contentType)",
        "Connection: close",
    ]
    if let contentLength {
        lines.append("Content-Length: \(contentLength)")
    }
    lines.append("")
    lines.append("")
    return Data(lines.joined(separator: "\r\n").utf8)
}

@Suite(.timeLimit(.minutes(1))) struct StreamingChatCompletionClientTests {

    @Test func sendsStreamTrueAndAssemblesMultiChunkSSEIncludingUTF8AndStripThinking() async throws {
        let server = try LoopbackMockHTTPServer { _, _, send, _ in
            send(httpResponseHeader(status: 200, contentType: "text/event-stream; charset=utf-8"))
            let frames = [
                "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\",\"content\":\"<think>内部思考\"}}]}\n\n",
                "data: {\"choices\":[{\"delta\":{\"content\":\"完成</think>\"}}]}\n\n",
                "data: {\"choices\":[{\"delta\":{\"content\":\"{\\\"answer\\\":\\\"燕麦\"}}]}\n\n",
                "data: {\"choices\":[{\"delta\":{\"content\":\"奶拿铁\\\"}\"}}]}\n\n",
                "data: [DONE]\n\n",
            ]
            for frame in frames {
                send(Data(frame.utf8))
            }
            // Deliberately keep TCP open after [DONE] to verify client finishes immediately on [DONE].
        }
        defer { server.stop() }

        let client = ChatCompletionClient(baseURL: server.baseURL, model: "gpt-4o-mini", apiKey: "test-key")
        let reply = try await client.complete(system: "sys", user: "usr", maxTokens: 4096)

        #expect(reply == #"{"answer":"燕麦奶拿铁"}"#)
        let rawBody = try #require(server.capturedBodies.first)
        let json = try #require(try JSONSerialization.jsonObject(with: rawBody) as? [String: Any])
        #expect(json["stream"] as? Bool == true)
        #expect(json["max_tokens"] as? Int == 4096)
    }

    @Test func reasoningDeltasContinuouslyRenewIdleFrameDeadlineBeyondSingleWindow() async throws {
        let server = try LoopbackMockHTTPServer { _, _, send, finish in
            send(httpResponseHeader(status: 200, contentType: "text/event-stream"))
            let timerQueue = DispatchQueue.global(qos: .utility)
            // Total duration ~0.65s exceeds the 0.30s idle timeout, but reasoning deltas arrive every 0.12s.
            for step in 1...4 {
                timerQueue.asyncAfter(deadline: .now() + Double(step) * 0.12) {
                    send(Data("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"thinking step \(step)...\"}}]}\n\n".utf8))
                }
            }
            timerQueue.asyncAfter(deadline: .now() + 0.60) {
                send(Data("data: {\"choices\":[{\"delta\":{\"content\":\"{\\\"ok\\\":true}\"}}]}\n\n".utf8))
                send(Data("data: [DONE]\n\n".utf8))
                finish()
            }
        }
        defer { server.stop() }

        let client = ChatCompletionClient(
            baseURL: server.baseURL,
            model: "deepseek-reasoner",
            apiKey: "test-key",
            idleTimeout: 0.30,
            maxRetries: 0,
            retryBaseDelay: 0
        )
        let reply = try await client.complete(system: "sys", user: "usr")
        #expect(reply == #"{"ok":true}"#)
    }

    @Test func stallsWithOnlyKeepAliveCommentsTripIdleFrameTimeout() async throws {
        let server = try LoopbackMockHTTPServer { _, _, send, _ in
            send(httpResponseHeader(status: 200, contentType: "text/event-stream"))
            // Send only SSE comment heartbeats without any model content/reasoning delta.
            let q = DispatchQueue.global(qos: .utility)
            for step in 1...5 {
                q.asyncAfter(deadline: .now() + Double(step) * 0.08) {
                    send(Data(": keep-alive\n\n".utf8))
                }
            }
        }
        defer { server.stop() }

        let client = ChatCompletionClient(
            baseURL: server.baseURL,
            model: "slow-model",
            apiKey: "test-key",
            idleTimeout: 0.25,
            maxRetries: 0,
            retryBaseDelay: 0
        )

        await #expect(throws: ChatCompletionError.idleTimeout(seconds: 0.25)) {
            _ = try await client.complete(system: "sys", user: "usr")
        }
    }

    @Test func transparentlyParsesNonStreamingApplicationJSONGatewayResponse() async throws {
        let server = try LoopbackMockHTTPServer { _, _, send, finish in
            let body = Data(#"{"choices":[{"message":{"content":"<think>plan</think>{\"files\":[]}"}}]}"#.utf8)
            send(httpResponseHeader(status: 200, contentType: "application/json", contentLength: body.count))
            send(body)
            finish()
        }
        defer { server.stop() }

        let client = ChatCompletionClient(baseURL: server.baseURL, model: "compat-model", apiKey: "test-key")
        let reply = try await client.complete(system: "sys", user: "usr")
        #expect(reply == #"{"files":[]}"#)
    }

    @Test(arguments: [429, 502, 503, 504])
    func retriesOnceWithBackoffOnTransientHTTPStatusCodes(statusCode: Int) async throws {
        let server = try LoopbackMockHTTPServer { _, attempt, send, finish in
            if attempt == 1 {
                let errBody = Data(#"{"error":{"message":"temporarily overloaded"}}"#.utf8)
                send(httpResponseHeader(status: statusCode, reason: "Transient", contentType: "application/json", contentLength: errBody.count))
                send(errBody)
                finish()
            } else {
                send(httpResponseHeader(status: 200, contentType: "text/event-stream"))
                send(Data("data: {\"choices\":[{\"delta\":{\"content\":\"recovered-\(statusCode)\"}}]}\n\n".utf8))
                send(Data("data: [DONE]\n\n".utf8))
                finish()
            }
        }
        defer { server.stop() }

        let client = ChatCompletionClient(
            baseURL: server.baseURL,
            model: "test-model",
            apiKey: "test-key",
            idleTimeout: 5,
            maxRetries: 1,
            retryBaseDelay: 0.03
        )
        let reply = try await client.complete(system: "sys", user: "usr")
        #expect(reply == "recovered-\(statusCode)")
        #expect(server.requestCount == 2)
    }

    @Test func non2xxPreservesBodySummaryRedactsAPIKeyAndDoesNotRetry400() async throws {
        let secretKey = "sk-my-very-secret-key-98765"
        let server = try LoopbackMockHTTPServer { _, _, send, finish in
            let body = Data("{\"error\":{\"message\":\"context length exceeded using \(secretKey)\",\"type\":\"invalid_request_error\"}}".utf8)
            send(httpResponseHeader(status: 400, reason: "Bad Request", contentType: "application/json", contentLength: body.count))
            send(body)
            finish()
        }
        defer { server.stop() }

        let client = ChatCompletionClient(
            baseURL: server.baseURL,
            model: "test-model",
            apiKey: secretKey,
            idleTimeout: 5,
            maxRetries: 1,
            retryBaseDelay: 0.02
        )

        do {
            _ = try await client.complete(system: "sys", user: "usr")
            Issue.record("Expected HTTP 400 error to be thrown")
        } catch let error as ChatCompletionError {
            #expect(server.requestCount == 1)
            if case .httpStatus(let code, let summary) = error {
                #expect(code == 400)
                #expect(summary.contains("context length exceeded"))
                #expect(summary.contains("invalid_request_error"))
                #expect(!summary.contains(secretKey))
                #expect(error.localizedDescription.contains("HTTP 400"))
            } else {
                Issue.record("Unexpected ChatCompletionError case: \(error)")
            }
        }
    }
}
