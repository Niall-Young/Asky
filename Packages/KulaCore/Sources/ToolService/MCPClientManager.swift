import Foundation
import Contracts
import LocalStore

/// Manages user-configured external MCP servers (local stdio + remote Streamable HTTP/SSE + OAuth 2.1)
/// that expose tools and resources to Asky's built-in AI.
public actor MCPClientManager {
    public static let settingsKey = "mcp.client.servers"
    public static let idleSessionTimeout: Duration = .seconds(300)

    public typealias SessionFactory = @Sendable (MCPServerConfig, MCPOAuthCoordinator) throws -> any MCPClientSession

    private let store: LocalStore
    public nonisolated let oauth: MCPOAuthCoordinator
    private let sessionFactory: SessionFactory
    private var records: [MCPServerConfig]
    private var sessions: [String: any MCPClientSession] = [:]
    private var idleTasks: [String: Task<Void, Never>] = [:]

    public init(
        store: LocalStore,
        oauth: MCPOAuthCoordinator? = nil,
        sessionFactory: SessionFactory? = nil
    ) {
        self.store = store
        let resolvedOAuth = oauth ?? MCPOAuthCoordinator()
        self.oauth = resolvedOAuth
        self.sessionFactory = sessionFactory ?? { config, oauthCoordinator in
            switch config.transport {
            case .stdio:
                return MCPStdioClientSession(config: config)
            case .http:
                return try MCPHTTPClientSession(config: config, oauth: oauthCoordinator)
            }
        }
        self.records = store.codableSetting(Self.settingsKey, as: [MCPServerConfig].self) ?? []
    }

    private func save() {
        store.setCodableSetting(Self.settingsKey, records)
    }

    // MARK: CRUD

    public func servers() -> [MCPServerConfig] {
        records
    }

    public func server(id: String) -> MCPServerConfig? {
        records.first { $0.id == id }
    }

    /// Adds a new MCP server configuration. Pass `oauthClientSecret` to store a manual OAuth secret in Keychain.
    @discardableResult
    public func add(_ raw: MCPServerConfig, oauthClientSecret: String? = nil) async throws -> MCPServerConfig {
        var config = raw.normalized()
        try config.validate()
        let existingKeys = Set(records.map(\.key))
        config.id = config.id.isEmpty ? UUID().uuidString : config.id
        if records.contains(where: { $0.id == config.id }) {
            config.id = UUID().uuidString
        }
        config.key = MCPToolNaming.uniqueKey(for: config.name, existingKeys: existingKeys)
        config.createdAt = Date()

        if config.transport == .http, let secret = oauthClientSecret {
            let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                try await oauth.setManualClientSecret(trimmed, for: config.id)
                config.oauthConfig.hasClientSecret = true
            }
        }

        records.append(config)
        save()
        return config
    }

    /// Updates an existing MCP server configuration.
    /// Pass `oauthClientSecret: .some("")` to clear a stored manual client secret, `.some(value)` to replace it, or `nil` to keep existing.
    @discardableResult
    public func update(_ raw: MCPServerConfig, oauthClientSecret: String? = nil) async throws -> MCPServerConfig {
        guard let index = records.firstIndex(where: { $0.id == raw.id }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的 MCP 服务"))
        }
        let existing = records[index]
        var updated = raw.normalized()
        try updated.validate()
        updated.id = existing.id
        updated.createdAt = existing.createdAt
        if updated.key.isEmpty {
            let otherKeys = Set(records.filter { $0.id != existing.id }.map(\.key))
            updated.key = MCPToolNaming.uniqueKey(for: updated.name, existingKeys: otherKeys)
        } else {
            updated.key = existing.key
        }

        if updated.transport == .http {
            if let secret = oauthClientSecret {
                let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
                try await oauth.setManualClientSecret(trimmed.isEmpty ? nil : trimmed, for: existing.id)
                updated.oauthConfig.hasClientSecret = !trimmed.isEmpty
            } else {
                updated.oauthConfig.hasClientSecret = existing.oauthConfig.hasClientSecret
            }
        } else {
            await oauth.signOut(serverID: existing.id, deleteManualClientSecret: true)
        }

        let endpointChanged = existing.transport != updated.transport
            || existing.url != updated.url
            || existing.oauthConfig.clientID != updated.oauthConfig.clientID
            || existing.oauthConfig.scopes != updated.oauthConfig.scopes
        let connectionChanged = !existing.connectionIdentityMatches(updated) || oauthClientSecret != nil

        if endpointChanged && existing.transport == .http {
            await oauth.signOut(serverID: existing.id, deleteManualClientSecret: false)
            updated.hasOAuthToken = false
            updated.requiresAuth = false
            updated.authIssuer = nil
            updated.authScope = nil
            updated.authExpiresAt = nil
            updated.authHasRefreshToken = false
        } else if updated.transport == .http {
            updated.hasOAuthToken = existing.hasOAuthToken
            updated.requiresAuth = existing.requiresAuth
            updated.authIssuer = existing.authIssuer
            updated.authScope = existing.authScope
            updated.authExpiresAt = existing.authExpiresAt
            updated.authHasRefreshToken = existing.authHasRefreshToken
        }

        if connectionChanged {
            await closeSession(for: existing.id)
            updated.cachedTools = []
            updated.supportsResources = false
            updated.cachedResources = []
            updated.lastSyncedAt = nil
            updated.lastError = nil
            updated.serverInfoName = nil
            updated.serverInfoVersion = nil
            updated.instructions = nil
            updated.disabledTools = existing.disabledTools
        } else {
            updated.cachedTools = existing.cachedTools
            updated.supportsResources = existing.supportsResources
            updated.cachedResources = existing.cachedResources
            updated.lastSyncedAt = existing.lastSyncedAt
            updated.lastError = existing.lastError
            updated.serverInfoName = existing.serverInfoName
            updated.serverInfoVersion = existing.serverInfoVersion
            updated.instructions = existing.instructions
            updated.disabledTools = existing.disabledTools
            if !updated.enabled {
                await closeSession(for: existing.id)
            }
        }

        records[index] = updated
        save()
        return updated
    }

    public func delete(_ id: String) async {
        await closeSession(for: id)
        await oauth.signOut(serverID: id, deleteManualClientSecret: true)
        records.removeAll { $0.id == id }
        save()
    }

    public func setEnabled(_ id: String, _ enabled: Bool) async {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].enabled = enabled
        if !enabled {
            await closeSession(for: id)
        }
        save()
    }

    public func setToolEnabled(serverID: String, toolName: String, enabled: Bool) {
        guard let index = records.firstIndex(where: { $0.id == serverID }) else { return }
        if enabled {
            records[index].disabledTools.remove(toolName)
        } else {
            records[index].disabledTools.insert(toolName)
        }
        save()
    }

    /// Parses and upserts servers from a standard `mcpServers` / `servers` / single-server JSON snippet.
    @discardableResult
    public func importJSON(_ rawJSON: String) async throws -> [MCPServerConfig] {
        let parsed = try MCPConfigImporter.parseWithSecrets(rawJSON)
        var imported: [MCPServerConfig] = []
        for candidate in parsed {
            if let existingIndex = records.firstIndex(where: {
                $0.name.caseInsensitiveCompare(candidate.config.name) == .orderedSame
            }) {
                var merged = candidate.config
                merged.id = records[existingIndex].id
                merged.key = records[existingIndex].key
                let updated = try await update(merged, oauthClientSecret: candidate.oauthClientSecret)
                imported.append(updated)
            } else {
                let added = try await add(candidate.config, oauthClientSecret: candidate.oauthClientSecret)
                imported.append(added)
            }
        }
        return imported
    }

    // MARK: OAuth Sign-In / Sign-Out

    /// Initiates interactive OAuth 2.1 login for a remote HTTP MCP server and immediately syncs its tools.
    @discardableResult
    public func signIn(_ id: String, callbackTimeout: TimeInterval = 300) async throws -> MCPServerConfig {
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的 MCP 服务"))
        }
        let server = records[index]
        guard server.transport == .http else {
            throw ToolError(.invalidArguments, CoreLocalization.text("仅远程 HTTP MCP 服务支持 OAuth 登录"))
        }

        do {
            let summary = try await oauth.authorize(server: server, callbackTimeout: callbackTimeout)
            if let idx = records.firstIndex(where: { $0.id == id }) {
                records[idx].requiresAuth = false
                records[idx].hasOAuthToken = true
                records[idx].authIssuer = summary.issuer
                records[idx].authScope = summary.scope
                records[idx].authExpiresAt = summary.expiresAt
                records[idx].authHasRefreshToken = summary.hasRefreshToken
                records[idx].lastError = nil
                save()
            }
            await closeSession(for: id)
            return try await syncTools(id)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let idx = records.firstIndex(where: { $0.id == id }) {
                records[idx].lastError = error.localizedDescription
                save()
            }
            throw error
        }
    }

    public func cancelSignIn(_ id: String) async {
        await oauth.cancelActiveLogin(for: id)
    }

    /// Revokes stored OAuth tokens, clears Keychain credentials, closes any active session, and updates cached status.
    @discardableResult
    public func signOut(_ id: String) async -> MCPServerConfig? {
        await closeSession(for: id)
        await oauth.signOut(serverID: id, deleteManualClientSecret: false)
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return nil }
        let hadAuth = records[idx].hasOAuthToken
        records[idx].hasOAuthToken = false
        records[idx].authIssuer = nil
        records[idx].authScope = nil
        records[idx].authExpiresAt = nil
        records[idx].authHasRefreshToken = false
        records[idx].requiresAuth = hadAuth
        records[idx].lastError = nil
        save()
        return records[idx]
    }

    // MARK: Discovery & Tool Exposure

    /// Connects to a configured MCP server, runs `initialize`, `tools/list`, and optional `resources/list`.
    @discardableResult
    public func syncTools(_ id: String) async throws -> MCPServerConfig {
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的 MCP 服务"))
        }
        let server = records[index]
        await closeSession(for: id)

        let session: any MCPClientSession
        do {
            session = try sessionFactory(server, oauth)
        } catch {
            records[index].lastError = error.localizedDescription
            save()
            throw error
        }

        do {
            let info = try await session.initialize()
            let tools = try await session.listTools()
            var resources: [MCPDiscoveredResource] = []
            if info.supportsResources {
                resources = (try? await session.listResources()) ?? []
            }

            if server.enabled {
                sessions[id] = session
                scheduleIdleClose(for: id)
            } else {
                await session.close()
            }

            let storedCreds = await oauth.loadCredentials(for: id)
            guard let refreshedIndex = records.firstIndex(where: { $0.id == id }) else {
                throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的 MCP 服务"))
            }
            records[refreshedIndex].cachedTools = tools
            records[refreshedIndex].supportsResources = info.supportsResources
            records[refreshedIndex].cachedResources = resources
            records[refreshedIndex].lastSyncedAt = Date()
            records[refreshedIndex].lastError = nil
            records[refreshedIndex].requiresAuth = false
            records[refreshedIndex].serverInfoName = info.serverName
            records[refreshedIndex].serverInfoVersion = info.serverVersion
            records[refreshedIndex].instructions = info.instructions
            if let creds = storedCreds {
                records[refreshedIndex].hasOAuthToken = true
                records[refreshedIndex].authIssuer = creds.issuer
                records[refreshedIndex].authScope = creds.scope
                records[refreshedIndex].authExpiresAt = creds.expiresAt
                records[refreshedIndex].authHasRefreshToken = creds.refreshToken != nil
            }
            save()
            return records[refreshedIndex]
        } catch let authErr as MCPAuthChallengeError {
            await session.close()
            if let refreshedIndex = records.firstIndex(where: { $0.id == id }) {
                records[refreshedIndex].requiresAuth = true
                records[refreshedIndex].lastError = authErr.localizedDescription
                save()
            }
            throw authErr
        } catch {
            await session.close()
            if let refreshedIndex = records.firstIndex(where: { $0.id == id }) {
                records[refreshedIndex].lastError = error.localizedDescription
                save()
            }
            throw error
        }
    }

    /// Returns ToolDefinitions for all enabled MCP servers whose tools have been discovered.
    public func definitions() -> [ToolDefinition] {
        var defs: [ToolDefinition] = []
        for server in records where server.enabled {
            for tool in server.cachedTools where !server.disabledTools.contains(tool.name) {
                defs.append(toolDefinition(for: tool, server: server))
            }
            if server.supportsResources {
                defs.append(listResourcesDefinition(for: server))
                defs.append(readResourceDefinition(for: server))
            }
        }
        return defs
    }

    /// Resolves a ToolAdapter for an `mcp_<key>__<tool>` name. Never exposed to external MCP callers.
    public func adapter(named name: String, origin: CallerOrigin) -> (any ToolAdapter)? {
        guard case .agent = origin else { return nil }
        for server in records where server.enabled {
            for tool in server.cachedTools where !server.disabledTools.contains(tool.name) {
                let def = toolDefinition(for: tool, server: server)
                if def.name == name {
                    return MCPToolAdapter(
                        definition: def,
                        serverID: server.id,
                        serverName: server.name,
                        originalToolName: tool.name,
                        isReadOnly: tool.isReadOnly,
                        manager: self
                    )
                }
            }
            if server.supportsResources {
                let listDef = listResourcesDefinition(for: server)
                if listDef.name == name {
                    return MCPResourceListAdapter(
                        definition: listDef,
                        serverID: server.id,
                        manager: self
                    )
                }
                let readDef = readResourceDefinition(for: server)
                if readDef.name == name {
                    return MCPResourceReadAdapter(
                        definition: readDef,
                        serverID: server.id,
                        manager: self
                    )
                }
            }
        }
        return nil
    }

    /// Optional system-prompt guidance contributed by enabled MCP servers that declared `instructions`.
    public func guidance() -> [String] {
        records.compactMap { server in
            guard server.enabled,
                  (!server.cachedTools.isEmpty || server.supportsResources),
                  let text = server.instructions?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return nil
            }
            return "MCP 服务「\(server.name)」使用说明：\n\(text)"
        }
    }

    public func shutdown() async {
        for (_, task) in idleTasks { task.cancel() }
        idleTasks.removeAll()
        let active = Array(sessions.values)
        sessions.removeAll()
        for session in active {
            await session.close()
        }
        await oauth.shutdown()
    }

    // MARK: Invocation

    func invoke(
        serverID: String,
        toolName: String,
        arguments: JSONValue,
        isReadOnly: Bool
    ) async throws -> JSONValue {
        guard let server = records.first(where: { $0.id == serverID }), server.enabled else {
            throw ToolError(.sourceDisabled, CoreLocalization.text("该 MCP 服务未启用或已删除"))
        }

        let hadExisting = sessions[serverID] != nil
        do {
            let session = try await ensureSession(for: server)
            let result = try await session.callTool(name: toolName, arguments: arguments)
            scheduleIdleClose(for: serverID)
            if result.isError {
                throw ToolError(.adapterFailure, result.errorMessage ?? CoreLocalization.text("MCP 工具执行失败"))
            }
            return result.output
        } catch let authErr as MCPAuthChallengeError {
            await closeSession(for: serverID)
            markAuthRequired(serverID: serverID, error: authErr)
            throw ToolError(.permissionDenied, authErr.localizedDescription)
        } catch {
            await closeSession(for: serverID)
            if error is CancellationError { throw error }
            // Retry once on a stale session for read-only tools.
            if hadExisting && isReadOnly,
               let refreshed = records.first(where: { $0.id == serverID }), refreshed.enabled {
                do {
                    let session = try await ensureSession(for: refreshed)
                    let result = try await session.callTool(name: toolName, arguments: arguments)
                    scheduleIdleClose(for: serverID)
                    if result.isError {
                        throw ToolError(.adapterFailure, result.errorMessage ?? CoreLocalization.text("MCP 工具执行失败"))
                    }
                    return result.output
                } catch let authErr as MCPAuthChallengeError {
                    await closeSession(for: serverID)
                    markAuthRequired(serverID: serverID, error: authErr)
                    throw ToolError(.permissionDenied, authErr.localizedDescription)
                }
            }
            throw error
        }
    }

    func invokeListResources(serverID: String) async throws -> JSONValue {
        guard let server = records.first(where: { $0.id == serverID }), server.enabled else {
            throw ToolError(.sourceDisabled, CoreLocalization.text("该 MCP 服务未启用或已删除"))
        }
        do {
            let session = try await ensureSession(for: server)
            let resources = try await session.listResources()
            scheduleIdleClose(for: serverID)
            let items: [JSONValue] = resources.map { res in
                var obj: [String: JSONValue] = ["uri": .string(res.uri), "name": .string(res.name)]
                if let desc = res.description { obj["description"] = .string(desc) }
                if let mime = res.mimeType { obj["mimeType"] = .string(mime) }
                return .object(obj)
            }
            return ["resources": .array(items)]
        } catch let authErr as MCPAuthChallengeError {
            await closeSession(for: serverID)
            markAuthRequired(serverID: serverID, error: authErr)
            throw ToolError(.permissionDenied, authErr.localizedDescription)
        }
    }

    func invokeReadResource(serverID: String, uri: String) async throws -> JSONValue {
        guard let server = records.first(where: { $0.id == serverID }), server.enabled else {
            throw ToolError(.sourceDisabled, CoreLocalization.text("该 MCP 服务未启用或已删除"))
        }
        do {
            let session = try await ensureSession(for: server)
            let output = try await session.readResource(uri: uri)
            scheduleIdleClose(for: serverID)
            return output
        } catch let authErr as MCPAuthChallengeError {
            await closeSession(for: serverID)
            markAuthRequired(serverID: serverID, error: authErr)
            throw ToolError(.permissionDenied, authErr.localizedDescription)
        }
    }

    private func markAuthRequired(serverID: String, error: MCPAuthChallengeError) {
        if let idx = records.firstIndex(where: { $0.id == serverID }) {
            records[idx].requiresAuth = true
            records[idx].lastError = error.localizedDescription
            save()
        }
    }

    // MARK: Internals

    private func toolDefinition(for tool: MCPDiscoveredTool, server: MCPServerConfig) -> ToolDefinition {
        let exposedName = MCPToolNaming.exposedToolName(serverKey: server.key, toolName: tool.name)
        let summary = "[\(server.name)] \(tool.description)"
        let schema = MCPToolNaming.normalizeInputSchema(tool.inputSchema)
        if tool.isReadOnly {
            return ToolDefinition(
                name: exposedName,
                summary: summary,
                inputSchema: schema,
                source: .mcp,
                effect: .read,
                writeKind: nil,
                confirmation: .never,
                externallyExposable: false,
                agentExposable: true
            )
        }
        return ToolDefinition(
            name: exposedName,
            summary: summary,
            inputSchema: schema,
            source: .mcp,
            effect: .write,
            writeKind: tool.destructiveHint == true ? .delete : .handoff,
            confirmation: .always,
            externallyExposable: false,
            agentExposable: true
        )
    }

    private func listResourcesDefinition(for server: MCPServerConfig) -> ToolDefinition {
        ToolDefinition(
            name: MCPToolNaming.exposedToolName(serverKey: server.key, toolName: "list_resources"),
            summary: "[\(server.name)] List available MCP resources",
            inputSchema: ["type": "object", "properties": [:]],
            source: .mcp,
            effect: .read,
            writeKind: nil,
            confirmation: .never,
            externallyExposable: false,
            agentExposable: true
        )
    }

    private func readResourceDefinition(for server: MCPServerConfig) -> ToolDefinition {
        ToolDefinition(
            name: MCPToolNaming.exposedToolName(serverKey: server.key, toolName: "read_resource"),
            summary: "[\(server.name)] Read an MCP resource by URI",
            inputSchema: [
                "type": "object",
                "properties": [
                    "uri": ["type": "string", "description": "Resource URI to read"],
                ],
                "required": ["uri"],
            ],
            source: .mcp,
            effect: .read,
            writeKind: nil,
            confirmation: .never,
            externallyExposable: false,
            agentExposable: true
        )
    }

    private func ensureSession(for server: MCPServerConfig) async throws -> any MCPClientSession {
        if let existing = sessions[server.id], await existing.isAlive {
            return existing
        }
        await closeSession(for: server.id)
        let created = try sessionFactory(server, oauth)
        do {
            _ = try await created.initialize()
            sessions[server.id] = created
            scheduleIdleClose(for: server.id)
            return created
        } catch {
            await created.close()
            throw error
        }
    }

    private func scheduleIdleClose(for id: String) {
        idleTasks[id]?.cancel()
        idleTasks[id] = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.idleSessionTimeout)
            } catch {
                return
            }
            await self?.closeSession(for: id)
        }
    }

    private func closeSession(for id: String) async {
        idleTasks.removeValue(forKey: id)?.cancel()
        if let session = sessions.removeValue(forKey: id) {
            await session.close()
        }
    }
}

