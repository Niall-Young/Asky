import Foundation
import Testing
@testable import ToolService

/// Transport doubles: the connector records every route it is asked to open and replays scripted
/// bytes, so pinning, fallback, truncation, timeouts and proxy paths are verified offline.
private final class ScriptedConnection: PublicFetchConnection, @unchecked Sendable {
    private let responses: [Data]
    private let delay: Duration
    private let onSend: @Sendable (String) -> Void
    private let onUpgrade: @Sendable (String) -> Void
    private var index = 0
    private var offset = 0

    init(responses: [Data], delay: Duration = .zero,
         onSend: @escaping @Sendable (String) -> Void,
         onUpgrade: @escaping @Sendable (String) -> Void) {
        self.responses = responses
        self.delay = delay
        self.onSend = onSend
        self.onUpgrade = onUpgrade
    }

    func send(_ data: Data) async throws { onSend(String(decoding: data, as: UTF8.self)) }

    func receive(maxBytes: Int, timeout: Duration) async throws -> Data? {
        if delay > .zero { try await Task.sleep(for: delay) }
        while index < responses.count {
            let payload = responses[index]
            if offset < payload.count {
                let end = min(offset + max(1, maxBytes), payload.count)
                let chunk = payload.subdata(in: offset..<end)
                offset = end
                return chunk
            }
            index += 1
            offset = 0
        }
        return nil
    }

    func upgradeTLS(serverName: String, timeout: Duration) async throws { onUpgrade(serverName) }

    func close() {}
}

private final class RecordingConnector: PublicFetchConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [PublicFetchRoute] = []
    private var heads: [String] = []
    private var upgrades: [String] = []
    private let scripts: [[Data]]
    private let failingAddresses: Set<ResolvedAddress>
    private let delay: Duration

    init(scripts: [[Data]], failingAddresses: Set<ResolvedAddress> = [], delay: Duration = .zero) {
        self.scripts = scripts
        self.failingAddresses = failingAddresses
        self.delay = delay
    }

    func connect(_ route: PublicFetchRoute, timeout: Duration) async throws -> any PublicFetchConnection {
        let index: Int = lock.withLock {
            routes.append(route)
            return routes.count - 1
        }
        if failingAddresses.contains(route.socketAddress) { throw URLError(.cannotConnectToHost) }
        let script = scripts[min(index, scripts.count - 1)]
        return ScriptedConnection(responses: script, delay: delay,
                                  onSend: { [weak self] head in self?.record(head: head) },
                                  onUpgrade: { [weak self] name in self?.record(upgrade: name) })
    }

    private func record(head: String) { lock.withLock { heads.append(head) } }
    private func record(upgrade: String) { lock.withLock { upgrades.append(upgrade) } }

    var recordedRoutes: [PublicFetchRoute] { lock.withLock { routes } }
    var recordedHeads: [String] { lock.withLock { heads } }
    var recordedUpgrades: [String] { lock.withLock { upgrades } }
}

private struct HostMapResolver: PublicHostResolving {
    let table: [String: [ResolvedAddress]]
    func addresses(for host: String) -> [ResolvedAddress] { table[host] ?? [] }
}

private struct FixedProxyResolver: PublicFetchProxyResolving {
    let route: PublicFetchProxyRoute
    func route(for url: URL) -> PublicFetchProxyRoute { route }
}

