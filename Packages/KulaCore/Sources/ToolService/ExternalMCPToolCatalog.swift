import Contracts
import Foundation

extension ExternalMCPTool {
    var compactSummary: String {
        var result = ""
        var space = false
        var remaining = 280
        for part in [serverName, " · ", remoteName, " — ", description] {
            for character in part {
                if character.isWhitespace {
                    space = !result.isEmpty
                    continue
                }
                if remaining <= (space ? 1 : 0) { return result }
                if space { result.append(" "); remaining -= 1; space = false }
                result.append(character)
                remaining -= 1
            }
        }
        return result
    }

    fileprivate var searchResult: JSONValue {
        let permission = destructiveHint == true ? "destructive" : (readOnlyHint == true ? "readOnly" : "write")
        return ["exposedToolName": .string(exposedToolName), "serverName": .string(serverName),
                "remoteName": .string(remoteName), "permission": .string(permission),
                "description": .string(description), "inputSchema": inputSchema]
    }
}

/// Owned by ExternalMCPManager. Discovery order is stable within each server, even when
/// connections finish out of order. Only enabled entries are addressable by adapters.
struct ExternalMCPToolCatalog {
    private let limit: Int
    private var discovered: [String: [ExternalMCPTool]] = [:]
    private var enabled: [String: ExternalMCPTool] = [:]
    private var names: [String: [String]] = [:]
    /// Last discovered enabled tool names per server, preserved across transient disconnects
    /// so system-prompt `guidance(_:)` does not jitter when connections flap.
    private var stableNames: [String: [String]] = [:]
    // A handful of very large schemas can still overflow the host's 1 MiB frame.
    // Budget complete search rows so descriptions and schemas are never split.
    private static let activationBudget = 256 * 1024
    private struct Activation {
        let name: String
        let bytes: Int
    }
    /// Monotonically appended active tools in deferred mode (existing positions remain fixed
    /// to preserve Prompt Cache prefix; oldest entries are evicted only when exceeding limits).
    private var recent: [Activation] = []
    private var cachedDefinitions: [ToolDefinition]?

    init(directExposureLimit: Int) { limit = max(1, directExposureLimit) }

    var isDeferred: Bool { enabled.count > limit }
    subscript(name: String) -> ExternalMCPTool? { enabled[name] }

    var definitions: [ToolDefinition] {
        mutating get {
            if let cachedDefinitions { return cachedDefinitions }
            let result = isDeferred
                ? [ExternalMCPSearchAdapter.definition] + recent.compactMap { enabled[$0.name]?.definition }
                : enabled.values.map(\.definition).sorted { $0.name < $1.name }
            cachedDefinitions = result
            return result
        }
    }

    mutating func install(_ tools: [ExternalMCPTool], server: ExternalMCPServerConfig) {
        discovered[server.id] = tools
        setDisabled(Set(server.disabledTools), serverID: server.id)
    }

    mutating func setDisabled(_ disabled: Set<String>, serverID: String) {
        guard let tools = discovered[serverID] else { return }
        for name in names[serverID] ?? [] { enabled[name] = nil }
        let exposed = tools.compactMap { tool -> String? in
            guard !disabled.contains(tool.remoteName) else { return nil }
            enabled[tool.exposedToolName] = tool
            return tool.exposedToolName
        }
        names[serverID] = exposed
        stableNames[serverID] = exposed
        invalidate()
    }

    mutating func removeServers(_ ids: [String], forgetGuidance: Bool = true) {
        for id in ids {
            discovered[id] = nil
            for name in names.removeValue(forKey: id) ?? [] { enabled[name] = nil }
            if forgetGuidance { stableNames[id] = nil }
        }
        invalidate()
    }

    private mutating func invalidate() {
        if isDeferred { recent.removeAll { enabled[$0.name] == nil } }
        else { recent.removeAll() }
        cachedDefinitions = nil
    }

    /// Generates stable system-prompt guidance strictly from `config.enabled == true`
    /// without checking transient `.connected`/`.disconnected` runtime status, protecting
    /// `messages[0]` prompt-cache stability across connection flaps.
    func guidance(_ state: ExternalMCPSnapshot) -> [String] {
        let enabledServers = state.servers.filter(\.enabled)
        guard !enabledServers.isEmpty else { return [] }
        let deferred = isDeferred || stableTotalToolCount(for: enabledServers) > limit
        let services: [String] = enabledServers.compactMap { config in
            let name = config.name.prefix(64)
            if let tools = stableNames[config.id] {
                guard !tools.isEmpty else { return nil }
                if deferred { return "\(name) (\(tools.count))" }
                return "MCP · \(name): " + tools.joined(separator: ", ")
            }
            if deferred { return "\(name)" }
            return "MCP · \(name)"
        }
        guard !services.isEmpty else { return [] }
        guard deferred else { return services }
        return ["MCP · \(services.joined(separator: ", "))。先调用 mcp_search_tools 搜索并加载工具，再按返回的 exposedToolName 和 inputSchema 调用。"]
    }

