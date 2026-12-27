import Contracts
import Foundation

extension ExternalMCPServerConfig {
    var mayHaveSecrets: Bool { !envKeys.isEmpty || !headerKeys.isEmpty || oauth != nil }
}

struct ManagerOAuthState {
    typealias Grant = Task<ExternalMCPOAuthCredential, Error>
    var challenges: [String: MCPBearerChallenge] = [:]
    var authorizations: [String: Grant] = [:]
    var refreshes: [String: Grant] = [:]

    mutating func cancel(_ id: String) {
        authorizations.removeValue(forKey: id)?.cancel()
        refreshes.removeValue(forKey: id)?.cancel()
    }
}

extension ExternalMCPManager {
    public func hasOAuthCredential(id: String) -> Bool {
        guard snapshot().servers.contains(where: { $0.id == id && $0.oauth != nil }) else { return false }
        return (try? secrets()[id]?.oauth) != nil
    }

    public func authorizeOAuth(id: String, openURL: @escaping @Sendable (URL) async throws -> Void) async throws {
        let server = try server(id: id)
        guard server.config.kind == .remote else { throw ExternalMCPConfigJSON.invalid }
        guard !server.secrets.headers.keys.contains(where: { $0.lowercased() == "authorization" }) else {
            throw ToolError(.invalidArguments, CoreLocalization.format("%@：%@", "Authorization", ExternalMCPConfigJSON.invalid.message))
        }
        let challenge = oauth.challenges[id] ?? MCPBearerChallenge(nil)
        guard oauth.authorizations[id] == nil else { throw CancellationError() }
        let grant = Task {
            try await ExternalMCPOAuthClient().authorize(server, challenge: challenge, openURL: openURL)
        }
        oauth.authorizations[id] = grant
        publish()
        defer {
            if oauth.authorizations[id] == grant {
                oauth.authorizations[id] = nil
                publish()
            }
        }
        let credential = try await withTaskCancellationHandler {
            try await grant.value
        } onCancel: { grant.cancel() }
        try Task.checkCancellation()
        guard oauth.authorizations[id] == grant else { throw CancellationError() }
        try writeOAuth(credential, id: id)
        // Retain the discovery URL for reauthorization when a refresh fails before the next RPC.
        await reconnect(id: id)
    }

    public func cancelOAuth(id: String) {
        guard oauth.authorizations[id] != nil else { return }
        oauth.cancel(id)
        publish()
    }

    public func clearOAuth(id: String) async throws {
        try writeOAuth(nil, id: id)
        await refresh([id], connect: false)
    }

    private func writeOAuth(_ credential: ExternalMCPOAuthCredential?, id: String) throws {
        var configs = snapshot().servers
        guard let index = configs.firstIndex(where: { $0.id == id && $0.kind == .remote }) else {
            throw ExternalMCPConfigJSON.invalid
        }
        var values = try secrets()
        var entry = values[id] ?? .init()
        entry.oauth = credential
        if credential == nil { entry.oauthClientSecret = nil }
        values[id] = entry.isEmpty ? nil : entry
        // Keep a non-secret marker so an OAuth-only server can reload without prompting for unrelated servers.
        if credential != nil && configs[index].oauth == nil { configs[index].oauth = .init() }
        if credential == nil && configs[index].oauth == .init() { configs[index].oauth = nil }
        try persist(configs, values: values)
    }

    // A form edit may omit OAuth fields or hold a pre-refresh snapshot. Never copy a grant to another URL.
    func reconcileOAuth(previous: ExternalMCPServerConfig, config: inout ExternalMCPServerConfig,
                        incoming: inout ExternalMCPServerSecrets) throws {
        incoming.oauth = nil
        guard config.kind == .remote, previous.oauth != nil else { return }
        let saved = try secrets()[previous.id]
        if previous.url == config.url { config.oauth = config.oauth ?? previous.oauth }
        guard previous.url == config.url, config.oauth?.clientID == previous.oauth?.clientID else {
            if incoming.oauthClientSecret == saved?.oauthClientSecret { incoming.oauthClientSecret = nil }
            return
        }
        incoming.oauthClientSecret = incoming.oauthClientSecret ?? saved?.oauthClientSecret
        if config.oauth == previous.oauth, incoming.oauthClientSecret == saved?.oauthClientSecret {
            incoming.oauth = saved?.oauth
        }
    }

    func authorizationStatus(_ error: Error, id: String) -> ExternalMCPServerStatus? {
        guard let required = error as? ExternalMCPAuthRequiredError else { return nil }
        if required.challenge.resourceMetadata != nil || oauth.challenges[id] == nil || required.challenge.scope != nil {
            oauth.challenges[id] = required.challenge
        }
        return .needsAuthorization(required.localizedDescription)
    }

    func oauthCredential(id: String, rejected: String?) async throws -> ExternalMCPOAuthCredential? {
        guard let config = snapshot().servers.first(where: { $0.id == id }), config.oauth != nil,
              let saved = try secrets()[id]?.oauth else { return nil }
        let server = try ExternalMCPOAuthClient.resource(config.url)
        guard ExternalMCPOAuthClient.matches(saved.resource, server: server) else { throw ExternalMCPAuthRequiredError() }
        if let rejected, rejected != saved.accessToken { return saved }
        if rejected == nil && (saved.expiresAt?.timeIntervalSinceNow ?? 1) > 0 { return saved }
        guard saved.refreshToken != nil else { throw ExternalMCPAuthRequiredError() }

        // Commit the rotation inside the shared task, before any waiter can use the new token.
        if let flight = oauth.refreshes[id] { return try await flight.value }
        let flight = Task {
            do {
                let updated = try await ExternalMCPOAuthClient().refresh(saved)
                try Task.checkCancellation()
                try writeOAuth(updated, id: id)
                return updated
            } catch {
                try Task.checkCancellation()
                throw ExternalMCPAuthRequiredError()
            }
        }
        oauth.refreshes[id] = flight
        defer { if oauth.refreshes[id] == flight { oauth.refreshes[id] = nil } }
        return try await flight.value
    }
}
