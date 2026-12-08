import Foundation
import Contracts
import LocalStore

/// Manages user-configured external MCP servers that expose tools to Asky's built-in AI.
public actor MCPClientManager {
    public static let settingsKey = "mcp.client.servers"
    public static let idleSessionTimeout: Duration = .seconds(300)

    public typealias SessionFactory = @Sendable (MCPServerConfig) throws -> any MCPClientSession

    private let store: LocalStore
    private let sessionFactory: SessionFactory
    private var records: [MCPServerConfig]
    private var sessions: [String: any MCPClientSession] = [:]
    private var idleTasks: [String: Task<Void, Never>] = [:]

    public init(store: LocalStore, sessionFactory: SessionFactory? = nil) {
        self.store = store
        self.sessionFactory = sessionFactory ?? { config in
            switch config.transport {
            case .stdio:
                return MCPStdioClientSession(config: config)
            case .http:
                return try MCPHTTPClientSession(config: config)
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

    @discardableResult
    public func add(_ raw: MCPServerConfig) async throws -> MCPServerConfig {
        var config = raw.normalized()
        try config.validate()
        let existingKeys = Set(records.map(\.key))
        config.id = config.id.isEmpty ? UUID().uuidString : config.id
        if records.contains(where: { $0.id == config.id }) {
            config.id = UUID().uuidString
        }
        config.key = MCPToolNaming.uniqueKey(for: config.name, existingKeys: existingKeys)
        config.createdAt = Date()
        records.append(config)
        save()
        return config
    }

    @discardableResult
    public func update(_ raw: MCPServerConfig) async throws -> MCPServerConfig {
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

        let connectionChanged = !existing.connectionIdentityMatches(updated)
        if connectionChanged {
            await closeSession(for: existing.id)
            updated.cachedTools = []
            updated.lastSyncedAt = nil
            updated.lastError = nil
            updated.serverInfoName = nil
            updated.serverInfoVersion = nil
            updated.instructions = nil
        } else {
            updated.cachedTools = existing.cachedTools
            updated.lastSyncedAt = existing.lastSyncedAt
            updated.lastError = existing.lastError
            updated.serverInfoName = existing.serverInfoName
            updated.serverInfoVersion = existing.serverInfoVersion
            updated.instructions = existing.instructions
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

    /// Parses and upserts servers from a standard `mcpServers` / `servers` / single-server JSON snippet.
    @discardableResult
    public func importJSON(_ rawJSON: String) async throws -> [MCPServerConfig] {
        let parsed = try MCPConfigImporter.parse(rawJSON)
        var imported: [MCPServerConfig] = []
        for candidate in parsed {
            if let existingIndex = records.firstIndex(where: {
                $0.name.caseInsensitiveCompare(candidate.name) == .orderedSame
            }) {
                var merged = candidate
                merged.id = records[existingIndex].id
                merged.key = records[existingIndex].key
                let updated = try await update(merged)
                imported.append(updated)
            } else {
                let added = try await add(candidate)
                imported.append(added)
            }
        }
        return imported
    }

    // MARK: Discovery & Session Lifecycle

    /// Connects to the MCP server, performs `initialize` + `tools/list`, and persists the discovered tools.
    @discardableResult
    public func syncTools(_ id: String) async throws -> MCPServerConfig {
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的 MCP 服务"))
        }
        let target = records[index]
        await closeSession(for: id)

        do {
            let session = try sessionFactory(target)
            let info = try await session.initialize()
            let tools = try await session.listTools()

            guard let currentIndex = records.firstIndex(where: { $0.id == id }) else {
                await session.close()
                throw ToolError(.targetNotFound, CoreLocalization.text("未找到指定的 MCP 服务"))
            }
            records[currentIndex].cachedTools = tools
            records[currentIndex].lastSyncedAt = Date()
            records[currentIndex].lastError = nil
            records[currentIndex].serverInfoName = info.serverName
            records[currentIndex].serverInfoVersion = info.serverVersion
            records[currentIndex].instructions = info.instructions
            save()

            if records[currentIndex].enabled {
                sessions[id] = session
                scheduleIdleClose(for: id)
            } else {
                await session.close()
            }
            return records[currentIndex]
        } catch {
            if let currentIndex = records.firstIndex(where: { $0.id == id }) {
                records[currentIndex].lastError = error.localizedDescription
                save()
            }
            await closeSession(for: id)
            throw error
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
    }

    // MARK: ToolService Integration

    public func definitions() -> [ToolDefinition] {
        var seen: Set<String> = []
        var result: [ToolDefinition] = []
        for server in records where server.enabled {
            for tool in server.cachedTools {
                let def = toolDefinition(for: tool, server: server)
                if seen.insert(def.name).inserted {
                    result.append(def)
                }
            }
        }
        return result
    }

    public func adapter(named name: String, origin: CallerOrigin = .agent(sessionID: "")) -> (any ToolAdapter)? {
        if case .mcp = origin { return nil }
        for server in records where server.enabled {
            for tool in server.cachedTools {
                let exposed = MCPToolNaming.exposedToolName(serverKey: server.key, toolName: tool.name)
                if exposed == name {
                    let def = toolDefinition(for: tool, server: server)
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
        }
        return nil
    }

    public func guidance() -> [String] {
        records.filter(\.enabled).compactMap { server in
            guard let instructions = server.instructions?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !instructions.isEmpty else { return nil }
            return "MCP 服务 \(server.name)：\n\(instructions)"
        }
    }

    func invoke(serverID: String, toolName: String, arguments: JSONValue, isReadOnly: Bool) async throws -> JSONValue {
        guard let server = records.first(where: { $0.id == serverID }), server.enabled else {
            throw ToolError(.sourceDisabled, CoreLocalization.text("MCP 服务已停用或不存在"))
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
        } catch let error as ToolError where error.code == .adapterFailure || error.code == .permissionDenied || error.code == .invalidArguments {
            throw error
        } catch {
            await closeSession(for: serverID)
            // Retry once with a fresh session only when reusing an older connection for a read-only tool.
            if hadExisting && isReadOnly,
               let refreshed = records.first(where: { $0.id == serverID }), refreshed.enabled {
                let session = try await ensureSession(for: refreshed)
                let result = try await session.callTool(name: toolName, arguments: arguments)
                scheduleIdleClose(for: serverID)
                if result.isError {
                    throw ToolError(.adapterFailure, result.errorMessage ?? CoreLocalization.text("MCP 工具执行失败"))
                }
                return result.output
            }
            throw error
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

    private func ensureSession(for server: MCPServerConfig) async throws -> any MCPClientSession {
        if let existing = sessions[server.id], await existing.isAlive {
            return existing
        }
        await closeSession(for: server.id)
        let created = try sessionFactory(server)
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