    private func stableTotalToolCount(for enabledServers: [ExternalMCPServerConfig]) -> Int {
        enabledServers.reduce(0) { total, config in
            total + (stableNames[config.id]?.count ?? 0)
        }
    }

    /// Directly activates an enabled external MCP tool when the model invokes it without calling
    /// `mcp_search_tools` first, appending it monotonically at the tail of the active set.
    mutating func activateToolIfEnabled(_ name: String) -> ToolDefinition? {
        guard let tool = enabled[name] else { return nil }
        if isDeferred {
            let bytes = tool.searchResult.estimatedMCPBytes
            if bytes <= Self.activationBudget {
                appendMonotonically([Activation(name: tool.exposedToolName, bytes: bytes)])
            }
        }
        return tool.definition
    }

    /// Appends newly activated tools at the tail while keeping previously activated tools
    /// in their original slots; evicts oldest entries from the front only when exceeding
    /// `limit` or `activationBudget` (256 KiB).
    private mutating func appendMonotonically(_ incoming: [Activation]) {
        guard !incoming.isEmpty else { return }
        let existingNames = Set(recent.map(\.name))
        var updated = recent
        for item in incoming where !existingNames.contains(item.name) {
            if !updated.contains(where: { $0.name == item.name }) {
                updated.append(item)
            }
        }
        var totalBytes = updated.reduce(0) { $0 + $1.bytes }
        while updated.count > limit || (totalBytes > Self.activationBudget && updated.count > 1) {
            let removed = updated.removeFirst()
            totalBytes -= removed.bytes
        }
        recent = updated
        cachedDefinitions = nil
    }

    mutating func search(_ arguments: JSONValue, servers: [ExternalMCPServerConfig]) throws -> AdapterOutput {
        guard isDeferred, let query = arguments["query"]?.stringValue,
              arguments["server"] == nil || arguments["server"]?.stringValue != nil,
              arguments["limit"] == nil || arguments["limit"]?.numberValue != nil else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请提供有效的 MCP 工具搜索条件"))
        }
        let count = min(limit, arguments["limit"]?.clampedInt(in: 1...20) ?? 10)
        let filter = arguments["server"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let terms = keyword.split(whereSeparator: \.isWhitespace).map(String.init)
        // Prefer exact identifiers over substring matches without sorting the entire catalogue.
        var exact: [ExternalMCPTool] = []
        var matches: [ExternalMCPTool] = []
        search: for server in servers where filter.isEmpty || server.name.caseInsensitiveCompare(filter) == .orderedSame {
            let service = server.name.lowercased()
            for name in names[server.id] ?? [] {
                guard let tool = enabled[name] else { continue }
                let remote = tool.remoteName.lowercased(), exposed = name.lowercased()
                if remote == keyword || exposed == keyword {
                    exact.append(tool)
                    if exact.count == count { break search }
                } else if matches.count < count && terms.allSatisfy({ term in
                    remote.contains(term) || exposed.contains(term) || service.contains(term)
                        || tool.description.localizedCaseInsensitiveContains(term)
                }) {
                    matches.append(tool)
                    if keyword.isEmpty && matches.count == count { break search }
                }
            }
        }

        var remaining = Self.activationBudget
        var incoming: [Activation] = []
        var results: [JSONValue] = []
        for tool in (exact + matches).prefix(count) {
            let row = tool.searchResult
            let bytes = row.estimatedMCPBytes
            guard bytes <= remaining else {
                if !results.isEmpty { break }
                throw ToolError(.adapterFailure, CoreLocalization.text("MCP 工具的描述和参数定义超过 256 KB，无法加载"))
            }
            remaining -= bytes
            results.append(row)
            incoming.append(Activation(name: tool.exposedToolName, bytes: bytes))
        }
        appendMonotonically(incoming)
        return AdapterOutput(output: ["tools": .array(results)])
    }
}

struct ExternalMCPSearchAdapter: ToolAdapter {
    let manager: ExternalMCPManager
    static let definition = ToolDefinition(
        name: ExternalMCPManager.searchToolName,
        summary: "搜索并加载外部 MCP 工具。按工具名、服务名或描述搜索，多个关键词用空格分隔，空字符串列出目录。",
        inputSchema: ["type": "object", "properties": [
            "query": ["type": "string"], "server": ["type": "string"],
            "limit": ["type": "integer", "minimum": 1, "maximum": 20, "default": 10]
        ], "required": ["query"], "additionalProperties": false],
        source: .plugins, effect: .read, confirmation: .never, externallyExposable: false
    )

    var definition: ToolDefinition { Self.definition }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        try await manager.searchTools(arguments)
    }
}
