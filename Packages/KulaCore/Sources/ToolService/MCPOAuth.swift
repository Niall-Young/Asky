import Foundation
import CryptoKit
import Darwin
import Security
import os
import Contracts
import LocalStore

// MARK: - Secret Storage

/// Abstraction over Keychain storage for MCP OAuth tokens and client secrets, enabling isolated unit tests.
public protocol MCPSecretStore: Sendable {
    func get(account: String) throws -> String?
    func set(_ secret: String, account: String) throws
    func delete(account: String)
}

/// Production secret store backed by Asky's signed macOS Keychain namespace.
public struct MCPKeychainSecretStore: MCPSecretStore, Sendable {
    private let keychain: Keychain

    public init(keychain: Keychain = Keychain()) {
        self.keychain = keychain
    }

    public func get(account: String) throws -> String? {
        try keychain.read(account: account, allowInteraction: true)
    }

    public func set(_ secret: String, account: String) throws {
        try keychain.set(secret, account: account)
    }

    public func delete(account: String) {
        keychain.delete(account: account)
    }
}

/// Thread-safe ephemeral secret store for automated tests.
public final class MCPInMemorySecretStore: MCPSecretStore, Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [String: String]())

    public init() {}

    public func get(account: String) throws -> String? {
        values.withLock { $0[account] }
    }

    public func set(_ secret: String, account: String) throws {
        values.withLock { $0[account] = secret }
    }

    public func delete(account: String) {
        values.withLock { _ = $0.removeValue(forKey: account) }
    }
}

// MARK: - Auth Challenge & Error

/// Parsed `WWW-Authenticate: Bearer ...` challenge parameters (RFC 6750 / RFC 9728).
public struct WWWAuthenticateChallenge: Sendable, Equatable {
    public var resourceMetadataURL: URL?
    public var authorizationURI: URL?
    public var scope: String?
    public var error: String?
    public var errorDescription: String?
    public var realm: String?

    public init(
        resourceMetadataURL: URL? = nil,
        authorizationURI: URL? = nil,
        scope: String? = nil,
        error: String? = nil,
        errorDescription: String? = nil,
        realm: String? = nil
    ) {
        self.resourceMetadataURL = resourceMetadataURL
        self.authorizationURI = authorizationURI
        self.scope = scope
        self.error = error
        self.errorDescription = errorDescription
        self.realm = realm
    }

    /// Parses one or more `WWW-Authenticate` challenge headers and extracts the Bearer challenge parameters.
    public static func parse(_ rawHeader: String?) -> WWWAuthenticateChallenge? {
        guard let rawHeader else { return nil }
        let trimmed = rawHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Locate the "Bearer" scheme (case-insensitive, at start or after comma/whitespace).
        let chars = Array(trimmed)
        let lower = Array(trimmed.lowercased())
        let bearer = Array("bearer")
        var bearerStart: Int?

        var i = 0
        var inQuotes = false
        while i + bearer.count <= lower.count {
            let ch = chars[i]
            if ch == "\"" {
                inQuotes.toggle()
                i += 1
                continue
            }
            if !inQuotes {
                let validBefore = (i == 0) || chars[i - 1].isWhitespace || chars[i - 1] == ","
                let matchesBearer = Array(lower[i..<(i + bearer.count)]) == bearer
                let afterIdx = i + bearer.count
                let validAfter = (afterIdx == lower.count) || chars[afterIdx].isWhitespace || chars[afterIdx] == ","
                if validBefore && matchesBearer && validAfter {
                    bearerStart = afterIdx
                    break
                }
            }
            i += 1
        }

        guard let start = bearerStart else { return nil }
        var params: [String: String] = [:]
        var idx = start
        let count = chars.count

        while idx < count {
            // Skip commas and whitespace
            while idx < count && (chars[idx].isWhitespace || chars[idx] == ",") {
                idx += 1
            }
            if idx >= count { break }

            // Parse key
            let keyStart = idx
            while idx < count && !chars[idx].isWhitespace && chars[idx] != "=" && chars[idx] != "," {
                idx += 1
            }
            let key = String(chars[keyStart..<idx]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            // Skip whitespace after key
            while idx < count && chars[idx].isWhitespace { idx += 1 }

            // If there's no `=`, we hit the start of another auth scheme (e.g. `Basic realm=...`).
            guard idx < count, chars[idx] == "=" else {
                break
            }
            idx += 1 // skip '='

            while idx < count && chars[idx].isWhitespace { idx += 1 }
            guard idx < count else { break }

            let value: String
            if chars[idx] == "\"" {
                idx += 1 // skip opening quote
                var buf = ""
                while idx < count {
                    if chars[idx] == "\\", idx + 1 < count {
                        idx += 1
                        buf.append(chars[idx])
                        idx += 1
                    } else if chars[idx] == "\"" {
                        idx += 1
                        break
                    } else {
                        buf.append(chars[idx])
                        idx += 1
                    }
                }
                value = buf
            } else {
                let valStart = idx
                while idx < count && chars[idx] != "," && !chars[idx].isWhitespace {
                    idx += 1
                }
                value = String(chars[valStart..<idx])
            }
            if !key.isEmpty {
                params[key] = value
            }
        }

        return WWWAuthenticateChallenge(
            resourceMetadataURL: params["resource_metadata"].flatMap(URL.init(string:)),
            authorizationURI: params["authorization_uri"].flatMap(URL.init(string:)),
            scope: params["scope"].flatMap { $0.isEmpty ? nil : $0 },
            error: params["error"].flatMap { $0.isEmpty ? nil : $0 },
            errorDescription: params["error_description"].flatMap { $0.isEmpty ? nil : $0 },
            realm: params["realm"].flatMap { $0.isEmpty ? nil : $0 }
        )
    }
}

/// Raised when a remote MCP server requires OAuth 2.1 login or step-up scope authorization (HTTP 401 / 403).
public struct MCPAuthChallengeError: LocalizedError, Sendable, Equatable {
    public let statusCode: Int
    public let challenge: WWWAuthenticateChallenge?
    public let detail: String

