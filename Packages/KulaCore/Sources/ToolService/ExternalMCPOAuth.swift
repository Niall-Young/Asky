import Contracts
import CryptoKit
import Foundation
import Network
import Security

struct ExternalMCPAuthRequiredError: LocalizedError {
    let challenge: MCPBearerChallenge
    var errorDescription: String? { CoreLocalization.text("MCP 服务需要授权，请登录后重试") }

    init(_ header: String? = nil) { challenge = MCPBearerChallenge(header) }
}

struct MCPBearerChallenge: Sendable {
    let resourceMetadata: String?
    let scope: String?
    let error: String?
    let errorDescription: String?

    init(_ header: String?) {
        // Split only on unquoted commas. A new scheme terminates the preceding parameters.
        var parts = [""]
        var quoted = false, escaped = false
        for char in header ?? "" {
            if escaped { escaped = false }
            else if char == "\\" && quoted { escaped = true; continue }
            else if char == "\"" { quoted.toggle() }
            else if char == "," && !quoted { parts.append(""); continue }
            parts[parts.count - 1].append(char)
        }
        var fields: [String: String] = [:]
        var bearer = false
        for part in parts {
            var value = part[...].drop(while: \.isWhitespace)
            let token = value.prefix { !$0.isWhitespace && $0 != "=" }
            let rest = value.dropFirst(token.count).drop(while: \.isWhitespace)
            if rest.first != "=" {
                if bearer { break }
                bearer = token.lowercased() == "bearer"
                value = rest
            }
            guard bearer, let split = value.firstIndex(of: "=") else { continue }
            let key = value[..<split].trimmingCharacters(in: .whitespaces).lowercased()
            var text = value[value.index(after: split)...].trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("\""), text.hasSuffix("\"") { text = String(text.dropFirst().dropLast()) }
            fields[key] = text
        }
        resourceMetadata = fields["resource_metadata"]
        scope = fields["scope"]
        error = fields["error"]
        errorDescription = fields["error_description"]
    }
}

private func oauthError(_ message: String) -> ToolError { ToolError(.adapterFailure, message) }

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

final class ExternalMCPOAuthClient: Sendable {
    private struct Resource: Decodable {
        let resource: String
        let authorization_servers: [String]
        let scopes_supported: [String]?
    }

    private struct Metadata: Decodable {
        let issuer: String
        let authorization_endpoint: String
        let token_endpoint: String
        let registration_endpoint: String?
        let code_challenge_methods_supported: [String]?
        let scopes_supported: [String]?
        let token_endpoint_auth_methods_supported: [String]?
    }

    private struct Client: Decodable {
        let client_id: String
        let client_secret: String?
        let token_endpoint_auth_method: String?
    }