private func response(_ status: Int, headers: [String: String] = [:], body: String = "",
                      declaredLength: Int? = nil) -> Data {
    var text = "HTTP/1.1 \(status) Status\r\n"
    for (name, value) in headers.sorted(by: { $0.key < $1.key }) { text += "\(name): \(value)\r\n" }
    text += "Content-Length: \(declaredLength ?? body.utf8.count)\r\n\r\n" + body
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

/// Records the stamped request and replays a canned page, so service wiring is checked offline.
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
    private static let proxyAddress = ResolvedAddress(literal: "203.0.113.10")!

    private static func policy(_ table: [String: [ResolvedAddress]]) -> PublicFetchPolicy {
        PublicFetchPolicy(resolver: HostMapResolver(table: table))
    }

    private static func request(_ value: String) throws -> URLRequest {
        URLRequest(url: try #require(URL(string: value), Comment(rawValue: value)))
    }

    private static func stamp(_ policy: PublicFetchPolicy, _ connector: RecordingConnector,
                              proxy: PublicFetchProxyRoute = .direct,
                              maxBodyBytes: Int = 4 * 1024 * 1024,
                              timeout: Duration = .seconds(5)) -> PublicFetchStamp {
        PublicFetchStamp(policy: policy, connector: connector, proxyResolver: FixedProxyResolver(route: proxy),
                         maxBodyBytes: maxBodyBytes, timeout: timeout)
    }

    @Test func firstRequestConnectsOnlyToAnApprovedAddressAndKeepsTheOriginalTLSIdentity() async throws {
        let connector = RecordingConnector(scripts: [[response(200, headers: ["Content-Type": "text/html"], body: "<html>ok</html>")]])
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), connector)
        var request = try Self.request("https://page.example.com/%E4%B8%AD%E6%96%87%20a?b=%26c")
        request.setValue("Asky/1.0", forHTTPHeaderField: "User-Agent")

        let result = try await PublicFetchExchange.perform(request, stamp: stamp)
        #expect(result.response.statusCode == 200)
        #expect(String(decoding: result.body, as: UTF8.self) == "<html>ok</html>")
        #expect(!result.truncated)

        let routes = connector.recordedRoutes
        #expect(routes.count == 1)
        #expect(routes[0].socketAddress == Self.approved, "the socket must reach the approved address")
        #expect(routes[0].socketPort == 443)
        #expect(routes[0].tlsServerName == "page.example.com")
        #expect(connector.recordedUpgrades == ["page.example.com"], "TLS identity stays the original host")
        let head = try #require(connector.recordedHeads.first)
        #expect(head.hasPrefix("GET /%E4%B8%AD%E6%96%87%20a?b=%26c HTTP/1.1\r\n"), "path stays percent-encoded")
        #expect(head.contains("Host: page.example.com\r\n"))
        #expect(head.contains("Accept-Encoding: identity\r\n"))
    }

    @Test func deniedFirstRequestOpensNoConnection() async throws {
        let connector = RecordingConnector(scripts: [[response(200)]])
        let stamp = Self.stamp(Self.policy(["intranet.example.com": [Self.privateAddress]]), connector)
        let error = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://intranet.example.com/p"), stamp: stamp)
        }
        #expect(error != nil)
        #expect(connector.recordedRoutes.isEmpty, "a denied target must never reach the connector")
    }

    @Test func everyRedirectHopIsPinnedToItsOwnApprovedAddress() async throws {
        let connector = RecordingConnector(scripts: [
            [response(302, headers: ["Location": "https://cdn.example.com/next"])],
            [response(200, headers: ["Content-Type": "text/html"], body: "second")]
        ])
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved], "cdn.example.com": [Self.second]]), connector)

        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/article"), stamp: stamp)
        #expect(result.response.statusCode == 200)
        #expect(result.response.url?.absoluteString == "https://cdn.example.com/next")
        let routes = connector.recordedRoutes
        #expect(routes.count == 2)
        #expect(routes[0].socketAddress == Self.approved)
        #expect(routes[1].socketAddress == Self.second, "the hop must use the target's own approved address")
        #expect(connector.recordedUpgrades == ["page.example.com", "cdn.example.com"])
    }

    @Test func redirectToANonPublicHostNeverOpensAConnection() async throws {
        let connector = RecordingConnector(scripts: [
            [response(302, headers: ["Location": "https://intranet.example.com/next"])],
            [response(200)]
        ])
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved],
                                           "intranet.example.com": [Self.privateAddress]]), connector)
        let error = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/article"), stamp: stamp)
        }
        #expect(error != nil)
        #expect(connector.recordedRoutes.count == 1, "only the first hop may connect")
        #expect(!connector.recordedRoutes.contains { $0.socketAddress == Self.privateAddress })
    }

    @Test func candidateAddressesFallBackUntilOneConnects() async throws {
        let connector = RecordingConnector(scripts: [[response(200, body: "ok")]],
                                           failingAddresses: [Self.second])
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.second, Self.approved]]), connector)
        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
        #expect(String(decoding: result.body, as: UTF8.self) == "ok")
        #expect(connector.recordedRoutes.map(\.socketAddress) == [Self.second, Self.approved])
    }

    @Test func oversizedBodiesTruncateInsteadOfFailing() async throws {
        let body = String(repeating: "a", count: 4096)
        let connector = RecordingConnector(scripts: [[response(200, body: body, declaredLength: 1_000_000)]])
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), connector, maxBodyBytes: 1024)
        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
        #expect(result.response.statusCode == 200, "a large page must still deliver its head")
        #expect(result.truncated)
        #expect(result.body.count <= 1024)
    }

    @Test func readTimeoutAfterConnectFailsTheExchange() async throws {
        let connector = RecordingConnector(scripts: [[response(200, body: "late")]], delay: .seconds(3))
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), connector, timeout: .milliseconds(300))
        let error = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
        }
        #expect((error as? URLError)?.code == .timedOut)
    }

    @Test func chunkedBodiesAreDecodedByTheSystemParser() async throws {
        let connector = RecordingConnector(scripts: [[chunkedResponse("chunked-body")]])
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), connector)
        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
        let text = String(decoding: result.body, as: UTF8.self)
        #expect(text == "chunked-body", Comment(rawValue: "body=\(text)"))
    }

    @Test func httpProxyTunnelsHTTPSAndKeepsTheOriginalTLSIdentity() async throws {
        let connector = RecordingConnector(scripts: [[
            Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8),
            response(200, body: "tunneled")
        ]])
        let proxy = PublicFetchProxyRoute.proxy(PublicFetchProxyEndpoint(kind: .http, addresses: [Self.proxyAddress], port: 3128))
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), connector, proxy: proxy)

        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
        #expect(String(decoding: result.body, as: UTF8.self) == "tunneled")
        let route = try #require(connector.recordedRoutes.first)
        #expect(route.proxy == .http)
        #expect(route.socketAddress == Self.proxyAddress, "the proxy socket is pinned too")
        #expect(route.targetAddress == Self.approved, "the approved target address is what the tunnel asks for")
        #expect(connector.recordedHeads.first?.hasPrefix("CONNECT page.example.com:443 HTTP/1.1") == true)
        #expect(connector.recordedUpgrades == ["page.example.com"])
    }

    @Test func httpProxyForPlainHTTPUsesAbsoluteFormWithoutTLS() async throws {
        let connector = RecordingConnector(scripts: [[response(200, body: "proxied")]])
        let proxy = PublicFetchProxyRoute.proxy(PublicFetchProxyEndpoint(kind: .http, addresses: [Self.proxyAddress], port: 3128))
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), connector, proxy: proxy)

        let result = try await PublicFetchExchange.perform(try Self.request("http://page.example.com/a"), stamp: stamp)
        #expect(String(decoding: result.body, as: UTF8.self) == "proxied")
        #expect(connector.recordedUpgrades.isEmpty)
        let head = try #require(connector.recordedHeads.first)
        #expect(head.hasPrefix("GET http://page.example.com/a HTTP/1.1\r\n"))
        #expect(head.contains("Host: page.example.com\r\n"))
    }

    @Test func socksProxyStillCarriesTheApprovedTargetAddress() async throws {
        var handshake = Data([0x05, 0x00])
        handshake.append(contentsOf: [0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
        let connector = RecordingConnector(scripts: [[handshake, response(200, body: "socks")]])
        let proxy = PublicFetchProxyRoute.proxy(PublicFetchProxyEndpoint(kind: .socks5, addresses: [Self.proxyAddress], port: 1080))
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), connector, proxy: proxy)

        let result = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
        #expect(String(decoding: result.body, as: UTF8.self) == "socks")
        let route = try #require(connector.recordedRoutes.first)
        #expect(route.proxy == .socks5)
        #expect(route.targetAddress == Self.approved, "SOCKS is asked to reach the approved address, not a name")
        #expect(connector.recordedUpgrades == ["page.example.com"])
    }

    @Test func unsupportedProxyModeFailsClosedWithoutConnecting() async throws {
        let connector = RecordingConnector(scripts: [[response(200)]])
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), connector,
                               proxy: .unsupported("PAC 代理需要脚本求值，固定地址传输不支持"))
        let error = await failure {
            _ = try await PublicFetchExchange.perform(try Self.request("https://page.example.com/a"), stamp: stamp)
        }
        #expect(error != nil)
        #expect(connector.recordedRoutes.isEmpty, "an unsupported proxy must never fall back to name resolution")
    }

    @Test func onlyStampedPublicRequestsUseThePinnedProtocol() throws {
        let connector = RecordingConnector(scripts: [[response(200)]])
        let stamp = Self.stamp(Self.policy(["page.example.com": [Self.approved]]), connector)
        let plain = try Self.request("https://page.example.com/article")
        #expect(!PinnedPublicFetchProtocol.canInit(with: plain), "unstamped requests keep the system transport")
        #expect(PinnedPublicFetchProtocol.canInit(with: plain.stamped(stamp)))
        #expect(!PinnedPublicFetchProtocol.canInit(with: try Self.request("file:///etc/passwd").stamped(stamp)))
    }

    @Test func webPageImageServiceStampsItsRequestWithTheInjectedConnector() async throws {
        let host = "page-\(UUID().uuidString.lowercased()).example.com"
        let connector = RecordingConnector(scripts: [[response(200)]])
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
        let connector = RecordingConnector(scripts: [[response(200, headers: ["Content-Type": "text/html"],
            body: "<html><head><title>标题</title></head><body><img src=\"/photo.jpg\" alt=\"照片\"></body></html>")]])
        let policy = Self.policy([host: [Self.approved]])
        let photo = try #require(URL(string: "https://\(host)/photo.jpg"))
        let page = try #require(URL(string: "https://\(host)/article"))
        // A configured system proxy routes through the pinned proxy socket instead, which needs its
        // own tunnel script; this link covers the direct case.
        guard SystemProxyResolver().route(for: page) == .direct else { return }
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
        #expect(connector.recordedUpgrades == [host])
    }
}
