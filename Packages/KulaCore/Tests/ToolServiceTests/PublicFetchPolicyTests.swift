import Foundation
import Testing
@testable import ToolService

/// Offline fixtures shared by the fetch-path tests: no test may reach real DNS.
enum PublicFetchFixture {
    static let publicAddress = ResolvedAddress(literal: "93.184.216.34")!
    static let privateAddress = ResolvedAddress(literal: "192.168.1.10")!

    static func allowing(shapeAllows: @escaping PublicFetchPolicy.ShapeRule = PublicFetchPolicy.standardShapeAllows) -> PublicFetchPolicy {
        PublicFetchPolicy(shapeAllows: shapeAllows, resolver: FixedResolver(values: [publicAddress]))
    }

    static func denying(shapeAllows: @escaping PublicFetchPolicy.ShapeRule = PublicFetchPolicy.standardShapeAllows) -> PublicFetchPolicy {
        PublicFetchPolicy(shapeAllows: shapeAllows, resolver: FixedResolver(values: []))
    }
}

struct FixedResolver: PublicHostResolving {
    let values: [ResolvedAddress]
    func addresses(for host: String) -> [ResolvedAddress] { values }
}

private struct TableResolver: PublicHostResolving {
    let table: [String: [ResolvedAddress]]
    func addresses(for host: String) -> [ResolvedAddress] { table[host] ?? [] }
}

private final class CountingResolver: PublicHostResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var hosts: [String] = []
    private let table: [String: [ResolvedAddress]]

    init(table: [String: [ResolvedAddress]]) { self.table = table }

    func addresses(for host: String) -> [ResolvedAddress] {
        lock.withLock { hosts.append(host) }
        return table[host] ?? []
    }

    var consulted: [String] { lock.withLock { hosts } }
}

private final class PublicFetchProbeCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []
    func record(_ url: URL) { lock.withLock { values.append(url) } }
    func reset() { lock.withLock { values.removeAll() } }
    var all: [URL] { lock.withLock { values } }
}

/// Records every request that reaches the transport, so a denied target can be proven to issue none.
final class PublicFetchProbeProtocol: URLProtocol, @unchecked Sendable {
    private static let counts = PublicFetchProbeCounts()
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jhV8AAAAASUVORK5CYII=")!

    static func reset() { counts.reset() }
    static var requested: [URL] { counts.all }
    /// Tests run in parallel, so each one reads only the requests for its own unique host.
    static func requests(for host: String?) -> [URL] { counts.all.filter { $0.host == host } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.counts.record(url)
        let isImage = url.path.hasSuffix(".png")
        let body = isImage
            ? Self.png
            : Data("<html><head><title>标题</title></head><body><img src=\"/photo.jpg\" alt=\"照片\"></body></html>".utf8)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": isImage ? "image/png" : "text/html; charset=utf-8"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func address(_ literal: String) throws -> ResolvedAddress {
    try #require(ResolvedAddress(literal: literal), Comment(rawValue: literal))
}

private func denial(_ decision: PublicFetchDecision) -> PublicFetchDenial? {
    decision.denial
}

@Suite struct PublicFetchPolicyTests {
    @Test func classifiesEveryNonPublicAddressRange() throws {
        let denied: [(String, PublicAddressRejection)] = [
            ("0.0.0.0", .unspecified), ("127.0.0.1", .loopback), ("127.255.255.254", .loopback),
            ("10.0.0.1", .privateUse), ("172.16.0.1", .privateUse), ("172.31.255.255", .privateUse),
            ("192.168.1.1", .privateUse), ("169.254.169.254", .linkLocal),
            ("100.64.0.1", .sharedAddressSpace), ("100.127.255.255", .sharedAddressSpace),
            ("192.0.0.1", .reserved), ("192.88.99.1", .reserved),
            ("192.0.2.5", .documentation), ("198.51.100.7", .documentation), ("203.0.113.9", .documentation),
            ("198.18.0.1", .benchmarking), ("198.19.255.255", .benchmarking),
            ("224.0.0.1", .multicast), ("239.255.255.250", .multicast),
            ("240.0.0.1", .reserved), ("255.255.255.255", .reserved),
            ("::", .unspecified), ("::1", .loopback),
            ("::ffff:127.0.0.1", .transition), ("::ffff:93.184.216.34", .transition),
            ("64:ff9b::7f00:1", .transition), ("2002::1", .transition), ("2001::1", .transition),
            ("fc00::1", .privateUse), ("fd12:3456::1", .privateUse),
            ("fe80::1", .linkLocal), ("ff02::1", .multicast),
            ("2001:db8::1", .documentation), ("2001:2::1", .benchmarking),
            ("2001:10::1", .reserved), ("2001:20::1", .reserved),
            ("4000::1", .nonGlobalUnicast)
        ]
        for (literal, expected) in denied {
            let classification = try address(literal).classification
            #expect(classification == PublicAddressClassification.rejected(expected), Comment(rawValue: literal))
        }
        for literal in ["93.184.216.34", "1.1.1.1", "8.8.8.8", "172.32.0.1", "192.169.0.1", "100.63.255.255",
                        "2606:4700:4700::1111", "2001:4860:4860::8888"] {
            let classification = try address(literal).classification
            #expect(classification == PublicAddressClassification.publicRoutable, Comment(rawValue: literal))
        }
    }

