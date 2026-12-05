import Foundation
import Testing
@testable import ToolService

/// Transport doubles: the connector records the route it was asked to open and replays a canned
/// HTTP response, so pinning is verified without touching any real target.
private final class ScriptedConnection: PublicFetchConnection, @unchecked Sendable {
    private let payload: Data
    private let onSend: @Sendable (String) -> Void
    private var offset = 0

    init(payload: Data, onSend: @escaping @Sendable (String) -> Void) {
        self.payload = payload
        self.onSend = onSend
    }

    func send(_ data: Data) async throws { onSend(String(decoding: data, as: UTF8.self)) }

    func receive(maxBytes: Int) async throws -> Data? {
        guard offset < payload.count else { return nil }
        let end = min(offset + max(1, maxBytes), payload.count)
        let chunk = payload.subdata(in: offset..<end)
        offset = end
        return chunk
    }

    func close() {}
}

private final class RecordingConnector: PublicFetchConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [PublicFetchRoute] = []
    private var heads: [String] = []
    private let payloads: [Data]

    init(payloads: [Data]) { self.payloads = payloads }

    func connect(_ route: PublicFetchRoute, timeout: Duration) async throws -> any PublicFetchConnection {
        let index: Int = lock.withLock {
            routes.append(route)
            return routes.count - 1
        }
        let payload = payloads[min(index, payloads.count - 1)]
        return ScriptedConnection(payload: payload) { [weak self] head in
            guard let self else { return }
            self.lock.withLock { self.heads.append(head) }
        }
    }

    var recordedRoutes: [PublicFetchRoute] { lock.withLock { routes } }
    var recordedHeads: [String] { lock.withLock { heads } }
}

private struct HostMapResolver: PublicHostResolving {
    let table: [String: [ResolvedAddress]]
    func addresses(for host: String) -> [ResolvedAddress] { table[host] ?? [] }
}

private func response(_ status: Int, headers: [String: String] = [:], body: String = "") -> Data {
    var text = "HTTP/1.1 \(status) Status\r\n"
    for (name, value) in headers.sorted(by: { $0.key < $1.key }) { text += "\(name): \(value)\r\n" }
    text += "Content-Length: \(body.utf8.count)\r\n\r\n" + body
    return Data(text.utf8)
}

private func chunkedResponse(_ body: String) -> Data {
    let payload = Data(body.utf8)
    var data = Data("HTTP/1.1 200 Status\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
    for part in [payload.prefix(payload.count / 2), payload.suffix(payload.count - payload.count / 2)] {
        data.append(Data(String(format: "%x\r\n", part.count).utf8))
        data.append(Data(part))
        data.append(Data("\r\n".utf8))
    }
    data.append(Data("0\r\n\r\n".utf8))
    return data
}

private func failure(_ body: () async throws -> Void) async -> Error? {
    do { try await body(); return nil } catch { return error }
}

private final class StampCaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    func record(_ request: URLRequest) { lock.withLock { requests.append(request) } }
    var all: [URLRequest] { lock.withLock { requests } }
}

/// Records the stamped request and replays a canned page, so service wiring is checked without
/// depending on the machine's proxy configuration.
private final class StampCaptureProtocol: URLProtocol, @unchecked Sendable {
    static let box = StampCaptureBox()
    private static let html = Data("<html><head><title>标题</title></head><body><img src=\"/photo.jpg\" alt=\"照片\"></body></html>".utf8)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.box.record(request)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/html; charset=utf-8"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.html)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite struct PublicFetchTransportTests {
    private static let approved = PublicFetchFixture.publicAddress
    private static let second = ResolvedAddress(literal: "1.1.1.1")!
    private static let privateAddress = PublicFetchFixture.privateAddress

    private static func policy(_ table: [String: [ResolvedAddress]]) -> PublicFetchPolicy {
        PublicFetchPolicy(resolver: HostMapResolver(table: table))
    }

    private static func request(_ value: String) throws -> URLRequest {
        URLRequest(url: try #require(URL(string: value), Comment(rawValue: value)))
    }

    @Test func firstRequestConnectsOnlyToAnApprovedAddressAndKeepsTheOriginalTLSIdentity() async throws {
        let connector = RecordingConnector(payloads: [response(200, headers: ["Content-Type": "text/html"], body: "<html>ok</html>")])
        let stamp = PublicFetchStamp(policy: Self.policy(["page.example.com": [Self.approved]]), connector: connector)
        var request = try Self.request("https://page.example.com/article?a=1")
        request.setValue("Asky/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")

        let result = try await PublicFetchExchange.perform(request, stamp: stamp)
        #expect(result.response.statusCode == 200)
        #expect(String(decoding: result.body, as: UTF8.self) == "<html>ok</html>")

        let routes = connector.recordedRoutes
        #expect(routes.count == 1)
        #expect(routes[0].socketAddress == Self.approved, "the socket must reach the approved address")
        #expect(routes[0].socketPort == 443)
        #expect(routes[0].tlsServerName == "page.example.com", "TLS identity stays the original host")
        let head = try #require(connector.recordedHeads.first)
        #expect(head.hasPrefix("GET /article?a=1 HTTP/1.1\r\n"))
        #expect(head.contains("Host: page.example.com\r\n"))
        #expect(head.contains("Accept-Encoding: identity\r\n"))
        #expect(head.contains("User-Agent: Asky/1.0\r\n"))
    }

    @Test func deniedFirstRequestOpensNoConnection() async throws {
        let connector = RecordingConnector(payloads: [response(200)])
        let stamp = PublicFetchStamp(policy: Self.policy(["intranet.example.com": [Self.privateAddress]]), connector: connector)
        let error = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://intranet.example.com/p"), stamp: stamp)
        }
        #expect(error != nil)
        #expect(connector.recordedRoutes.isEmpty, "a denied target must never reach the connector")
    }