    public init(statusCode: Int, challenge: WWWAuthenticateChallenge? = nil, detail: String? = nil) {
        self.statusCode = statusCode
        self.challenge = challenge
        if let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.detail = detail
        } else if let desc = challenge?.errorDescription, !desc.isEmpty {
            self.detail = desc
        } else if statusCode == 403 {
            self.detail = CoreLocalization.text("该 MCP 服务需要重新授权更大权限，请在「设置 › MCP」中重新登录")
        } else {
            self.detail = CoreLocalization.text("该 MCP 服务需要登录授权，请在「设置 › MCP」中点击登录授权")
        }
    }

    public var errorDescription: String? { detail }
}

// MARK: - Discovery Metadata Models

/// OAuth 2.0 Protected Resource Metadata (RFC 9728).
public struct MCPProtectedResourceMetadata: Codable, Sendable, Equatable {
    public var resource: String?
    public var authorizationServers: [String]
    public var scopesSupported: [String]
    public var resourceName: String?

    enum CodingKeys: String, CodingKey {
        case resource
        case authorizationServers = "authorization_servers"
        case scopesSupported = "scopes_supported"
        case resourceName = "resource_name"
    }

    public init(
        resource: String? = nil,
        authorizationServers: [String] = [],
        scopesSupported: [String] = [],
        resourceName: String? = nil
    ) {
        self.resource = resource
        self.authorizationServers = authorizationServers
        self.scopesSupported = scopesSupported
        self.resourceName = resourceName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        resource = try c.decodeIfPresent(String.self, forKey: .resource)
        authorizationServers = try c.decodeIfPresent([String].self, forKey: .authorizationServers) ?? []
        scopesSupported = try c.decodeIfPresent([String].self, forKey: .scopesSupported) ?? []
        resourceName = try c.decodeIfPresent(String.self, forKey: .resourceName)
    }
}

/// OAuth 2.0 Authorization Server Metadata (RFC 8414 / OIDC Discovery).
public struct MCPAuthorizationServerMetadata: Codable, Sendable, Equatable {
    public var issuer: String?
    public var authorizationEndpoint: URL
    public var tokenEndpoint: URL
    public var registrationEndpoint: URL?
    public var revocationEndpoint: URL?
    public var scopesSupported: [String]
    public var codeChallengeMethodsSupported: [String]
    public var tokenEndpointAuthMethodsSupported: [String]

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case registrationEndpoint = "registration_endpoint"
        case revocationEndpoint = "revocation_endpoint"
        case scopesSupported = "scopes_supported"
        case codeChallengeMethodsSupported = "code_challenge_methods_supported"
        case tokenEndpointAuthMethodsSupported = "token_endpoint_auth_methods_supported"
    }

    public init(
        issuer: String? = nil,
        authorizationEndpoint: URL,
        tokenEndpoint: URL,
        registrationEndpoint: URL? = nil,
        revocationEndpoint: URL? = nil,
        scopesSupported: [String] = [],
        codeChallengeMethodsSupported: [String] = ["S256"],
        tokenEndpointAuthMethodsSupported: [String] = []
    ) {
        self.issuer = issuer
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.registrationEndpoint = registrationEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.scopesSupported = scopesSupported
        self.codeChallengeMethodsSupported = codeChallengeMethodsSupported
        self.tokenEndpointAuthMethodsSupported = tokenEndpointAuthMethodsSupported
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        issuer = try c.decodeIfPresent(String.self, forKey: .issuer)
        authorizationEndpoint = try c.decode(URL.self, forKey: .authorizationEndpoint)
        tokenEndpoint = try c.decode(URL.self, forKey: .tokenEndpoint)
        registrationEndpoint = try c.decodeIfPresent(URL.self, forKey: .registrationEndpoint)
        revocationEndpoint = try c.decodeIfPresent(URL.self, forKey: .revocationEndpoint)
        scopesSupported = try c.decodeIfPresent([String].self, forKey: .scopesSupported) ?? []
        codeChallengeMethodsSupported = try c.decodeIfPresent([String].self, forKey: .codeChallengeMethodsSupported) ?? []
        tokenEndpointAuthMethodsSupported = try c.decodeIfPresent([String].self, forKey: .tokenEndpointAuthMethodsSupported) ?? []
    }
}

/// Resolved OAuth discovery context for a remote MCP server.
public struct MCPOAuthDiscoveryResult: Sendable, Equatable {
    public var resourceURI: String
    public var protectedResource: MCPProtectedResourceMetadata?
    public var authorizationServer: MCPAuthorizationServerMetadata
    public var scope: String?

    public init(
        resourceURI: String,
        protectedResource: MCPProtectedResourceMetadata?,
        authorizationServer: MCPAuthorizationServerMetadata,
        scope: String?
    ) {
        self.resourceURI = resourceURI
        self.protectedResource = protectedResource
        self.authorizationServer = authorizationServer
        self.scope = scope
    }
}

// MARK: - Stored Credentials (Keychain Only)

/// Complete OAuth credential record stored securely in macOS Keychain for a single MCP server.
public struct MCPOAuthStoredCredentials: Codable, Sendable, Equatable {
    public var accessToken: String
    public var tokenType: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var scope: String?
    public var resource: String?
    public var issuer: String?
    public var tokenEndpoint: String
    public var revocationEndpoint: String?
    public var clientID: String
    public var clientSecret: String?
    public var tokenEndpointAuthMethod: String
    public var redirectURI: String?

    public init(
        accessToken: String,
        tokenType: String = "Bearer",
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        scope: String? = nil,
        resource: String? = nil,
        issuer: String? = nil,
        tokenEndpoint: String,
        revocationEndpoint: String? = nil,
        clientID: String,
        clientSecret: String? = nil,
        tokenEndpointAuthMethod: String = "none",
        redirectURI: String? = nil
    ) {
        self.accessToken = accessToken
        self.tokenType = tokenType
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
        self.resource = resource
        self.issuer = issuer
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.tokenEndpointAuthMethod = tokenEndpointAuthMethod
        self.redirectURI = redirectURI
    }

    public func isExpiringSoon(within leeway: TimeInterval = 60, now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) <= leeway
    }
}