    @Test func classifiesBSDNumericHostsAsLiterals() {
        #expect(ResolvedAddress(literal: "0x7f.0.0.1")?.classification == .rejected(.loopback))
        #expect(ResolvedAddress(literal: "2130706433")?.classification == .rejected(.loopback))
        #expect(ResolvedAddress(literal: "example.com") == nil)
        #expect(ResolvedAddress(family: .ipv4, bytes: [1, 2, 3]) == nil)
        #expect(ResolvedAddress(family: .ipv6, bytes: [UInt8](repeating: 0, count: 4)) == nil)
    }

    @Test func firstRequestGateRefusesInternalShapesAndUnresolvedHosts() throws {
        let policy = PublicFetchPolicy(resolver: TableResolver(table: [:]))
        for value in ["file:///etc/passwd", "http://127.0.0.1/p", "http://[::1]/p", "https://a.local/p",
                      "https://user:pass@example.com/p", "https://intranet.test/p", "https://service.internal/p"] {
            let url = try #require(URL(string: value), Comment(rawValue: value))
            #expect(denial(policy.decision(for: url)) == PublicFetchDenial.malformedURL, Comment(rawValue: value))
        }
        let unresolved = try #require(URL(string: "https://nx.example.com/p"))
        #expect(denial(policy.decision(for: unresolved)) == PublicFetchDenial.unresolvedHost)
        #expect(!policy.allows(unresolved))
        #expect(throws: URLError.self) { try policy.validate(unresolved) }
    }

    @Test func proxyOnlyExemptsSyntheticDNSRanges() throws {
        let proxy = try address("127.0.0.1")
        let route = PublicFetchProxyRoute.proxy(.init(kind: .http, addresses: [proxy], port: 8080))
        let url = try #require(URL(string: "https://x.com"))
        for literal in ["127.0.0.1", "::1", "169.254.169.254", "192.168.1.1", "0.0.0.0", "::", "10.0.0.2",
                        "172.16.0.1", "fe80::1", "fc00::1", "::ffff:127.0.0.1", "ff00::1", "224.0.0.1", "2001:2::1"] {
            let values = [PublicFetchFixture.publicAddress, try address(literal)]
            let policy = PublicFetchPolicy(resolver: TableResolver(table: ["x.com": values]))
            #expect(!policy.decision(for: url, route: route).isAllowed)
        }
        for literal in ["198.19.1.1", "100.64.0.1", "::ffff:198.18.0.2", "::ffff:100.127.0.1"] {
            let policy = PublicFetchPolicy(resolver: TableResolver(table: ["x.com": [try address(literal)]]))
            #expect(policy.decision(for: url, route: route).isAllowed)
            #expect(!policy.allows(url))
        }
    }

