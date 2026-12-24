import Foundation
import Darwin

/// Address-level gate for outbound public web fetches.
///
/// One decision function judges the first request and every redirect hop alike: the URL shape must
/// look public, the host must resolve, and for direct connections *every* resolved address must be globally routable.
/// Resolutions are never cached across hops, so an approval cannot outlive the lookup that made it.
public enum PublicAddressFamily: String, Sendable, Equatable {
    case ipv4
    case ipv6
}

public enum PublicAddressRejection: String, Sendable, Equatable {
    case unspecified
    case loopback
    case privateUse
    case linkLocal
    case sharedAddressSpace
    case multicast
    case reserved
    case documentation
    case benchmarking
    case transition
    case nonGlobalUnicast
}

public enum PublicAddressClassification: Sendable, Equatable {
    case publicRoutable
    case rejected(PublicAddressRejection)

    public var rejection: PublicAddressRejection? {
        if case .rejected(let reason) = self { return reason }
        return nil
    }
}

public struct ResolvedAddress: Sendable, Equatable, Hashable {
    public let family: PublicAddressFamily
    public let bytes: [UInt8]

    public init?(family: PublicAddressFamily, bytes: [UInt8]) {
        guard bytes.count == (family == .ipv4 ? 4 : 16) else { return nil }
        self.family = family
        self.bytes = bytes
    }

    /// Parse a textual literal without touching DNS (including BSD hex/octal IPv4 forms accepted by getaddrinfo).
    public init?(literal: String) {
        guard !literal.isEmpty else { return nil }
        var v4 = in_addr()
        if inet_pton(AF_INET, literal, &v4) == 1 {
            let bytes = withUnsafeBytes(of: &v4.s_addr) { Array($0) }
            self.init(family: .ipv4, bytes: bytes)
            return
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, literal, &v6) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            self.init(family: .ipv6, bytes: bytes)
            return
        }
        if !literal.contains(":"),
           literal.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "." || $0 == "x" || $0 == "X") }),
           inet_aton(literal, &v4) == 1 {
            let bytes = withUnsafeBytes(of: &v4.s_addr) { Array($0) }
            self.init(family: .ipv4, bytes: bytes)
            return
        }
        return nil
    }

    public var text: String {
        var storage = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let printed: UnsafePointer<CChar>?
        switch family {
        case .ipv4:
            var value = in_addr()
            withUnsafeMutableBytes(of: &value.s_addr) { $0.copyBytes(from: bytes) }
            printed = inet_ntop(AF_INET, &value, &storage, socklen_t(NI_MAXHOST))
        case .ipv6:
            var value = in6_addr()
            withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: bytes) }
            printed = inet_ntop(AF_INET6, &value, &storage, socklen_t(NI_MAXHOST))
        }
        guard let printed else { return "" }
        return String(cString: printed)
    }

    public var classification: PublicAddressClassification {
        switch family {
        case .ipv4: return Self.classifyIPv4(bytes)
        case .ipv6: return Self.classifyIPv6(bytes)
        }
    }

    var isProxySyntheticAddress: Bool {
        let ipv4: [UInt8]
        if family == .ipv4 {
            ipv4 = bytes
        } else {
            guard bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 255, bytes[11] == 255 else { return false }
            ipv4 = Array(bytes.suffix(4))
        }
        switch Self.classifyIPv4(ipv4).rejection {
        case .benchmarking, .sharedAddressSpace: return true
        default: return false
        }
    }

    static func classifyIPv4(_ bytes: [UInt8]) -> PublicAddressClassification {
        guard bytes.count == 4 else { return .rejected(.reserved) }
        let a = bytes[0], b = bytes[1], c = bytes[2]
        if a == 0 { return .rejected(.unspecified) }
        if a == 127 { return .rejected(.loopback) }
        if a == 10 { return .rejected(.privateUse) }
        if a == 172, (16...31).contains(b) { return .rejected(.privateUse) }
        if a == 192, b == 168 { return .rejected(.privateUse) }
        if a == 169, b == 254 { return .rejected(.linkLocal) }
        if a == 100, (64...127).contains(b) { return .rejected(.sharedAddressSpace) }
        if a == 192, b == 0, c == 0 { return .rejected(.reserved) }
        if a == 192, b == 0, c == 2 { return .rejected(.documentation) }
        if a == 192, b == 88, c == 99 { return .rejected(.reserved) }
        if a == 198, b == 51, c == 100 { return .rejected(.documentation) }
        if a == 203, b == 0, c == 113 { return .rejected(.documentation) }
        if a == 198, (18...19).contains(b) { return .rejected(.benchmarking) }
        if (224...239).contains(a) { return .rejected(.multicast) }
        if a >= 240 { return .rejected(.reserved) }
        return .publicRoutable
    }

    static func classifyIPv6(_ bytes: [UInt8]) -> PublicAddressClassification {
        guard bytes.count == 16 else { return .rejected(.reserved) }
        func zeroPrefix(_ count: Int) -> Bool { bytes[0..<count].allSatisfy { $0 == 0 } }
        if zeroPrefix(16) { return .rejected(.unspecified) }
        if zeroPrefix(15), bytes[15] == 1 { return .rejected(.loopback) }
        // ::ffff:a.b.c.d and ::a.b.c.d must never smuggle an embedded IPv4 target past the gate.
        if zeroPrefix(10), bytes[10] == 0xff, bytes[11] == 0xff { return .rejected(.transition) }
        if zeroPrefix(12) { return .rejected(.transition) }
        // 64:ff9b::/96 NAT64
        if bytes[0] == 0x00, bytes[1] == 0x64, bytes[2] == 0xff, bytes[3] == 0x9b,
           bytes[4..<12].allSatisfy({ $0 == 0 }) { return .rejected(.transition) }
        if (bytes[0] & 0xfe) == 0xfc { return .rejected(.privateUse) }                 // fc00::/7 ULA
        if bytes[0] == 0xfe, (bytes[1] & 0xc0) == 0x80 { return .rejected(.linkLocal) } // fe80::/10
        if bytes[0] == 0xff { return .rejected(.multicast) }
        if bytes[0] == 0x20, bytes[1] == 0x01 {
            if bytes[2] == 0x0d, bytes[3] == 0xb8 { return .rejected(.documentation) }  // 2001:db8::/32
            if bytes[2] == 0x00, bytes[3] == 0x00 { return .rejected(.transition) }     // 2001::/32 Teredo
            if bytes[2] == 0x00, bytes[3] == 0x02 { return .rejected(.benchmarking) }   // 2001:2::/48
            if bytes[2] == 0x00, (bytes[3] & 0xf0) == 0x10 { return .rejected(.reserved) } // 2001:10::/28 ORCHID
            if bytes[2] == 0x00, (bytes[3] & 0xf0) == 0x20 { return .rejected(.reserved) } // 2001:20::/28 ORCHIDv2
        }
        if bytes[0] == 0x20, bytes[1] == 0x02 { return .rejected(.transition) }         // 2002::/16 6to4
        if (bytes[0] & 0xe0) == 0x20 { return .publicRoutable }                        // 2000::/3
        return .rejected(.nonGlobalUnicast)
    }
}

