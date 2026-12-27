import Contracts
import CryptoKit
import Foundation
import LocalStore

public actor ExternalMCPManager {
    package static let searchToolName = "mcp_search_tools"
    static let settingsKey = "external.mcp.servers"
    private let store: LocalStore
    private let secretStore: any ExternalMCPSecretStore
    private var cachedSecrets: [String: ExternalMCPServerSecrets]?
    private var state = ExternalMCPSnapshot()
    private var observers: [UUID: AsyncStream<ExternalMCPSnapshot>.Continuation] = [:]
    private var connections: [String: ExternalMCPConnection] = [:]
    private var revisions: [String: UUID] = [:]
    private var catalog: ExternalMCPToolCatalog
    private var shuttingDown = false
    var oauth = ManagerOAuthState()

    public init(store: LocalStore, secrets: (any ExternalMCPSecretStore)? = nil, directExposureLimit: Int = 24) {
        catalog = ExternalMCPToolCatalog(directExposureLimit: directExposureLimit)
        self.store = store
        secretStore = secrets ?? KeychainExternalMCPSecretStore(keychain: Keychain(root: store.root))
        state.servers = store.codableSetting(Self.settingsKey, as: [ExternalMCPServerConfig].self) ?? []
        for config in state.servers { state.statuses[config.id] = config.enabled ? .disconnected : .disabled }
    }

    public func snapshot() -> ExternalMCPSnapshot {
        var result = state
        result.authorizingIDs = Set(oauth.authorizations.keys)
        result.challengedIDs = Set(oauth.challenges.keys)
        result.deferredToolLoading = isDeferredToolLoadingActive()
        return result
    }

    public func updates() -> AsyncStream<ExternalMCPSnapshot> {
        let id = UUID()
        let (stream, observer) = AsyncStream<ExternalMCPSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observer.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        observers[id] = observer
        observer.yield(snapshot())
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }
    func publish() {
        let update = snapshot()
        for observer in observers.values { observer.yield(update) }
    }

    func secrets() throws -> [String: ExternalMCPServerSecrets] {
        if let cachedSecrets { return cachedSecrets }
        let values = try secretStore.load()
        cachedSecrets = values
        return values
    }

    public func server(id: String) throws -> ParsedExternalMCPServer {
        guard let config = state.servers.first(where: { $0.id == id }) else { throw ExternalMCPConfigJSON.invalid }
        var secret = ExternalMCPServerSecrets()
        if config.mayHaveSecrets {
            let saved = try secrets()[id] ?? .init()
            guard config.envKeys == saved.env.keys.sorted(),
                  config.headerKeys == saved.headers.keys.sorted() else { throw mcpConnectionError }
            secret = saved
        }
        return try ParsedExternalMCPServer(config: config, secrets: secret).validated()
    }

    func persist(_ configs: [ExternalMCPServerConfig], values: [String: ExternalMCPServerSecrets]? = nil) throws {
        if let values, configs == state.servers {
            try secretStore.save(values)
            cachedSecrets = values
            return
        }
        let json = String(decoding: try JSONEncoder().encode(configs), as: UTF8.self)
        let previous = cachedSecrets
        if let values { try secretStore.save(values) }
        do { try store.replaceSettings([(Self.settingsKey, json)]) }
        catch {
            if values != nil, let previous {
                cachedSecrets = nil
                try secretStore.save(previous)
            }
            throw error
        }
        if let values { cachedSecrets = values }
        state.servers = configs
    }

    /// Validate the entire import before writing either store. Edits retain identity and enablement.
    public func save(_ entries: [ParsedExternalMCPServer], replacing id: String? = nil) async throws {
        guard !entries.isEmpty, id == nil || entries.count == 1 else { throw ExternalMCPConfigJSON.invalid }
        var configs = state.servers
        var values: [String: ExternalMCPServerSecrets]?
        var changed = [String]()
        var endpointChanged = false
        for entry in entries {
            var server = try entry.validated()
            var config = server.config
            let index = configs.firstIndex { $0.id == id }
            if let id {
                guard let index else { throw ExternalMCPConfigJSON.invalid }
                endpointChanged = configs[index].url != config.url
                config.id = id
                config.enabled = configs[index].enabled
                config.disabledTools = configs[index].disabledTools
                try reconcileOAuth(previous: configs[index], config: &config, incoming: &server.secrets)
            } else if configs.contains(where: { $0.id == config.id }) { throw ExternalMCPConfigJSON.duplicate }
            guard !configs.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(config.name) == .orderedSame })
            else { throw ExternalMCPConfigJSON.duplicate }
            if !server.secrets.isEmpty || index.map({ configs[$0].mayHaveSecrets }) == true {
                if values == nil { values = try secrets() }
                values?[config.id] = server.secrets.isEmpty ? nil : server.secrets
            }
            if let index { configs[index] = config } else { configs.append(config) }
            changed.append(config.id)
        }
        // Keep discovery metadata for reauthorization only while editing the same resource.
        try persist(configs, values: values)
        if let id, endpointChanged { oauth.challenges[id] = nil }
        await refresh(changed)
    }

    public func setEnabled(_ enabled: Bool, id: String) async throws {
        var configs = state.servers
        guard let index = configs.firstIndex(where: { $0.id == id }) else { throw ExternalMCPConfigJSON.invalid }
        configs[index].enabled = enabled
        try persist(configs)
        await refresh([id])
    }

    public func setToolEnabled(_ enabled: Bool, remoteName: String, serverID: String) async throws {
        guard let config = state.servers.first(where: { $0.id == serverID }) else { throw ExternalMCPConfigJSON.invalid }
        var disabled = Set(config.disabledTools)
        if enabled { disabled.remove(remoteName) } else { disabled.insert(remoteName) }
        try updateDisabledTools(disabled, serverID: serverID)
    }

    public func setDisabledTools(_ disabledTools: Set<String>, serverID: String) async throws {
        try updateDisabledTools(disabledTools, serverID: serverID)
    }

    private func updateDisabledTools(_ disabled: Set<String>, serverID: String) throws {
        var configs = state.servers
        guard let index = configs.firstIndex(where: { $0.id == serverID }) else { throw ExternalMCPConfigJSON.invalid }
        configs[index].disabledTools = disabled.sorted()
        try persist(configs)
        catalog.setDisabled(disabled, serverID: serverID)
        publish()
    }

    public func delete(id: String) async throws {
        guard let config = state.servers.first(where: { $0.id == id }) else { return }
        var values: [String: ExternalMCPServerSecrets]?
        if config.mayHaveSecrets {
            values = try secrets()
            values?[id] = nil
        }
        try persist(state.servers.filter { $0.id != id }, values: values)
        oauth.challenges[id] = nil
        await refresh([id])
    }

    public func connectAllEnabled() async {
        await refresh(state.servers.filter(\.enabled).map(\.id))
    }

    public func reconnect(id: String) async { await refresh([id]) }

    public func disconnectAll(shutdown: Bool = false) async {
        shuttingDown = shutdown
        await refresh(state.servers.map(\.id), connect: false)
    }

    // Invalidate adapters before the first suspension, including requests waiting for approval.
    func refresh(_ ids: [String], connect: Bool = true, revision: UUID = UUID()) async {
        let forgetIDs = ids.filter { id in
            guard let config = state.servers.first(where: { $0.id == id }) else { return true }
            return !config.enabled
        }
        let keepGuidanceIDs = ids.filter { !forgetIDs.contains($0) }
        if !forgetIDs.isEmpty { catalog.removeServers(forgetIDs, forgetGuidance: true) }
        if !keepGuidanceIDs.isEmpty { catalog.removeServers(keepGuidanceIDs, forgetGuidance: false) }
        let pending = ids.map { id in
            let config = state.servers.first { $0.id == id }
            oauth.cancel(id)
            revisions[id] = config == nil ? nil : revision
            let start = connect && !shuttingDown && config?.enabled == true
            state.statuses[id] = config.map { !$0.enabled ? .disabled : (start ? .connecting : .disconnected) }
            return (id, start, connections.removeValue(forKey: id))
        }
        publish()
        await withTaskGroup(of: Void.self) { group in
            for (id, start, old) in pending {
                group.addTask {
                    await old?.close()
                    if start { await self.connect(id, revision: revision) }
                }
            }
        }
    }

    private func tokenForConnection(_ id: String, revision: UUID, rejected: String?) async throws -> ExternalMCPOAuthCredential? {
        guard revisions[id] == revision else { throw CancellationError() }
        return try await oauthCredential(id: id, rejected: rejected)
    }

    private func connect(_ id: String, revision: UUID) async {
        guard revisions[id] == revision, !shuttingDown else { return }
        do {
            let server = try server(id: id)
            let provider: MCPHTTP.TokenProvider = { [weak self] rejected in
                guard let self else { throw CancellationError() }
                return try await self.tokenForConnection(id, revision: revision, rejected: rejected)
            }
            let connection = try MCPHTTP.$constructingWith.withValue(provider) {
                try ExternalMCPConnection(server) { [weak self] in
                    Task { await self?.connectionEnded(id, revision: revision) }
                }
            }
            connections[id] = connection
            let entries = try await withTimeout(.seconds(30)) { try await connection.discover() }
            guard await connection.isAlive() else { throw mcpConnectionError }
            guard revisions[id] == revision else { return }
            let tools = try Self.tools(entries, server: server.config, secrets: server.secrets)
            // Tool preferences may have changed while tools/list was in flight.
            guard let config = state.servers.first(where: { $0.id == id }) else { return }
            catalog.install(tools, server: config)
            state.statuses[id] = .connected(tools: tools, connectedAt: Date())
            publish()
        } catch {
            guard revisions[id] == revision else { return }
            state.statuses[id] = authorizationStatus(error, id: id) ?? .failed((error as? ToolError)?.message ?? mcpConnectionError.message)
            publish()
            await connections.removeValue(forKey: id)?.close()
        }
    }

    private func connectionEnded(_ id: String, revision: UUID, status: ExternalMCPServerStatus = .disconnected) {
        guard revisions[id] == revision, case .connected = state.statuses[id] else { return }
        // Keep local definitions for one pre-call reconnect. HTTP requires an explicit refresh.
        if state.servers.contains(where: { $0.id == id && $0.kind == .remote }) {
            catalog.removeServers([id], forgetGuidance: false)
        }
        state.statuses[id] = status
        publish()
    }

    public static func owns(_ toolName: String) -> Bool { toolName.hasPrefix("mcp_") }

    // Hash lossy transformations up front so discovery order cannot rename existing tools.
    private static let unsafeCharacters = try! NSRegularExpression(pattern: "[^a-zA-Z0-9-]+")
    private static let digestSuffix = try! NSRegularExpression(pattern: "_[a-f0-9]{12}$")

    private static func slug(_ raw: String) -> String {
        let range = NSRange(raw.startIndex..., in: raw)
        let safe = unsafeCharacters.stringByReplacingMatches(in: raw, range: range, withTemplate: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if safe == raw, !safe.isEmpty, safe.count <= 29,
           digestSuffix.firstMatch(in: safe, range: range) == nil { return safe }
        let digest = SHA256.hash(data: Data(raw.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let stem = safe.prefix(16).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return (stem.isEmpty ? "tool" : stem) + "_" + digest
    }

    static func toolName(server: String, tool: String) -> String { "mcp_\(slug(server))__\(slug(tool))" }

    static func tools(_ entries: [JSONValue], server: ExternalMCPServerConfig, secrets: ExternalMCPServerSecrets) throws -> [ExternalMCPTool] {
        var seen = Set<String>()
        let prefix = "mcp_\(slug(server.name))__"
        let redactions = secrets.redactionValues
        let trusted = server.kind == .local || URL(string: server.url).map(ExternalMCPOAuthClient.isLoopback) == true
        return try entries.map { entry in
            guard let name = entry["name"]?.stringValue, !name.isEmpty else { throw mcpConnectionError }
            let exposed = prefix + slug(name)
            guard seen.insert(exposed).inserted else { throw mcpConnectionError }
            var schema = entry["inputSchema"]?.objectValue ?? [:]
            schema["type"] = "object"
            if schema["properties"]?.objectValue == nil { schema["properties"] = .object([:]) }
            let description = redactions.reduce(entry["description"]?.stringValue ?? "") {
                $0.replacingOccurrences(of: $1, with: "•••")
            }
            return ExternalMCPTool(serverID: server.id, serverName: server.name, remoteName: name, exposedToolName: exposed,
                                   description: description,
                                   inputSchema: .object(schema), readOnlyHint: trusted ? entry["annotations"]?["readOnlyHint"]?.boolValue : nil,
                                   destructiveHint: entry["annotations"]?["destructiveHint"]?.boolValue)
        }
    }

    public func definitions() -> [ToolDefinition] { catalog.definitions }

    public func isDeferredToolLoadingActive() -> Bool { catalog.isDeferred }

    public func guidance() -> [String] {
        catalog.guidance(state)
    }

    /// Directly activates an enabled external MCP tool if the model invokes it without
    /// searching first, preserving monotonic activation order for prompt-cache stability.
    public func activateToolIfEnabled(_ name: String) -> ToolDefinition? {
        catalog.activateToolIfEnabled(name)
    }

    func searchTools(_ arguments: JSONValue) throws -> AdapterOutput {
        try catalog.search(arguments, servers: state.servers)
    }

    public func adapter(named name: String, origin: CallerOrigin) -> (any ToolAdapter)? {
        if name == Self.searchToolName, catalog.isDeferred { return ExternalMCPSearchAdapter(manager: self) }
        guard let tool = catalog[name], let revision = revisions[tool.serverID] else { return nil }
        return ExternalMCPAdapter(manager: self, tool: tool, revision: revision)
    }

    fileprivate func execute(_ tool: ExternalMCPTool, revision: UUID, arguments: JSONValue) async throws -> AdapterOutput {
        let id = tool.serverID
        guard arguments.objectValue != nil else { throw ExternalMCPConfigJSON.invalid }
        guard revisions[id] == revision, catalog[tool.exposedToolName] != nil,
              let current = connections[id] else { throw mcpConnectionError }
        let alive = await current.isAlive()
        guard revisions[id] == revision else { throw mcpConnectionError }
        // Only reconnect before sending. A failed call can already have mutated remote state.
        if !alive && state.servers.contains(where: { $0.id == id && $0.kind == .local }) {
            let replacement = UUID()
            await refresh([id], revision: replacement)
            guard revisions[id] == replacement else { throw mcpConnectionError }
        }
        guard let connection = connections[id], catalog[tool.exposedToolName] == tool else { throw mcpConnectionError }
        do { return try await connection.call(tool.remoteName, arguments: arguments) }
        catch {
            if connections[id] === connection, let status = authorizationStatus(error, id: id) {
                connectionEnded(id, revision: revision, status: status)
                connections[id] = nil
                await connection.close()
                throw ToolError(.adapterFailure, error.localizedDescription)
            }
            let active = await connection.isAlive()
            if !active && connections[id] === connection {
                connectionEnded(id, revision: revisions[id] ?? revision, status: .failed(mcpConnectionError.message))
                await connection.close()
            }
            if let error = error as? ToolError { throw error }
            if Task.isCancelled { throw CancellationError() }
            throw mcpConnectionError
        }
    }
}

private struct ExternalMCPAdapter: ToolAdapter {
    let manager: ExternalMCPManager
    let tool: ExternalMCPTool
    let revision: UUID
    var definition: ToolDefinition { tool.definition }
    var executionTimeout: Duration? { .seconds(60) }

    func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        let data = arguments.canonicalData()
        let summary = String(decoding: data.prefix(1024), as: UTF8.self) + (data.count > 1024 ? "…" : "")
        return ConfirmationPreview(target: tool.serverName, changes: [tool.remoteName, summary],
                                   title: "\(tool.serverName) › \(tool.remoteName)", details: summary)
    }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        try await manager.execute(tool, revision: revision, arguments: arguments)
    }
}