    @Test func everyRedirectHopIsPinnedToItsOwnApprovedAddress() async throws {
        let connector = RecordingConnector(payloads: [
            response(302, headers: ["Location": "https://cdn.example.com/next"]),
            response(200, headers: ["Content-Type": "text/html"], body: "second")
        ])
        let stamp = PublicFetchStamp(policy: Self.policy([
            "page.example.com": [Self.approved],
            "cdn.example.com": [Self.second]
        ]), connector: connector)

        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/article"), stamp: stamp)
        #expect(result.response.statusCode == 200)
        #expect(result.response.url?.absoluteString == "https://cdn.example.com/next")
        let routes = connector.recordedRoutes
        #expect(routes.count == 2)
        #expect(routes[0].socketAddress == Self.approved)
        #expect(routes[1].socketAddress == Self.second, "the hop must use the target's own approved address")
        #expect(routes[1].tlsServerName == "cdn.example.com")
    }

    @Test func redirectToANonPublicHostNeverOpensAConnection() async throws {
        let connector = RecordingConnector(payloads: [
            response(302, headers: ["Location": "https://intranet.example.com/next"]),
            response(200)
        ])
        let stamp = PublicFetchStamp(policy: Self.policy([
            "page.example.com": [Self.approved],
            "intranet.example.com": [Self.privateAddress]
        ]), connector: connector)

        let error = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/article"), stamp: stamp)
        }
        #expect(error != nil)
        let routes = connector.recordedRoutes
        #expect(routes.count == 1, "only the first hop may connect")
        #expect(!routes.contains { $0.socketAddress == Self.privateAddress })
    }

    @Test func decodedChunkedBodiesAndEnforcedSizeCaps() async throws {
        let chunked = RecordingConnector(payloads: [chunkedResponse("chunked-body")])
        let chunkedStamp = PublicFetchStamp(policy: Self.policy(["page.example.com": [Self.approved]]), connector: chunked)
        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: chunkedStamp)
        #expect(String(decoding: result.body, as: UTF8.self) == "chunked-body")

        let oversized = RecordingConnector(payloads: [response(200, body: "0123456789")])
        let cappedStamp = PublicFetchStamp(policy: Self.policy(["page.example.com": [Self.approved]]),
                                          connector: oversized, maxBodyBytes: 4)
        let error = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: cappedStamp)
        }
        #expect((error as? URLError)?.code == .dataLengthExceedsMaximum)
    }

    @Test func onlyStampedPublicRequestsUseThePinnedProtocol() throws {
        let connector = RecordingConnector(payloads: [response(200)])
        let stamp = PublicFetchStamp(policy: Self.policy(["page.example.com": [Self.approved]]),
                                     connector: connector, honorsSystemProxy: false)
        let plain = try Self.request("https://page.example.com/article")
        #expect(!PinnedPublicFetchProtocol.canInit(with: plain), "unstamped requests keep the system transport")
        #expect(PinnedPublicFetchProtocol.canInit(with: plain.stamped(stamp)))
        #expect(!PinnedPublicFetchProtocol.canInit(with: try Self.request("file:///etc/passwd").stamped(stamp)))
    }

    @Test func webPageImageServiceStampsItsRequestWithTheInjectedConnector() async throws {
        let host = "page-\(UUID().uuidString.lowercased()).example.com"
        let connector = RecordingConnector(payloads: [response(200)])
        let policy = Self.policy([host: [Self.approved]])
        let photo = try #require(URL(string: "https://\(host)/photo.jpg"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StampCaptureProtocol.self]
        let session = URLSession(configuration: configuration)

        let images = try await WebPageImageService.images(from: "https://\(host)/article", session: session,
                                                          policy: policy, connector: connector, probe: { _ in
            [photo: ChatImageService.ImageDimensions(width: 1280, height: 853)]
        })
        #expect(images.map(\.url) == [photo.absoluteString])
        let captured = try #require(StampCaptureProtocol.box.all.first)
        let stamp = try #require(URLProtocol.property(forKey: PublicFetchStamp.propertyKey, in: captured) as? PublicFetchStamp)
        #expect(stamp.maxBodyBytes == 2 * 1024 * 1024)
        #expect(stamp.policy.allows(captured.url!))
    }

    @Test func webPageImageServiceServesItsRequestThroughThePinnedConnector() async throws {
        let host = "page-\(UUID().uuidString.lowercased()).example.com"
        let connector = RecordingConnector(payloads: [response(200, headers: ["Content-Type": "text/html"],
            body: "<html><head><title>标题</title></head><body><img src=\"/photo.jpg\" alt=\"照片\"></body></html>")])
        let policy = Self.policy([host: [Self.approved]])
        let photo = try #require(URL(string: "https://\(host)/photo.jpg"))
        let page = try #require(URL(string: "https://\(host)/article"))
        // A configured system proxy deliberately keeps the system transport, so this link is only
        // exercised where no proxy owns destination resolution.
        guard !SystemProxy.applies(to: page) else { return }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PinnedPublicFetchProtocol.self]
        let session = URLSession(configuration: configuration)

        let images = try await WebPageImageService.images(from: page.absoluteString, session: session,
                                                          policy: policy, connector: connector, probe: { _ in
            [photo: ChatImageService.ImageDimensions(width: 1280, height: 853)]
        })
        #expect(images.map(\.url) == [photo.absoluteString])
        let routes = connector.recordedRoutes
        #expect(routes.count == 1)
        #expect(routes[0].socketAddress == Self.approved)
        #expect(routes[0].tlsServerName == host)
    }
}