    @Test func proxiedURLAcceptsFakeIPAfterShapeChecks() throws {
        // A fake-IP proxy answers every name with its own reserved range; the proxy does the real lookup.
        let fakeIP = try address("198.18.1.54")
        let url = try #require(URL(string: "https://x.com/servasyy_ai/status/1"))
        let proxied = PublicFetchPolicy(resolver: TableResolver(table: ["x.com": [fakeIP]]),
                                        proxyResolver: FixedRouteProxyResolver(route: .proxy(
                                            .init(kind: .http, addresses: [fakeIP], port: 8080))))
        let decision = proxied.decision(for: url)
        #expect(decision.isAllowed)
        // The transport needs the resolved addresses to dial, so they must survive the relaxed gate.
        #expect(decision.addresses == [fakeIP])
        #expect(try proxied.validate(url) == url)

        // The shape gate remains active while a proxy is on.
        for value in ["file:///etc/passwd", "http://127.0.0.1/p", "http://[::1]/p", "https://a.local/p",
                      "https://user:pass@example.com/p", "https://intranet.test/p", "https://service.internal/p"] {
            let denied = try #require(URL(string: value), Comment(rawValue: value))
            #expect(denial(proxied.decision(for: denied)) == PublicFetchDenial.malformedURL, Comment(rawValue: value))
        }
        // An unresolvable name still fails closed instead of reaching the proxy.
        let unresolved = try #require(URL(string: "https://nx.example.com/p"))
        #expect(denial(proxied.decision(for: unresolved)) == PublicFetchDenial.unresolvedHost)
    }

    @Test func disabledProxyKeepsTheFullAddressGate() throws {
        let fakeIP = try address("198.18.1.54")
        let url = try #require(URL(string: "https://x.com/servasyy_ai/status/1"))
        let direct = PublicFetchPolicy(resolver: TableResolver(table: ["x.com": [fakeIP]]))
        #expect(denial(direct.decision(for: url)) == PublicFetchDenial.nonPublicAddress(fakeIP, .benchmarking))
        #expect(!direct.allows(url))
    }

    @Test func requiresEveryResolvedAddressToBePublic() throws {
        let public4 = PublicFetchFixture.publicAddress
        let public6 = try address("2606:4700:4700::1111")
        let private4 = PublicFetchFixture.privateAddress
        let loopback6 = try address("::1")
        let url = try #require(URL(string: "https://cdn.example.com/a.jpg"))

        let mixed = PublicFetchPolicy(resolver: TableResolver(table: ["cdn.example.com": [public4, private4]]))
        #expect(denial(mixed.decision(for: url)) == PublicFetchDenial.nonPublicAddress(private4, .privateUse))

        let rebinding = PublicFetchPolicy(resolver: TableResolver(table: ["cdn.example.com": [public4, loopback6]]))
        #expect(denial(rebinding.decision(for: url)) == PublicFetchDenial.nonPublicAddress(loopback6, .loopback))

        let clean = PublicFetchPolicy(resolver: TableResolver(table: ["cdn.example.com": [public4, public6]]))
        let decision = clean.decision(for: url)
        #expect(decision.isAllowed)
        #expect(decision.addresses == [public4, public6])
        #expect(try clean.validate(url) == url)
    }

    @Test func classifiesIPLiteralsWithoutConsultingDNS() throws {
        let resolver = CountingResolver(table: [:])
        let policy = PublicFetchPolicy(shapeAllows: { _ in true }, resolver: resolver)

        let loopback = try #require(URL(string: "http://127.0.0.1/p"))
        let loopbackAddress = try address("127.0.0.1")
        #expect(denial(policy.decision(for: loopback)) == PublicFetchDenial.nonPublicAddress(loopbackAddress, .loopback))
        let mapped = try #require(URL(string: "http://[::ffff:127.0.0.1]/p"))
        #expect(!policy.allows(mapped))
        let scoped = try #require(URL(string: "http://[fe80::1%25en0]/p"))
        #expect(denial(policy.decision(for: scoped)) == PublicFetchDenial.malformedURL)
        #expect(resolver.consulted.isEmpty, "IP literals must never reach the resolver")

        // BSD numeric forms must also be classified before DNS, even with a proxy.
        let hex = try #require(URL(string: "http://0x7f.0.0.1/p"))
        #expect(denial(policy.decision(for: hex)) == .nonPublicAddress(loopbackAddress, .loopback))
        #expect(resolver.consulted.isEmpty)
    }