/// Injectable name resolution so the gate can be verified offline.
public protocol PublicHostResolving: Sendable {
    func addresses(for host: String) -> [ResolvedAddress]
}

public struct SystemHostResolver: PublicHostResolving {
    public init() {}

    public func addresses(for host: String) -> [ResolvedAddress] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &first) == 0, let first else { return [] }
        defer { freeaddrinfo(first) }
        var seen = Set<ResolvedAddress>()
        var resolved: [ResolvedAddress] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            let info = entry.pointee
            let address: ResolvedAddress?
            switch info.ai_family {
            case AF_INET:
                let value = UnsafeRawPointer(info.ai_addr).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                address = ResolvedAddress(family: .ipv4, bytes: withUnsafeBytes(of: value.s_addr) { Array($0) })
            case AF_INET6:
                let value = UnsafeRawPointer(info.ai_addr).assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
                address = ResolvedAddress(family: .ipv6, bytes: withUnsafeBytes(of: value) { Array($0) })
            default:
                // An address family we cannot classify fails the whole lookup instead of being skipped.
                return []
            }
            if let address, seen.insert(address).inserted { resolved.append(address) }
            cursor = info.ai_next
        }
        return resolved
    }
}

public enum PublicFetchDenial: Sendable, Equatable {
    case malformedURL
    case unresolvedHost
    case nonPublicAddress(ResolvedAddress, PublicAddressRejection)
}

public struct PublicFetchDecision: Sendable, Equatable {
    public let isAllowed: Bool
    public let denial: PublicFetchDenial?
    public let addresses: [ResolvedAddress]