    private struct Token: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Double?
        let expires_at: Double?
        let token_type: String?
        let scope: String?
    }

    private let session = MCPRedirectPolicy.session()
    deinit { session.invalidateAndCancel() }

    static func isLoopback(_ url: URL) -> Bool {
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(url.host?.lowercased() ?? "")
    }

    // Trust only an explicitly configured local host, never DNS answers controlled by a remote server.
    private static func localServer(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return isLoopback(url) || host.hasSuffix(".local") ||
            ResolvedAddress(literal: host)?.classification.rejection == .privateUse
    }

    static func endpoint(_ address: String, server: URL? = nil) throws -> URL {
        guard let url = URL(string: address, encodingInvalidCharacters: false),
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil, url.scheme?.lowercased() == "https" ||
                (url.scheme?.lowercased() == "http" && isLoopback(url))
        else { throw oauthError(CoreLocalization.text("OAuth 地址必须使用 HTTPS 或本机回环地址")) }
        if let server, !localServer(server), !PublicFetchPolicy.standardShapeAllows(url) {
            throw oauthError(CoreLocalization.text("OAuth 授权服务器地址无效"))
        }
        return url
    }

    static func resource(_ address: String) throws -> URL {
        let url = try endpoint(address)
        guard var parts = URLComponents(url: url.standardized, resolvingAgainstBaseURL: false) else {
            throw ExternalMCPConfigJSON.invalid
        }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        if parts.port == (parts.scheme == "https" ? 443 : 80) { parts.port = nil }
        parts.query = nil
        guard let result = parts.url else { throw ExternalMCPConfigJSON.invalid }
        return result
    }

    // A root metadata document can describe a parent resource, never an unrelated audience.
    static func matches(_ resource: URL, server: URL) -> Bool {
        let base = resource.absoluteString
        return server == resource || server.absoluteString.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    private func request<T: Decodable>(_ url: URL, server: URL, as: T.Type, body: Data? = nil, json: Bool = false,
                                       basic: String? = nil, discovery: Bool = false) async throws -> T? {
        var request = URLRequest(url: try Self.endpoint(url.absoluteString, server: server), timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue(json ? "application/json" : "application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        var data = Data()
        let http: HTTPURLResponse
        if Self.localServer(server) {
            request.setValue(basic, forHTTPHeaderField: "Authorization")
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse else { throw mcpConnectionError }
            http = response
            for try await byte in bytes {
                guard data.count < 1_048_576 else { throw oauthError(CoreLocalization.text("OAuth 响应过大")) }
                data.append(byte)
            }
        } else {
            let result = try await PublicFetchExchange.oauth(request, basic: basic)
            guard !result.truncated else { throw oauthError(CoreLocalization.text("OAuth 响应过大")) }
            http = result.response
            data = result.body
        }
        if discovery && [404, 405].contains(http.statusCode) { return nil }
        guard (200..<300).contains(http.statusCode) else { throw oauthError("OAuth HTTP \(http.statusCode)") }
        guard let decoded = try? JSONDecoder().decode(T.self, from: data) else { throw oauthError(CoreLocalization.text("OAuth 响应无效")) }
        return decoded
    }

    private func discover(_ server: URL, challenge: MCPBearerChallenge) async throws -> (URL, [String], Metadata) {
        func origin(_ url: URL) -> URL {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            parts.path = ""
            return parts.url!
        }
        let root = origin(server)
        let prefix = root.absoluteString + "/.well-known/oauth-protected-resource"
        var locations = challenge.resourceMetadata.map { [$0] } ?? []
        let path = server.path(percentEncoded: true)
        if path != "" && path != "/" { locations.append(prefix + path) }
        locations.append(prefix)
        var resource: Resource?
        var visited = Set<String>()
        for address in locations where visited.insert(address).inserted {
            resource = try await request(Self.endpoint(address, server: server), server: server, as: Resource.self, discovery: true)
            if resource != nil { break }
        }

        let audience = try resource.map { try Self.resource($0.resource) } ?? server
        guard Self.matches(audience, server: server), resource?.authorization_servers.isEmpty != true else {
            throw oauthError(CoreLocalization.text("OAuth 资源与 MCP 服务地址不匹配"))
        }
        let issuers = try resource?.authorization_servers.map { try Self.endpoint($0, server: server) }
        let issuer = issuers?.first ?? root
        guard issuer.query == nil else { throw oauthError(CoreLocalization.text("OAuth 授权服务器地址无效")) }
        let authority = origin(issuer).absoluteString
        var suffix = issuer.path(percentEncoded: true)
        if suffix.hasSuffix("/") { suffix.removeLast() }
        let oidc = "/.well-known/openid-configuration"
        let candidates = [authority + "/.well-known/oauth-authorization-server" + suffix,
                          authority + oidc + suffix, authority + suffix + oidc]
        for address in candidates where visited.insert(address).inserted {
            guard let metadata = try await request(Self.endpoint(address, server: server), server: server, as: Metadata.self, discovery: true) else { continue }
            guard metadata.issuer == issuer.absoluteString else { throw oauthError(CoreLocalization.text("OAuth 授权服务器标识不匹配")) }
            guard metadata.code_challenge_methods_supported?.contains("S256") == true else {
                throw oauthError(CoreLocalization.text("OAuth 授权服务器未声明支持 PKCE S256"))
            }
            return (audience, resource?.scopes_supported ?? [], metadata)
        }
        // March 2025 servers without either metadata document use fixed endpoints.
        guard resource == nil, challenge.resourceMetadata == nil else { throw oauthError(CoreLocalization.text("找不到 OAuth 授权服务器配置")) }
        return (server, [], Metadata(issuer: authority, authorization_endpoint: authority + "/authorize",
                                     token_endpoint: authority + "/token", registration_endpoint: authority + "/register",
                                     code_challenge_methods_supported: nil, scopes_supported: nil,
                                     token_endpoint_auth_methods_supported: nil))
    }

    static func registrationAuthMethod(_ supported: [String]?) -> String? {
        guard let supported, !supported.isEmpty else { return "none" }
        if supported.contains("none") { return "none" }
        if supported.contains("client_secret_basic") { return "client_secret_basic" }
        if supported.contains("client_secret_post") { return "client_secret_post" }
        return nil
    }

    private func client(_ server: ParsedExternalMCPServer, metadata: Metadata, redirect: URL) async throws -> Client {
        if let id = server.config.oauth?.clientID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return Client(client_id: id, client_secret: server.secrets.oauthClientSecret, token_endpoint_auth_method: nil)
        }
        guard let registration = metadata.registration_endpoint else {
            throw oauthError(CoreLocalization.text("此服务不支持动态注册，请在 MCP 配置中填写 Client ID"))
        }
        var payload: [String: Any] = ["client_name": "Asky", "redirect_uris": [redirect.absoluteString],
                                      "grant_types": ["authorization_code", "refresh_token"],
                                      "response_types": ["code"]]
        if let method = Self.registrationAuthMethod(metadata.token_endpoint_auth_methods_supported) {
            payload["token_endpoint_auth_method"] = method
        }
        guard let registered = try await request(Self.endpoint(registration), server: Self.resource(server.config.url), as: Client.self,
                                                 body: JSONSerialization.data(withJSONObject: payload), json: true),
              !registered.client_id.isEmpty else { throw oauthError(CoreLocalization.text("OAuth 客户端注册失败")) }
        return registered
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw oauthError(CoreLocalization.text("无法生成 OAuth 随机参数"))
        }
        return Data(bytes).base64URL
    }

    func authorize(_ server: ParsedExternalMCPServer, challenge: MCPBearerChallenge, timeout: Duration = .seconds(180),
                   openURL: @escaping @Sendable (URL) async throws -> Void) async throws -> ExternalMCPOAuthCredential {
        let base = try Self.resource(server.config.url)
        let (resource, defaults, metadata) = try await discover(base, challenge: challenge)
        let authorization = try Self.endpoint(metadata.authorization_endpoint, server: base)
        let token = try Self.endpoint(metadata.token_endpoint, server: base)
        let issuer = try Self.endpoint(metadata.issuer, server: base)
        if let registration = metadata.registration_endpoint { _ = try Self.endpoint(registration, server: base) }
        if !Self.localServer(base) {
            // Browser navigation cannot use our pinned transport. Check its DNS before handing off.
            try await blockingWork { _ = try PublicFetchPolicy.shared.validate(authorization) }
        }
        let verifier = try Self.random(), state = try Self.random()
        let callback = try OAuthLoopback(state: state, issuer: metadata.issuer)
        defer { callback.close() }
        let (client, code, redirect, scope) = try await withTimeout(timeout) { [self] in
            let redirect = try await callback.start()
            let client = try await client(server, metadata: metadata, redirect: redirect)
            var params = ["response_type": "code", "client_id": client.client_id, "redirect_uri": redirect.absoluteString,
                          "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL,
                          "code_challenge_method": "S256", "state": state, "resource": resource.absoluteString]
            let configured = server.config.oauth?.scopes ?? []
            let scopes = configured.isEmpty ? (challenge.scope ?? defaults.joined(separator: " ")) : configured.joined(separator: " ")
            if !scopes.isEmpty { params["scope"] = scopes }
            var parts = URLComponents(url: authorization, resolvingAgainstBaseURL: false)!
            let extra = (parts.queryItems ?? []).filter { params[$0.name] == nil && $0.name != "scope" }
            parts.queryItems = extra + params.map { URLQueryItem(name: $0.key, value: $0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let url = parts.url else { throw ExternalMCPConfigJSON.invalid }
            try Task.checkCancellation()
            try await openURL(url)
            let code = try await callback.code()
            return (client, code, redirect, params["scope"])
        }
        let basic = client.token_endpoint_auth_method == "client_secret_basic" ||
            (client.token_endpoint_auth_method == nil && metadata.token_endpoint_auth_methods_supported?.contains("client_secret_basic") == true)
        let credential = ExternalMCPOAuthCredential(accessToken: "", tokenType: "Bearer", scope: scope, clientID: client.client_id,
                                                    clientSecret: client.client_secret, useBasicAuth: basic,
                                                    tokenEndpoint: token, authorizationServer: issuer, resource: resource)
        return try await exchange(credential, fields: ["grant_type": "authorization_code", "code": code,
                                                       "redirect_uri": redirect.absoluteString, "code_verifier": verifier])
    }

    func refresh(_ credential: ExternalMCPOAuthCredential) async throws -> ExternalMCPOAuthCredential {
        guard let token = credential.refreshToken, !token.isEmpty else { throw ExternalMCPAuthRequiredError() }
        return try await exchange(credential, fields: ["grant_type": "refresh_token", "refresh_token": token])
    }

    private func exchange(_ credential: ExternalMCPOAuthCredential, fields: [String: String]) async throws -> ExternalMCPOAuthCredential {
        func formEncode(_ text: String) -> String {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            return text.addingPercentEncoding(withAllowedCharacters: allowed)!
        }
        var params = fields
        params["resource"] = credential.resource.absoluteString
        var basic: String?
        if let secret = credential.clientSecret, credential.useBasicAuth == true {
            let pair = formEncode(credential.clientID) + ":" + formEncode(secret)
            basic = "Basic " + Data(pair.utf8).base64EncodedString()
        } else {
            params["client_id"] = credential.clientID
            params["client_secret"] = credential.clientSecret
        }
        let body = params.map { $0.key + "=" + formEncode($0.value) }.joined(separator: "&")
        guard let token = try await request(credential.tokenEndpoint, server: credential.resource, as: Token.self, body: Data(body.utf8), basic: basic),
              !token.access_token.isEmpty, token.access_token.rangeOfCharacter(from: .controlCharacters) == nil,
              (token.token_type ?? "Bearer").lowercased() == "bearer" else { throw oauthError(CoreLocalization.text("OAuth 令牌无效")) }
        var result = credential
        result.accessToken = token.access_token
        result.refreshToken = token.refresh_token ?? credential.refreshToken
        result.expiresAt = token.expires_in.map { Date().addingTimeInterval($0) } ?? token.expires_at.map(Date.init(timeIntervalSince1970:))
        result.scope = token.scope ?? credential.scope
        result.tokenType = token.token_type ?? "Bearer"
        return result
    }
}

/// Listener callbacks and the connection list are confined to the serial queue.
/// The streams buffer early callbacks, including one completed inside openURL.
private final class OAuthLoopback: @unchecked Sendable {
    private let queue = DispatchQueue(label: "asky.mcp.oauth.callback")
    private let listener: NWListener
    private let ready = AsyncThrowingStream<URL, Error>.makeStream()
    private let codes = AsyncThrowingStream<String, Error>.makeStream()
    private let state: String
    private let issuer: String
    private var clients: [NWConnection] = []
    private var finished = false

    init(state: String, issuer: String) throws {
        self.state = state
        self.issuer = issuer
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        listener.stateUpdateHandler = { [weak self] status in
            guard let self else { return }
            switch status {
            case .ready:
                guard let port = listener.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)/callback") else {
                    ready.continuation.finish(throwing: mcpConnectionError)
                    return
                }
                ready.continuation.yield(url)
                ready.continuation.finish()
            case .failed(let error):
                ready.continuation.finish(throwing: error)
                codes.continuation.finish(throwing: error)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !finished, clients.count < 8 else { connection.cancel(); return }
            clients.append(connection)
            connection.start(queue: queue)
            receive(connection, data: Data())
        }
        listener.start(queue: queue)
        var iterator = ready.stream.makeAsyncIterator()
        guard let url = try await iterator.next() else { throw CancellationError() }
        return url
    }

    func code() async throws -> String {
        var iterator = codes.stream.makeAsyncIterator()
        guard let code = try await iterator.next() else { throw CancellationError() }
        return code
    }

    func close() {
        queue.async { [self] in
            finished = true
            listener.cancel()
            clients.forEach { $0.cancel() }
            clients.removeAll()
            ready.continuation.finish()
            codes.continuation.finish()
        }
    }

    private func discard(_ connection: NWConnection) {
        connection.cancel()
        clients.removeAll { $0 === connection }
    }

    private func rejectProbe(_ connection: NWConnection) {
        let response = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            self?.discard(connection)
        })
    }

    private func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] chunk, _, complete, error in
            guard let self else { return }
            let buffer = data + (chunk ?? Data())
            guard error == nil, buffer.count <= 16384, !finished else { discard(connection); return }
            let header = String(decoding: buffer, as: UTF8.self)
            guard header.contains("\r\n\r\n") else {
                if complete { discard(connection) } else { receive(connection, data: buffer) }
                return
            }
            let lines = header.components(separatedBy: "\r\n")
            let parts = lines[0].split(separator: " ")
            guard parts.count == 3, parts[0] == "GET", let port = listener.port,
                  lines.contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port.rawValue)" }),
                  let url = URLComponents(string: String(parts[1])), url.scheme == nil, url.host == nil,
                  url.path == "/callback" else { rejectProbe(connection); return }
            func parameter(_ name: String) -> String? {
                let matches = (url.queryItems ?? []).filter { $0.name == name }
                return matches.count == 1 ? matches.first?.value : nil
            }
            guard parameter("state") == state else { rejectProbe(connection); return }
            finished = true
            let result: Result<String, ToolError>
            if url.queryItems?.contains(where: { $0.name == "iss" }) == true && parameter("iss") != issuer {
                result = .failure(oauthError(CoreLocalization.format("%@：%@", "OAuth state", CoreLocalization.text("响应无效"))))
            } else if url.queryItems?.contains(where: { $0.name == "error" }) == true {
                result = .failure(oauthError(CoreLocalization.format("%@：%@", "OAuth", CoreLocalization.text("已取消"))))
            } else if let code = parameter("code"), !code.isEmpty {
                result = .success(code)
            } else {
                result = .failure(oauthError(CoreLocalization.format("%@：%@", "OAuth code", CoreLocalization.text("响应无效"))))
            }
            let success = (try? result.get()) != nil
            let message = success ? CoreLocalization.text("授权已完成，可以关闭此页面返回 Asky")
                                  : CoreLocalization.text("授权未完成，请返回 Asky 重试")
            let body = "<!doctype html><meta charset=utf-8><title>Asky</title><p>\(message)</p>"
            let response = "HTTP/1.1 \(success ? "200 OK" : "400 Bad Request")\r\nContent-Type: text/html; charset=utf-8\r\n" +
                "Content-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
                guard let self else { return }
                discard(connection)
                switch result {
                case .success(let code): codes.continuation.yield(code); codes.continuation.finish()
                case .failure(let error): codes.continuation.finish(throwing: error)
                }
            })
        }
    }
}