private struct MCPToolAdapter: ToolAdapter {
    let definition: ToolDefinition
    let serverID: String
    let serverName: String
    let originalToolName: String
    let isReadOnly: Bool
    let manager: MCPClientManager

    var executionTimeout: Duration? { .seconds(60) }
    var deduplicatesArguments: Bool { false }

    func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let details = (try? encoder.encode(arguments)).flatMap { String(data: $0, encoding: .utf8) }
        var changes: [String] = []
        let labels = [
            "title": "标题", "summary": "标题", "query": "查询",
            "text": "内容", "content": "内容", "body": "正文",
            "url": "链接", "path": "路径", "name": "名称",
            "repo": "仓库", "owner": "所有者", "id": "ID",
            "fileKey": "文件", "nodeId": "节点",
        ]
        for (key, value) in (arguments.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let label = labels[key], let text = value.stringValue, !text.isEmpty else { continue }
            changes.append(label + "：" + String(text.prefix(400)))
        }
        let title = CoreLocalization.format("允许「%@」执行 %@？", serverName, originalToolName)
        let target = CoreLocalization.format("将通过「%@」MCP 服务调用 %@", serverName, originalToolName)
        return ConfirmationPreview(target: target, changes: changes, title: title, details: details)
    }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        let output = try await manager.invoke(
            serverID: serverID,
            toolName: originalToolName,
            arguments: arguments,
            isReadOnly: isReadOnly
        )
        return AdapterOutput(output: output)
    }
}

private struct MCPResourceListAdapter: ToolAdapter {
    let definition: ToolDefinition
    let serverID: String
    let manager: MCPClientManager

    var executionTimeout: Duration? { .seconds(45) }
    var deduplicatesArguments: Bool { false }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        AdapterOutput(output: try await manager.invokeListResources(serverID: serverID))
    }
}

private struct MCPResourceReadAdapter: ToolAdapter {
    let definition: ToolDefinition
    let serverID: String
    let manager: MCPClientManager

    var executionTimeout: Duration? { .seconds(45) }
    var deduplicatesArguments: Bool { false }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        guard let uri = arguments["uri"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !uri.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请提供要读取的资源 URI"))
        }
        return AdapterOutput(output: try await manager.invokeReadResource(serverID: serverID, uri: uri))
    }
}