/// Non-sensitive summary returned after an interactive OAuth sign-in succeeds.
public struct MCPOAuthSessionSummary: Sendable, Equatable {
    public var issuer: String?
    public var scope: String?
    public var expiresAt: Date?
    public var hasRefreshToken: Bool

    public init(issuer: String?, scope: String?, expiresAt: Date?, hasRefreshToken: Bool) {
        self.issuer = issuer
        self.scope = scope
        self.expiresAt = expiresAt
        self.hasRefreshToken = hasRefreshToken
    }
}

// MARK: - PKCE & Encoding Helpers

public enum MCPOAuthPKCE {
    public struct Pair: Sendable, Equatable {
        public let verifier: String
        public let challenge: String
        public let method: String
    }

    public static func generatePair() -> Pair {
        let verifier = randomURLSafeToken(byteCount: 48)
        let challenge = challengeS256(for: verifier)
        return Pair(verifier: verifier, challenge: challenge, method: "S256")
    }

    public static func challengeS256(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    public static func randomURLSafeToken(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if status != errSecSuccess {
            for i in 0..<byteCount {
                bytes[i] = UInt8.random(in: 0...255)
            }
        }
        return base64URLEncode(Data(bytes))
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func formURLEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func formBody(_ pairs: [(String, String)]) -> Data {
        let encoded = pairs.map { "\(formURLEncode($0.0))=\(formURLEncode($0.1))" }.joined(separator: "&")
        return Data(encoded.utf8)
    }
}

// MARK: - OAuth Discovery

public enum MCPOAuthDiscovery {
    /// Returns the canonical RFC 8707 resource URI for an MCP endpoint (scheme + host + port + path, no fragment).
    public static func canonicalResourceURI(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return url.absoluteString
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        if components.path == "/" {
            components.path = ""
        }
        return components.url?.absoluteString ?? url.absoluteString
    }

    /// Computes RFC 9728 Protected Resource Metadata candidate URLs in spec priority order.
    public static func protectedResourceCandidateURLs(for serverURL: URL, challenge: WWWAuthenticateChallenge?) -> [URL] {
        var candidates: [URL] = []
        if let explicit = challenge?.resourceMetadataURL {
            candidates.append(explicit)
        }
        if let origin = originURL(of: serverURL) {
            let trimmedPath = serverURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !trimmedPath.isEmpty {
                if let pathScoped = URL(string: "\(origin.absoluteString)/.well-known/oauth-protected-resource/\(trimmedPath)") {
                    candidates.append(pathScoped)
                }
            }
            if let rootScoped = URL(string: "\(origin.absoluteString)/.well-known/oauth-protected-resource") {
                candidates.append(rootScoped)
            }
        }
        return deduplicated(candidates)
    }

    /// Computes RFC 8414 & OIDC Authorization Server Metadata candidate URLs in spec priority order.
    public static func authorizationServerCandidateURLs(
        issuerURLs: [URL],
        authorizationURI: URL?,
        fallbackServerURL: URL
    ) -> [URL] {
        var candidates: [URL] = []
        if let authURI = authorizationURI {
            if authURI.path.contains("/.well-known/") {
                candidates.append(authURI)
            } else {
                candidates.append(contentsOf: wellKnownURLs(forIssuer: authURI))
            }
        }
        for issuer in issuerURLs {
            if issuer.path.contains("/.well-known/") {
                candidates.append(issuer)
            } else {
                candidates.append(contentsOf: wellKnownURLs(forIssuer: issuer))
            }
        }
        if issuerURLs.isEmpty, let origin = originURL(of: fallbackServerURL) {
            candidates.append(contentsOf: wellKnownURLs(forIssuer: origin))
        }
        return deduplicated(candidates)
    }

    /// Performs RFC 9728 + RFC 8414/OIDC discovery for an MCP server URL.
    public static func discover(
        serverURL: URL,
        oauthConfig: MCPOAuthConfig,
        challenge: WWWAuthenticateChallenge?,
        session: URLSession
    ) async throws -> MCPOAuthDiscoveryResult {
        var activeChallenge = challenge
        if activeChallenge == nil {
            activeChallenge = await probeChallenge(serverURL: serverURL, session: session)
        }

        // 1. Protected Resource Metadata (RFC 9728)
        var prm: MCPProtectedResourceMetadata?
        for candidate in protectedResourceCandidateURLs(for: serverURL, challenge: activeChallenge) {
            if let fetched = await fetchJSON(MCPProtectedResourceMetadata.self, from: candidate, session: session) {
                prm = fetched
                break
            }
        }

        // 2. Authorization Server Metadata (RFC 8414 / OIDC)
        let issuerURLs = (prm?.authorizationServers ?? []).compactMap(URL.init(string:))
        let asCandidates = authorizationServerCandidateURLs(
            issuerURLs: issuerURLs,
            authorizationURI: activeChallenge?.authorizationURI,
            fallbackServerURL: serverURL
        )

        var asMetadata: MCPAuthorizationServerMetadata?
        for candidate in asCandidates {
            if let fetched = await fetchJSON(MCPAuthorizationServerMetadata.self, from: candidate, session: session) {
                asMetadata = fetched
                break
            }
        }

        // 3. MCP 2025-03-26 fallback: default /authorize, /token, /register on the authorization server or MCP origin
        let resolvedAS: MCPAuthorizationServerMetadata
        if let asMetadata {
            resolvedAS = asMetadata
        } else if let fallbackBase = issuerURLs.first.flatMap(originURL(of:)) ?? originURL(of: serverURL),
                  let authEP = URL(string: "\(fallbackBase.absoluteString)/authorize"),
                  let tokenEP = URL(string: "\(fallbackBase.absoluteString)/token") {
            resolvedAS = MCPAuthorizationServerMetadata(
                issuer: fallbackBase.absoluteString,
                authorizationEndpoint: authEP,
                tokenEndpoint: tokenEP,
                registrationEndpoint: URL(string: "\(fallbackBase.absoluteString)/register"),
                codeChallengeMethodsSupported: ["S256"]
            )
        } else {
            throw ToolError(.unavailable, CoreLocalization.text("无法发现该 MCP 服务的 OAuth 授权配置"))
        }

        let resourceURI: String
        if let prmResource = prm?.resource?.trimmingCharacters(in: .whitespacesAndNewlines), !prmResource.isEmpty {
            resourceURI = prmResource
        } else {
            resourceURI = canonicalResourceURI(for: serverURL)
        }

        // Scope priority per MCP Authorization spec:
        // 1. Explicit user config -> 2. WWW-Authenticate scope -> 3. PRM scopes_supported -> nil
        let selectedScope: String?
        if !oauthConfig.scopes.isEmpty {
            selectedScope = oauthConfig.scopes.joined(separator: " ")
        } else if let challengeScope = activeChallenge?.scope?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !challengeScope.isEmpty {
            selectedScope = challengeScope
        } else if let prmScopes = prm?.scopesSupported, !prmScopes.isEmpty {
            selectedScope = prmScopes.joined(separator: " ")
        } else {
            selectedScope = nil
        }

        return MCPOAuthDiscoveryResult(
            resourceURI: resourceURI,
            protectedResource: prm,
            authorizationServer: resolvedAS,
            scope: selectedScope
        )
    }

    private static func probeChallenge(serverURL: URL, session: URLSession) async -> WWWAuthenticateChallenge? {
        var req = URLRequest(url: serverURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = MCPClientProtocol.request(id: 1, method: "initialize", params: MCPClientProtocol.initializeParams()).canonicalData()
        guard let (_, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 401 || http.statusCode == 403 else {
            return nil
        }
        return WWWAuthenticateChallenge.parse(http.value(forHTTPHeaderField: "WWW-Authenticate"))
    }

    private static func fetchJSON<T: Decodable>(_ type: T.Type, from url: URL, session: URLSession) async -> T? {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(MCPClientProtocol.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func wellKnownURLs(forIssuer issuer: URL) -> [URL] {
        guard let origin = originURL(of: issuer) else { return [] }
        let trimmedPath = issuer.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var urls: [URL] = []
        if !trimmedPath.isEmpty {
            if let u = URL(string: "\(origin.absoluteString)/.well-known/oauth-authorization-server/\(trimmedPath)") {
                urls.append(u)
            }
            if let u = URL(string: "\(origin.absoluteString)/.well-known/openid-configuration/\(trimmedPath)") {
                urls.append(u)
            }
            if let u = URL(string: "\(origin.absoluteString)/\(trimmedPath)/.well-known/openid-configuration") {
                urls.append(u)
            }
        }
        if let u = URL(string: "\(origin.absoluteString)/.well-known/oauth-authorization-server") {
            urls.append(u)
        }
        if let u = URL(string: "\(origin.absoluteString)/.well-known/openid-configuration") {
            urls.append(u)
        }
        return urls
    }

    static func originURL(of url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = url.port
        return components.url
    }

    private static func deduplicated(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }
}

// MARK: - Loopback OAuth Callback Server (RFC 8252)

/// Received query parameters from the OAuth authorization redirect to `http://127.0.0.1:<port>/callback`.
public struct MCPOAuthCallbackResult: Sendable, Equatable {
    public let code: String
    public let state: String
    public let issuer: String?
}

/// Minimal IPv4 loopback (`127.0.0.1`) HTTP/1.1 callback listener for native desktop OAuth 2.1 login.
public final class MCPOAuthLoopbackServer: Sendable {
    private let listenFD: Int32
    public let port: UInt16
    private let closed = OSAllocatedUnfairLock(initialState: false)

    public var redirectURI: String {
        "http://127.0.0.1:\(port)/callback"
    }

    /// Binds to `127.0.0.1` on an OS-assigned ephemeral port (when `preferredPort == nil`) or a fixed port.
    public init(preferredPort: Int? = nil) throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ToolError(.unavailable, CoreLocalization.text("无法启动本地 OAuth 回调监听服务"))
        }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(preferredPort ?? 0).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            if let preferredPort {
                throw ToolError(.unavailable, CoreLocalization.format("本地 OAuth 回调端口 %d 已被占用，请更换端口后重试", preferredPort))
            }
            throw ToolError(.unavailable, CoreLocalization.text("无法启动本地 OAuth 回调监听服务"))
        }

        guard Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw ToolError(.unavailable, CoreLocalization.text("无法启动本地 OAuth 回调监听服务"))
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &len)
            }
        }
        guard nameResult == 0 else {
            Darwin.close(fd)
            throw ToolError(.unavailable, CoreLocalization.text("无法获取本地 OAuth 回调端口"))
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)
    }