    static func allowed(_ addresses: [ResolvedAddress]) -> Self {
        Self(isAllowed: true, denial: nil, addresses: addresses)
    }

    static func denied(_ denial: PublicFetchDenial) -> Self {
        Self(isAllowed: false, denial: denial, addresses: [])
    }
}

public struct PublicFetchPolicy: Sendable {
    public typealias ShapeRule = @Sendable (URL) -> Bool

    /// Production gate: it also honours the user's system proxy, because a fake-IP proxy answers every
    /// name with its own reserved range and the proxy performs the real lookup.
    public static let shared = PublicFetchPolicy(proxyResolver: SystemProxyResolver())

    private let shapeAllows: ShapeRule
    private let resolver: any PublicHostResolving
    private let proxyResolver: (any PublicFetchProxyResolving)?

    public init(shapeAllows: @escaping ShapeRule = PublicFetchPolicy.standardShapeAllows,
                resolver: any PublicHostResolving = SystemHostResolver(),
                proxyResolver: (any PublicFetchProxyResolving)? = nil) {
        self.shapeAllows = shapeAllows
        self.resolver = resolver
        self.proxyResolver = proxyResolver
    }

    /// Shape-only validation before using a URL locally or sending it to a provider.
    /// Local connections still require a route-aware decision for every hop.
    public static func publicURL(_ value: String) -> URL? {
        guard value.count <= 4096, let url = URL(string: value),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              host.contains("."), !host.contains(":"), !host.allSatisfy({ $0.isNumber || $0 == "." }),
              ResolvedAddress(literal: host) == nil,
              let tld = host.split(separator: ".").last, tld.first?.isNumber != true,
              !["localhost", "local", "internal", "test", "invalid"].contains(String(tld)) else { return nil }
        return url
    }

    /// Public HTTP(S) URL without credentials, without a bare IP literal and without an
    /// internal-only host suffix.
    public static let standardShapeAllows: ShapeRule = { url in
        publicURL(url.absoluteString) != nil
    }

    public func decision(for url: URL) -> PublicFetchDecision {
        decision(for: url, route: proxyResolver?.route(for: url) ?? .direct)
    }

    func decision(for url: URL, route: @autoclosure () -> PublicFetchProxyRoute) -> PublicFetchDecision {
        guard shapeAllows(url) else { return .denied(.malformedURL) }
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else { return .denied(.malformedURL) }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // A scoped address carries a zone identifier that must never reach the socket.
        guard !host.isEmpty, !host.contains("%") else { return .denied(.malformedURL) }

        let addresses: [ResolvedAddress]
        if let literal = ResolvedAddress(literal: host) {
            // An IP literal never reaches DNS (nor a fake-IP resolver), so always classify it directly.
            if let rejection = literal.classification.rejection {
                return .denied(.nonPublicAddress(literal, rejection))
            }
            addresses = [literal]
        } else {
            addresses = resolver.addresses(for: host)
        }
        guard !addresses.isEmpty else { return .denied(.unresolvedHost) }
        // Only the proxy selected for this URL can interpret fake-IP answers. Exceptions,
        // scheme mismatches and PAC DIRECT must still pass the full address gate.
        let proxied = if case .proxy = route() { true } else { false }
        for address in addresses {
            if proxied && address.isProxySyntheticAddress { continue }
            if let rejection = address.classification.rejection {
                // One non-public answer poisons the whole host: never connect to a mixed record set.
                return .denied(.nonPublicAddress(address, rejection))
            }
        }
        return .allowed(addresses)
    }

    public func allows(_ url: URL) -> Bool {
        decision(for: url).isAllowed
    }

    /// Validate immediately before a connection attempt; an earlier decision is never reused.
    @discardableResult
    public func validate(_ url: URL) throws -> URL {
        let outcome = decision(for: url)
        if outcome.isAllowed { return url }
        switch outcome.denial {
        case .unresolvedHost: throw URLError(.cannotFindHost)
        default: throw URLError(.unsupportedURL)
        }
    }
}

/// Redirect gate shared by every public fetch session in this module.
final class PublicPageRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    private let policy: PublicFetchPolicy

    init(policy: PublicFetchPolicy = .shared) {
        self.policy = policy
        super.init()
    }

    /// A redirect target is judged by exactly the rule that judged the first request.
    func allowsRedirect(to request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        return policy.allows(url)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(allowsRedirect(to: request) ? request : nil)
    }
}