    @Test func redirectTargetsAreJudgedByTheFirstRequestRule() throws {
        let policy = PublicFetchPolicy(resolver: TableResolver(table: [
            "ok.example.com": [PublicFetchFixture.publicAddress],
            "intranet.example.com": [PublicFetchFixture.privateAddress]
        ]))
        let redirects = PublicPageRedirects(policy: policy)
        func request(_ value: String) throws -> URLRequest {
            URLRequest(url: try #require(URL(string: value), Comment(rawValue: value)))
        }

        #expect(redirects.allowsRedirect(to: try request("https://ok.example.com/next")))
        #expect(!redirects.allowsRedirect(to: try request("https://intranet.example.com/next")))
        #expect(!redirects.allowsRedirect(to: try request("https://unknown.example.com/next")))
        #expect(!redirects.allowsRedirect(to: try request("file:///etc/passwd")))
        #expect(!redirects.allowsRedirect(to: try request("https://user:pass@ok.example.com/next")))
    }

    @Test func webPageImageServiceIssuesNoRequestWhenTheFirstTargetIsDenied() async throws {
        let session = Self.probeSession()
        let host = Self.uniqueHost("page")
        let page = try #require(URL(string: "https://\(host)/article"))
        let photo = try #require(URL(string: "https://\(host)/photo.jpg"))

        do {
            _ = try await WebPageImageService.images(from: page.absoluteString, session: session,
                                                     policy: PublicFetchFixture.denying(), probe: { _ in [:] })
            Issue.record("A denied first request must not resolve candidates")
        } catch { }
        #expect(PublicFetchProbeProtocol.requests(for: host).isEmpty, "denied target must issue no request")

        let images = try await WebPageImageService.images(from: page.absoluteString, session: session,
                                                          policy: PublicFetchFixture.allowing(), probe: { _ in
            [photo: ChatImageService.ImageDimensions(width: 1280, height: 853)]
        })
        #expect(PublicFetchProbeProtocol.requests(for: host) == [page])
        #expect(images.map(\.url) == [photo.absoluteString])
    }

    @Test func chatImageServiceIssuesNoRequestForANonPublicTarget() async throws {
        let host = Self.uniqueHost("images")
        let url = try #require(URL(string: "https://\(host)/photo.png"))

        let denied = ChatImageService(session: Self.probeSession(), policy: PublicFetchFixture.denying())
        do {
            _ = try await denied.imageData(from: url)
            Issue.record("A denied image target must not be fetched")
        } catch { }
        #expect(PublicFetchProbeProtocol.requests(for: host).isEmpty)

        let allowed = ChatImageService(session: Self.probeSession(), policy: PublicFetchFixture.allowing())
        let data = try await allowed.imageData(from: url)
        #expect(!data.isEmpty)
        #expect(PublicFetchProbeProtocol.requests(for: host) == [url])
    }

    @Test func chatLinkServiceIssuesNoRequestForANonPublicTarget() async throws {
        let host = Self.uniqueHost("preview")
        let url = try #require(URL(string: "https://\(host)/post"))

        let service = ChatLinkService(configuration: Self.probeConfiguration(), policy: PublicFetchFixture.denying())
        do {
            _ = try await service.preview(for: url)
            Issue.record("A denied preview target must not be fetched")
        } catch { }
        #expect(PublicFetchProbeProtocol.requests(for: host).isEmpty)
    }

    private static func probeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PublicFetchProbeProtocol.self]
        return configuration
    }

    private static func probeSession() -> URLSession {
        URLSession(configuration: probeConfiguration())
    }

    private static func uniqueHost(_ prefix: String) -> String {
        "\(prefix)-\(UUID().uuidString.lowercased()).example.com"
    }
}