    deinit {
        stop()
    }

    public func stop() {
        let shouldClose = closed.withLock { isClosed -> Bool in
            if isClosed { return false }
            isClosed = true
            return true
        }
        if shouldClose {
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }
    }

    /// Waits for the browser redirect to `/callback`, validates `state` and optional `iss`, and sends a clean HTML page.
    public func awaitCallback(
        expectedState: String,
        expectedIssuer: String?,
        timeout: TimeInterval = 300
    ) async throws -> MCPOAuthCallbackResult {
        defer { stop() }
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) { [self] in
                try self.blockingWaitForCallback(
                    expectedState: expectedState,
                    expectedIssuer: expectedIssuer,
                    timeout: timeout
                )
            }.value
        } onCancel: { [self] in
            self.stop()
        }
    }

    private func blockingWaitForCallback(
        expectedState: String,
        expectedIssuer: String?,
        timeout: TimeInterval
    ) throws -> MCPOAuthCallbackResult {
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            if closed.withLock({ $0 }) || Task.isCancelled {
                throw CancellationError()
            }

            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, 120)
            if ready < 0 {
                if errno == EINTR { continue }
                if closed.withLock({ $0 }) { throw CancellationError() }
                throw ToolError(.unavailable, CoreLocalization.text("本地 OAuth 回调监听异常中断"))
            }
            if ready == 0 { continue }

            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                if closed.withLock({ $0 }) { throw CancellationError() }
                continue
            }

            defer { Darwin.close(clientFD) }

            var tv = timeval(tv_sec: 5, tv_usec: 0)
            _ = setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            guard let rawRequest = readHTTPRequestHead(from: clientFD),
                  let firstLine = rawRequest.split(whereSeparator: \.isNewline).first else {
                continue
            }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2, parts[0] == "GET" else {
                writeHTTPResponse(to: clientFD, status: "405 Method Not Allowed", body: "Method Not Allowed", contentType: "text/plain; charset=utf-8")
                continue
            }
            let target = String(parts[1])
            guard let components = URLComponents(string: "http://127.0.0.1\(target)") else {
                writeHTTPResponse(to: clientFD, status: "400 Bad Request", body: "Bad Request", contentType: "text/plain; charset=utf-8")
                continue
            }

            // Ignore browser auxiliary requests like /favicon.ico.
            guard components.path == "/callback" || components.path == "/callback/" else {
                writeHTTPResponse(to: clientFD, status: "404 Not Found", body: "Not Found", contentType: "text/plain; charset=utf-8")
                continue
            }

            var query: [String: String] = [:]
            for item in components.queryItems ?? [] {
                if let value = item.value {
                    query[item.name] = value
                }
            }

            if let oauthError = query["error"], !oauthError.isEmpty {
                let desc = query["error_description"] ?? oauthError
                writeHTMLResult(
                    to: clientFD,
                    status: "400 Bad Request",
                    title: CoreLocalization.text("授权未完成"),
                    message: CoreLocalization.format("服务返回授权错误：%@", desc)
                )
                throw ToolError(.permissionDenied, CoreLocalization.format("OAuth 授权失败：%@", desc))
            }

            guard let returnedState = query["state"], returnedState == expectedState else {
                writeHTMLResult(
                    to: clientFD,
                    status: "400 Bad Request",
                    title: CoreLocalization.text("授权校验失败"),
                    message: CoreLocalization.text("OAuth 状态校验不匹配，请返回 Asky 重新发起登录")
                )
                throw ToolError(.permissionDenied, CoreLocalization.text("OAuth 状态校验不匹配，请重试登录"))
            }

            if let returnedIss = query["iss"], !returnedIss.isEmpty,
               let expectedIssuer, !expectedIssuer.isEmpty,
               returnedIss.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                   != expectedIssuer.trimmingCharacters(in: CharacterSet(charactersIn: "/")) {
                writeHTMLResult(
                    to: clientFD,
                    status: "400 Bad Request",
                    title: CoreLocalization.text("授权校验失败"),
                    message: CoreLocalization.text("OAuth 签发方不匹配，已中止授权")
                )
                throw ToolError(.permissionDenied, CoreLocalization.text("OAuth 签发方校验失败"))
            }

            guard let code = query["code"], !code.isEmpty else {
                writeHTMLResult(
                    to: clientFD,
                    status: "400 Bad Request",
                    title: CoreLocalization.text("授权未完成"),
                    message: CoreLocalization.text("未收到授权码，请返回 Asky 重试")
                )
                throw ToolError(.protocolError, CoreLocalization.text("OAuth 回调缺少授权码"))
            }

            writeHTMLResult(
                to: clientFD,
                status: "200 OK",
                title: CoreLocalization.text("授权成功"),
                message: CoreLocalization.text("已将授权凭据安全传回 Asky，现在可以关闭此页面")
            )
            return MCPOAuthCallbackResult(code: code, state: returnedState, issuer: query["iss"])
        }

        throw ToolError(.timeout, CoreLocalization.text("等待浏览器授权超时，请重试"))
    }

    private func readHTTPRequestHead(from fd: Int32) -> String? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let separator = Data("\r\n\r\n".utf8)
        while buffer.count < 16_384 {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.range(of: separator) != nil { break }
        }
        guard !buffer.isEmpty else { return nil }
        return String(decoding: buffer, as: UTF8.self)
    }

    private func writeHTMLResult(to fd: Int32, status: String, title: String, message: String) {
        let safeTitle = htmlEscape(title)
        let safeMessage = htmlEscape(message)
        let html = """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Asky — \(safeTitle)</title>
        <style>
        :root { color-scheme: light dark; }
        body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; margin: 0; min-height: 100vh; display: grid; place-items: center; background: #f6f6f7; color: #1d1d1f; }
        @media (prefers-color-scheme: dark) { body { background: #161618; color: #f5f5f7; } .card { background: #222226; border-color: rgba(255,255,255,0.1); } }
        .card { max-width: 420px; padding: 28px 32px; border-radius: 16px; background: #ffffff; border: 1px solid rgba(0,0,0,0.08); box-shadow: 0 10px 30px rgba(0,0,0,0.06); text-align: center; }
        h1 { font-size: 20px; margin: 0 0 10px; font-weight: 600; }
        p { font-size: 14px; line-height: 1.6; margin: 0; opacity: 0.78; }
        </style>
        </head>
        <body>
        <div class="card">
        <h1>\(safeTitle)</h1>
        <p>\(safeMessage)</p>
        </div>
        </body>
        </html>
        """
        writeHTTPResponse(to: fd, status: status, body: html, contentType: "text/html; charset=utf-8")
    }

    private func writeHTTPResponse(to fd: Int32, status: String, body: String, contentType: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var responseData = Data(header.utf8)
        responseData.append(bodyData)
        responseData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < responseData.count {
                let written = Darwin.send(fd, base.advanced(by: sent), responseData.count - sent, 0)
                if written <= 0 { break }
                sent += written
            }
        }
    }

    private func htmlEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - OAuth Coordinator

/// Coordinates OAuth 2.1 discovery, Dynamic Client Registration (RFC 7591), PKCE loopback login,
/// Keychain token storage, single-flight silent refresh, and revocation for MCP HTTP servers.
public actor MCPOAuthCoordinator {
    public typealias BrowserOpener = @Sendable (URL) async -> Bool

    private let secrets: any MCPSecretStore
    private let session: URLSession
    private let browserOpener: BrowserOpener
    private var inFlightRefreshes: [String: Task<String?, Error>] = [:]
    private var activeLoopbacks: [String: MCPOAuthLoopbackServer] = [:]
    private var lastChallenges: [String: WWWAuthenticateChallenge] = [:]

    public init(
        secrets: any MCPSecretStore = MCPKeychainSecretStore(),
        session: URLSession? = nil,
        browserOpener: BrowserOpener? = nil
    ) {
        self.secrets = secrets
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 60
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: cfg)
        }
        self.browserOpener = browserOpener ?? { _ in false }
    }

    public static func tokenAccount(for serverID: String) -> String {
        "mcp.oauth.token.\(serverID)"
    }

    public static func manualClientSecretAccount(for serverID: String) -> String {
        "mcp.oauth.client_secret.\(serverID)"
    }

    // MARK: Manual Client Secret Management

    public func setManualClientSecret(_ secret: String?, for serverID: String) throws {
        let account = Self.manualClientSecretAccount(for: serverID)
        let trimmed = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            secrets.delete(account: account)
        } else {
            try secrets.set(trimmed, account: account)
        }
    }

    public func manualClientSecret(for serverID: String) -> String? {
        try? secrets.get(account: Self.manualClientSecretAccount(for: serverID))
    }

    public func recordChallenge(_ challenge: WWWAuthenticateChallenge?, for serverID: String) {
        if let challenge {
            lastChallenges[serverID] = challenge
        }
    }

    // MARK: Token Read & Single-Flight Refresh

    public func loadCredentials(for serverID: String) -> MCPOAuthStoredCredentials? {
        guard let raw = try? secrets.get(account: Self.tokenAccount(for: serverID)),
              let data = raw.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(MCPOAuthStoredCredentials.self, from: data)
    }

    public func saveCredentials(_ credentials: MCPOAuthStoredCredentials, for serverID: String) throws {
        let data = try JSONEncoder().encode(credentials)
        guard let encoded = String(data: data, encoding: .utf8) else {
            throw ToolError(.adapterFailure, CoreLocalization.text("无法保存 OAuth 凭据"))
        }
        try secrets.set(encoded, account: Self.tokenAccount(for: serverID))
    }

    /// Returns a valid Bearer token, silently refreshing via `refresh_token` if expiring soon.
    public func validAccessToken(for server: MCPServerConfig) async throws -> String? {
        guard let creds = loadCredentials(for: server.id) else { return nil }
        if !creds.isExpiringSoon() {
            return creds.accessToken
        }
        if creds.refreshToken != nil {
            if let refreshed = try await refreshAccessToken(for: server) {
                return refreshed
            }
        }
        // If already expired with no refresh token, return nil so the server issues a fresh 401 challenge.
        if let expiresAt = creds.expiresAt, expiresAt <= Date() {
            return nil
        }
        return creds.accessToken
    }

    /// Performs a single-flight `refresh_token` grant for a server, returning the new access token if successful.
    public func refreshAccessToken(for server: MCPServerConfig) async throws -> String? {
        if let existing = inFlightRefreshes[server.id] {
            return try await existing.value
        }

        let task = Task<String?, Error> { [self] in
            try await performRefresh(for: server)
        }
        inFlightRefreshes[server.id] = task
        defer { inFlightRefreshes.removeValue(forKey: server.id) }
        return try await task.value
    }

    private func performRefresh(for server: MCPServerConfig) async throws -> String? {
        guard let creds = loadCredentials(for: server.id),
              let refreshToken = creds.refreshToken, !refreshToken.isEmpty,
              let tokenEndpoint = URL(string: creds.tokenEndpoint) else {
            return nil
        }

        var params: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
        ]
        if let resource = creds.resource, !resource.isEmpty {
            params.append(("resource", resource))
        }
        if let scope = creds.scope, !scope.isEmpty {
            params.append(("scope", scope))
        }

        var req = URLRequest(url: tokenEndpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        applyClientAuthentication(
            to: &req,
            formParams: &params,
            clientID: creds.clientID,
            clientSecret: creds.clientSecret,
            authMethod: creds.tokenEndpointAuthMethod
        )
        req.httpBody = MCPOAuthPKCE.formBody(params)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { return nil }
        guard (200..<300).contains(http.statusCode),
              let tokenResponse = try? JSONDecoder().decode(OAuthTokenResponse.self, from: data),
              !tokenResponse.accessToken.isEmpty else {
            return nil
        }

        let updated = MCPOAuthStoredCredentials(
            accessToken: tokenResponse.accessToken,
            tokenType: tokenResponse.tokenType ?? creds.tokenType,
            refreshToken: tokenResponse.refreshToken ?? creds.refreshToken,
            expiresAt: tokenResponse.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) } ?? creds.expiresAt,
            scope: tokenResponse.scope ?? creds.scope,
            resource: creds.resource,
            issuer: creds.issuer,
            tokenEndpoint: creds.tokenEndpoint,
            revocationEndpoint: creds.revocationEndpoint,
            clientID: creds.clientID,
            clientSecret: creds.clientSecret,
            tokenEndpointAuthMethod: creds.tokenEndpointAuthMethod,
            redirectURI: creds.redirectURI
        )
        try saveCredentials(updated, for: server.id)
        return updated.accessToken
    }

    // MARK: Interactive Browser Authorization Flow

    /// Executes the full OAuth 2.1 browser sign-in flow:
    /// Discovery (RFC 9728 / RFC 8414) -> Loopback listener -> DCR (RFC 7591) or manual Client ID -> PKCE browser auth -> Token exchange.
    public func authorize(
        server: MCPServerConfig,
        challenge: WWWAuthenticateChallenge? = nil,
        callbackTimeout: TimeInterval = 300
    ) async throws -> MCPOAuthSessionSummary {
        guard let rawURL = server.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let serverURL = URL(string: rawURL) else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请填写有效的 http 或 https 服务地址"))
        }

        cancelActiveLogin(for: server.id)

        let effectiveChallenge = challenge ?? lastChallenges[server.id]
        let discovery = try await MCPOAuthDiscovery.discover(
            serverURL: serverURL,
            oauthConfig: server.oauthConfig,
            challenge: effectiveChallenge,
            session: session
        )

        let loopback = try MCPOAuthLoopbackServer(preferredPort: server.oauthConfig.callbackPort)
        activeLoopbacks[server.id] = loopback
        defer {
            activeLoopbacks.removeValue(forKey: server.id)?.stop()
            loopback.stop()
        }

        let redirectURI = loopback.redirectURI
        let registration = try await resolveClientRegistration(
            server: server,
            discovery: discovery,
            redirectURI: redirectURI
        )

        let pkce = MCPOAuthPKCE.generatePair()
        let state = MCPOAuthPKCE.randomURLSafeToken(byteCount: 32)

        guard var authComponents = URLComponents(url: discovery.authorizationServer.authorizationEndpoint, resolvingAgainstBaseURL: true) else {
            throw ToolError(.unavailable, CoreLocalization.text("OAuth 授权地址无效"))
        }
        var queryItems = authComponents.queryItems ?? []
        queryItems.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: registration.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: pkce.method),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "resource", value: discovery.resourceURI),
        ])
        if let scope = discovery.scope, !scope.isEmpty {
            queryItems.append(URLQueryItem(name: "scope", value: scope))
        }
        authComponents.queryItems = queryItems

        guard let authorizationURL = authComponents.url else {
            throw ToolError(.unavailable, CoreLocalization.text("无法构造 OAuth 授权链接"))
        }

        let opened = await browserOpener(authorizationURL)
        guard opened else {
            throw ToolError(.unavailable, CoreLocalization.text("无法打开系统浏览器完成 OAuth 授权"))
        }

        let callback = try await loopback.awaitCallback(
            expectedState: state,
            expectedIssuer: discovery.authorizationServer.issuer,
            timeout: callbackTimeout
        )

        let token = try await exchangeAuthorizationCode(
            code: callback.code,
            codeVerifier: pkce.verifier,
            redirectURI: redirectURI,
            resourceURI: discovery.resourceURI,
            tokenEndpoint: discovery.authorizationServer.tokenEndpoint,
            registration: registration
        )

        let expiresAt = token.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) }
        let stored = MCPOAuthStoredCredentials(
            accessToken: token.accessToken,
            tokenType: token.tokenType ?? "Bearer",
            refreshToken: token.refreshToken,
            expiresAt: expiresAt,
            scope: token.scope ?? discovery.scope,
            resource: discovery.resourceURI,
            issuer: discovery.authorizationServer.issuer,
            tokenEndpoint: discovery.authorizationServer.tokenEndpoint.absoluteString,
            revocationEndpoint: discovery.authorizationServer.revocationEndpoint?.absoluteString,
            clientID: registration.clientID,
            clientSecret: registration.clientSecret,
            tokenEndpointAuthMethod: registration.tokenEndpointAuthMethod,
            redirectURI: redirectURI
        )
        try saveCredentials(stored, for: server.id)
        lastChallenges.removeValue(forKey: server.id)

        return MCPOAuthSessionSummary(
            issuer: stored.issuer,
            scope: stored.scope,
            expiresAt: stored.expiresAt,
            hasRefreshToken: stored.refreshToken != nil
        )
    }

    public func cancelActiveLogin(for serverID: String) {
        if let active = activeLoopbacks.removeValue(forKey: serverID) {
            active.stop()
        }
    }

    /// Revokes tokens (best-effort) and deletes stored OAuth credentials from Keychain.
    public func signOut(serverID: String, deleteManualClientSecret: Bool = false) async {
        cancelActiveLogin(for: serverID)
        lastChallenges.removeValue(forKey: serverID)
        if let creds = loadCredentials(for: serverID),
           let revokeStr = creds.revocationEndpoint,
           let revokeURL = URL(string: revokeStr) {
            await bestEffortRevoke(token: creds.refreshToken ?? creds.accessToken, credentials: creds, endpoint: revokeURL)
        }
        secrets.delete(account: Self.tokenAccount(for: serverID))
        if deleteManualClientSecret {
            secrets.delete(account: Self.manualClientSecretAccount(for: serverID))
        }
    }

    public func shutdown() {
        for (_, loopback) in activeLoopbacks {
            loopback.stop()
        }
        activeLoopbacks.removeAll()
        for (_, task) in inFlightRefreshes {
            task.cancel()
        }
        inFlightRefreshes.removeAll()
    }

    // MARK: Dynamic Client Registration (RFC 7591) & Token Exchange

    private struct ResolvedClientRegistration: Sendable {
        let clientID: String
        let clientSecret: String?
        let tokenEndpointAuthMethod: String
    }

    private func resolveClientRegistration(
        server: MCPServerConfig,
        discovery: MCPOAuthDiscoveryResult,
        redirectURI: String
    ) async throws -> ResolvedClientRegistration {
        if let manualID = server.oauthConfig.clientID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !manualID.isEmpty {
            let manualSecret = manualClientSecret(for: server.id)
            let authMethod: String
            if manualSecret != nil {
                let supported = discovery.authorizationServer.tokenEndpointAuthMethodsSupported
                if supported.contains("client_secret_post") || supported.isEmpty {
                    authMethod = "client_secret_post"
                } else {
                    authMethod = "client_secret_basic"
                }
            } else {
                authMethod = "none"
            }
            return ResolvedClientRegistration(
                clientID: manualID,
                clientSecret: manualSecret,
                tokenEndpointAuthMethod: authMethod
            )
        }

        guard let registrationEndpoint = discovery.authorizationServer.registrationEndpoint else {
            throw ToolError(
                .permissionDenied,
                CoreLocalization.text("该 MCP 服务不支持自动动态注册，请在编辑窗口的「OAuth 高级设置」中填写 Client ID")
            )
        }

        let supportedMethods = discovery.authorizationServer.tokenEndpointAuthMethodsSupported
        let preferredMethod: String
        if supportedMethods.isEmpty || supportedMethods.contains("none") {
            preferredMethod = "none"
        } else if supportedMethods.contains("client_secret_post") {
            preferredMethod = "client_secret_post"
        } else if supportedMethods.contains("client_secret_basic") {
            preferredMethod = "client_secret_basic"
        } else {
            preferredMethod = "none"
        }

        do {
            return try await registerDynamicClient(
                endpoint: registrationEndpoint,
                redirectURI: redirectURI,
                tokenEndpointAuthMethod: preferredMethod,
                supportedMethods: supportedMethods
            )
        } catch let err as DynamicRegistrationRetryableError {
            // Some authorization servers reject an explicit token_endpoint_auth_method field in DCR; retry without it.
            _ = err
            return try await registerDynamicClient(
                endpoint: registrationEndpoint,
                redirectURI: redirectURI,
                tokenEndpointAuthMethod: nil,
                supportedMethods: supportedMethods
            )
        }
    }

    private struct DynamicRegistrationRetryableError: Error {}

    private func registerDynamicClient(
        endpoint: URL,
        redirectURI: String,
        tokenEndpointAuthMethod: String?,
        supportedMethods: [String]
    ) async throws -> ResolvedClientRegistration {
        var payload: [String: JSONValue] = [
            "client_name": "Asky",
            "redirect_uris": [.string(redirectURI)],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
        ]
        if let tokenEndpointAuthMethod {
            payload["token_endpoint_auth_method"] = .string(tokenEndpointAuthMethod)
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = JSONValue.object(payload).canonicalData()

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ToolError(.unavailable, CoreLocalization.text("OAuth 动态客户端注册失败"))
        }

        if http.statusCode == 400, tokenEndpointAuthMethod != nil {
            throw DynamicRegistrationRetryableError()
        }
        if http.statusCode == 403 {
            throw ToolError(
                .permissionDenied,
                CoreLocalization.text("该 MCP 服务拒绝了自动客户端注册（可能仅开放给白名单客户端）；可在 OAuth 高级设置中填写自有 Client ID，或改用本地桌面版 MCP")
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            let serverError = extractOAuthErrorDescription(from: data)
            if let serverError {
                throw ToolError(.adapterFailure, CoreLocalization.format("OAuth 客户端注册失败：%@", serverError))
            }
            throw ToolError(.adapterFailure, CoreLocalization.format("OAuth 客户端注册失败（HTTP %d）", http.statusCode))
        }

        guard let decoded = try? JSONDecoder().decode(OAuthRegistrationResponse.self, from: data),
              !decoded.clientID.isEmpty else {
            throw ToolError(.protocolError, CoreLocalization.text("OAuth 注册响应缺少 client_id"))
        }

        let resolvedMethod: String
        if let returned = decoded.tokenEndpointAuthMethod, !returned.isEmpty {
            resolvedMethod = returned
        } else if let secret = decoded.clientSecret, !secret.isEmpty {
            resolvedMethod = supportedMethods.contains("client_secret_basic") && !supportedMethods.contains("client_secret_post")
                ? "client_secret_basic"
                : "client_secret_post"
        } else {
            resolvedMethod = tokenEndpointAuthMethod ?? "none"
        }

        return ResolvedClientRegistration(
            clientID: decoded.clientID,
            clientSecret: decoded.clientSecret,
            tokenEndpointAuthMethod: resolvedMethod
        )
    }

    private func exchangeAuthorizationCode(
        code: String,
        codeVerifier: String,
        redirectURI: String,
        resourceURI: String,
        tokenEndpoint: URL,
        registration: ResolvedClientRegistration
    ) async throws -> OAuthTokenResponse {
        var params: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("code_verifier", codeVerifier),
            ("resource", resourceURI),
        ]

        var req = URLRequest(url: tokenEndpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        applyClientAuthentication(
            to: &req,
            formParams: &params,
            clientID: registration.clientID,
            clientSecret: registration.clientSecret,
            authMethod: registration.tokenEndpointAuthMethod
        )
        req.httpBody = MCPOAuthPKCE.formBody(params)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ToolError(.unavailable, CoreLocalization.text("OAuth 令牌交换失败"))
        }
        guard (200..<300).contains(http.statusCode) else {
            let serverError = extractOAuthErrorDescription(from: data)
            if let serverError {
                throw ToolError(.permissionDenied, CoreLocalization.format("OAuth 令牌交换失败：%@", serverError))
            }
            throw ToolError(.permissionDenied, CoreLocalization.format("OAuth 令牌交换失败（HTTP %d）", http.statusCode))
        }
        guard let token = try? JSONDecoder().decode(OAuthTokenResponse.self, from: data),
              !token.accessToken.isEmpty else {
            throw ToolError(.protocolError, CoreLocalization.text("OAuth 令牌响应缺少 access_token"))
        }
        return token
    }

    private func bestEffortRevoke(token: String, credentials: MCPOAuthStoredCredentials, endpoint: URL) async {
        var params: [(String, String)] = [("token", token)]
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        applyClientAuthentication(
            to: &req,
            formParams: &params,
            clientID: credentials.clientID,
            clientSecret: credentials.clientSecret,
            authMethod: credentials.tokenEndpointAuthMethod
        )
        req.httpBody = MCPOAuthPKCE.formBody(params)
        _ = try? await session.data(for: req)
    }

    private func applyClientAuthentication(
        to request: inout URLRequest,
        formParams: inout [(String, String)],
        clientID: String,
        clientSecret: String?,
        authMethod: String
    ) {
        if authMethod == "client_secret_basic", let secret = clientSecret, !secret.isEmpty {
            let encodedID = MCPOAuthPKCE.formURLEncode(clientID)
            let encodedSecret = MCPOAuthPKCE.formURLEncode(secret)
            let basic = Data("\(encodedID):\(encodedSecret)".utf8).base64EncodedString()
            request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        } else if let secret = clientSecret, !secret.isEmpty {
            formParams.append(("client_id", clientID))
            formParams.append(("client_secret", secret))
        } else {
            formParams.append(("client_id", clientID))
        }
    }

    private func extractOAuthErrorDescription(from data: Data) -> String? {
        guard let obj = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue else {
            return nil
        }
        if let desc = obj["error_description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            return desc
        }
        if let err = obj["error"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
            return err
        }
        if let msg = obj["message"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
            return msg
        }
        return nil
    }
}

private struct OAuthRegistrationResponse: Decodable {
    let clientID: String
    let clientSecret: String?
    let tokenEndpointAuthMethod: String?

    enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
        case clientSecret = "client_secret"
        case tokenEndpointAuthMethod = "token_endpoint_auth_method"
    }
}

private struct OAuthTokenResponse: Decodable {
    let accessToken: String
    let tokenType: String?
    let expiresIn: Int?
    let refreshToken: String?
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
    }
}
