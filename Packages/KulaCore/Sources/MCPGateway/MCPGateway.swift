import Foundation
import Darwin
import CryptoKit
import Security
import os
import Contracts
import LocalStore
import ToolService
import MCPLink

/// Host-supplied snapshots for read-only MCP resources exposed by `MCPGateway`.
public struct MCPResourceContext: Sendable {
    public var settingsSnapshot: @Sendable () -> JSONValue
    public var quicklinks: @Sendable () -> JSONValue
    public var memoryIndex: @Sendable () -> String
    public var runtimeStatus: @Sendable () async -> JSONValue

    public init(
        settingsSnapshot: @escaping @Sendable () -> JSONValue = { .object([:]) },
        quicklinks: @escaping @Sendable () -> JSONValue = { .array([]) },
        memoryIndex: @escaping @Sendable () -> String = { "" },
        runtimeStatus: @escaping @Sendable () async -> JSONValue = { .object([:]) }
    ) {
        self.settingsSnapshot = settingsSnapshot
        self.quicklinks = quicklinks
        self.memoryIndex = memoryIndex
        self.runtimeStatus = runtimeStatus
    }
}

/// External MCP instances: registration, credential check, per-instance capability gating,
/// progressive tool disclosure via meta-tools, and read-only MCP resources. Every capability
/// starts OFF for newly registered instances; writes always go through native confirmation.
public struct MCPGateway: Sendable {
    /// Meta-tool names exposed by `tools/list` for progressive disclosure.
    public static let discoverToolsName = "asky_discover_tools"
    public static let callToolName = "asky_call_tool"
    /// Automatic schema inclusion threshold for filtered `asky_discover_tools` queries.
    private static let autoIncludeSchemaLimit = 12

    /// High-sensitivity personal data sources that require explicit per-instance opt-in
    /// and are visually highlighted in MCP settings.
    public static let sensitiveSources: Set<DataSourceID> = [.memory, .clipboard, .conversations, .terminal]

    private let store: LocalStore
    private let instances: MCPInstanceStore
    private let tools: ToolService
    private let resources: MCPResourceContext

    public init(store: LocalStore, tools: ToolService, resources: MCPResourceContext = .init()) {
        self.store = store
        instances = MCPInstanceStore(store)
        self.tools = tools
        self.resources = resources
    }

    /// Creates a disabled, read-only instance with no capabilities enabled.
    /// The credential is returned once and only its hash is stored.
    public func register(name: String) throws -> (MCPInstance, credential: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ToolError(.adapterFailure, CoreLocalization.text("无法生成凭据"))
        }
        let credential = "kmcp_" + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let inst = MCPInstance(name: name)
        try instances.save(inst, credentialHash: Self.hash(credential))
        return (inst, credential)
    }

    public static func hash(_ credential: String) -> String {
        SHA256.hash(data: Data(credential.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Looks the instance up on every call so edits and revocation apply immediately.
    public func authenticate(_ credential: String) -> MCPInstance? {
        instances.instance(credentialHash: Self.hash(credential))
    }

    /// Underlying tools authorized for the instance under the current policy.
    public func authorizedTools(credential: String) async -> [ToolDefinition]? {
        guard let inst = authenticate(credential), inst.enabled else { return nil }
        return await tools.definitions(for: .mcp(instanceID: inst.id))
    }

    /// Exposes a constant-size progressive disclosure interface (`asky_discover_tools` +
    /// `asky_call_tool`) instead of dumping every authorized tool schema into client context.
    public func listTools(credential: String) async -> [ToolDefinition]? {
        guard let inst = authenticate(credential), inst.enabled else { return nil }
        let authorized = await tools.definitions(for: .mcp(instanceID: inst.id))
        return Self.metaToolDefinitions(for: authorized, readOnly: inst.readOnly)
    }

    /// Writes from MCP always go through native confirmation (ToolService policy); client-declared
    /// confirmation fields are stripped by `ActionRequest`.
    /// Supports both progressive meta-tools (`asky_discover_tools` / `asky_call_tool`) and direct
    /// calls to authorized underlying tool names for backward compatibility.
    public func call(credential: String, tool: String, arguments: JSONValue) async -> ExecutionResult {
        let requestID = UUID().uuidString
        guard let inst = authenticate(credential), inst.enabled else {
            return .failure(requestID, .permissionDenied, CoreLocalization.text("MCP 实例未启用或已撤销"), status: .rejected)
        }
        if tool == Self.discoverToolsName {
            let authorized = await tools.definitions(for: .mcp(instanceID: inst.id))
            return Self.discoverTools(authorized: authorized, instance: inst, requestID: requestID, arguments: arguments)
        }
        if tool == Self.callToolName {
            return await callViaMetaTool(instance: inst, requestID: requestID, arguments: arguments)
        }
        let req = ActionRequest(requestID: requestID, tool: tool, arguments: arguments,
                                origin: .mcp(instanceID: inst.id), intent: .explicitRequest)
        return await tools.submit(req)
    }

    private func callViaMetaTool(instance: MCPInstance, requestID: String, arguments: JSONValue) async -> ExecutionResult {
        guard let obj = arguments.objectValue else {
            return .failure(requestID, .invalidArguments, CoreLocalization.text("参数必须为 JSON 对象"), status: .rejected)
        }
        guard let rawTool = obj["tool"]?.stringValue else {
            return .failure(requestID, .invalidArguments, CoreLocalization.text("缺少参数 tool（目标工具名称）"), status: .rejected)
        }
        let targetTool = rawTool.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetTool.isEmpty else {
            return .failure(requestID, .invalidArguments, CoreLocalization.text("参数 tool 不能为空"), status: .rejected)
        }
        if targetTool == Self.callToolName || targetTool == Self.discoverToolsName {
            return .failure(requestID, .invalidArguments, CoreLocalization.text("请直接调用元工具，不要通过 asky_call_tool 嵌套调用"), status: .rejected)
        }
        let targetArgs: JSONValue
        if let provided = obj["arguments"], provided != .null {
            guard provided.objectValue != nil else {
                return .failure(requestID, .invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "arguments"), status: .rejected)
            }
            targetArgs = provided
        } else {
            targetArgs = .object([:])
        }
        let req = ActionRequest(requestID: requestID, tool: targetTool, arguments: targetArgs,
                                origin: .mcp(instanceID: instance.id), intent: .explicitRequest)
        let result = await tools.submit(req)
        if result.error?.code == .unknownTool {
            return .failure(
                requestID,
                .unknownTool,
                CoreLocalization.format("未知工具：%@，请先调用 asky_discover_tools 查询可用工具名称", targetTool),
                status: result.status
            )
        }
        return result
    }

    private static func metaToolDefinitions(for authorized: [ToolDefinition], readOnly: Bool) -> [ToolDefinition] {
        let grouped = sourceSummary(for: authorized)
        let discoverSummary: String
        if grouped.isEmpty {
            discoverSummary = CoreLocalization.text(
                "按需发现当前 Asky 实例已授权的工具与参数定义，随后通过 asky_call_tool 执行；当前暂无已授权数据源，请在 Asky 设置中开启"
            )
        } else {
            let overview = grouped.map { "\($0.source.rawValue)(\($0.count))" }.joined(separator: ", ")
            let modeSuffix = readOnly ? CoreLocalization.text("（只读模式）") : ""
            discoverSummary = CoreLocalization.format(
                "按需发现当前 Asky 实例已授权的工具与参数定义，随后通过 asky_call_tool 执行；当前已授权数据源%@：%@",
                modeSuffix,
                overview
            )
        }

        let discoverSchema: JSONValue = [
            "type": "object",
            "properties": [
                "query": [
                    "type": "string",
                    "description": .string(CoreLocalization.text("按关键词搜索工具名称、简介或数据源（支持中英文与空格分词）")),
                ],
                "source": [
                    "type": "string",
                    "description": .string(CoreLocalization.text("按数据源 ID 精确过滤，例如 notepad、calendar、memory、chrome、web")),
                ],
                "names": [
                    "type": "array",
                    "items": ["type": "string"],
                    "description": .string(CoreLocalization.text("按工具名列表批量获取完整 inputSchema")),
                ],
                "effect": [
                    "type": "string",
                    "enum": ["read", "write"],
                    "description": .string(CoreLocalization.text("按只读（read）或写入（write）过滤")),
                ],
                "includeSchema": [
                    "type": "boolean",
                    "description": .string(CoreLocalization.text("是否返回完整 inputSchema；指定 names/source 或少量关键词命中时默认返回，无条件浏览目录时默认省略以节省上下文")),
                ],
            ],
            "additionalProperties": false,
        ]

        let callSchema: JSONValue = [
            "type": "object",
            "properties": [
                "tool": [
                    "type": "string",
                    "description": .string(CoreLocalization.text("通过 asky_discover_tools 发现的目标工具名称")),
                ],
                "arguments": [
                    "type": "object",
                    "description": .string(CoreLocalization.text("传给目标工具的参数对象，无参数时可省略或传空对象")),
                ],
            ],
            "required": ["tool"],
            "additionalProperties": false,
        ]

        return [
            ToolDefinition(
                name: discoverToolsName,
                summary: discoverSummary,
                inputSchema: discoverSchema,
                source: .askySettings,
                effect: .read,
                confirmation: .never,
                externallyExposable: true,
                agentExposable: false
            ),
            ToolDefinition(
                name: callToolName,
                summary: CoreLocalization.text("执行通过 asky_discover_tools 发现的 Asky 工具，写操作会自动触发 Asky 原生确认"),
                inputSchema: callSchema,
                source: .askySettings,
                effect: .write,
                writeKind: .handoff,
                confirmation: .always,
                externallyExposable: true,
                agentExposable: false
            ),
        ]
    }

    private struct SourceSummary {
        let source: DataSourceID
        let count: Int
        let readCount: Int
        let writeCount: Int
    }

    private static func sourceSummary(for definitions: [ToolDefinition]) -> [SourceSummary] {
        var counts: [DataSourceID: (read: Int, write: Int)] = [:]
        for def in definitions {
            var entry = counts[def.source] ?? (0, 0)
            if def.effect == .write { entry.write += 1 } else { entry.read += 1 }
            counts[def.source] = entry
        }
        return counts
            .map { SourceSummary(source: $0.key, count: $0.value.read + $0.value.write, readCount: $0.value.read, writeCount: $0.value.write) }
            .sorted { $0.source.rawValue < $1.source.rawValue }
    }

    private static func discoverTools(
        authorized: [ToolDefinition],
        instance: MCPInstance,
        requestID: String,
        arguments: JSONValue
    ) -> ExecutionResult {
        let obj: [String: JSONValue]
        if arguments == .null {
            obj = [:]
        } else if let dict = arguments.objectValue {
            obj = dict
        } else {
            return .failure(requestID, .invalidArguments, CoreLocalization.text("参数必须为 JSON 对象"), status: .rejected)
        }

        let query: String?
        if let rawQuery = obj["query"], rawQuery != .null {
            guard let s = rawQuery.stringValue else {
                return .failure(requestID, .invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "query"), status: .rejected)
            }
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            query = trimmed.isEmpty ? nil : trimmed
        } else {
            query = nil
        }

        let sourceFilter: DataSourceID?
        let unmatchedSourceName: String?
        if let rawSource = obj["source"], rawSource != .null {
            guard let s = rawSource.stringValue else {
                return .failure(requestID, .invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "source"), status: .rejected)
            }
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                sourceFilter = nil
                unmatchedSourceName = nil
            } else if let resolved = resolveSourceID(trimmed) {
                sourceFilter = resolved
                unmatchedSourceName = nil
            } else {
                sourceFilter = nil
                unmatchedSourceName = trimmed
            }
        } else {
            sourceFilter = nil
            unmatchedSourceName = nil
        }

        let requestedNames: Set<String>?
        if let rawNames = obj["names"], rawNames != .null {
            guard let arr = rawNames.arrayValue else {
                return .failure(requestID, .invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "names"), status: .rejected)
            }
            var parsed: Set<String> = []
            for item in arr {
                guard let name = item.stringValue else {
                    return .failure(requestID, .invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "names"), status: .rejected)
                }
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parsed.insert(trimmed) }
            }
            requestedNames = parsed.isEmpty ? nil : parsed
        } else {
            requestedNames = nil
        }

        let effectFilter: ToolEffect?
        if let rawEffect = obj["effect"], rawEffect != .null {
            guard let s = rawEffect.stringValue else {
                return .failure(requestID, .invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "effect"), status: .rejected)
            }
            let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower.isEmpty {
                effectFilter = nil
            } else if let eff = ToolEffect(rawValue: lower) {
                effectFilter = eff
            } else {
                return .failure(requestID, .invalidArguments, CoreLocalization.text("参数 effect 仅支持 read 或 write"), status: .rejected)
            }
        } else {
            effectFilter = nil
        }

        let explicitIncludeSchema: Bool?
        if let rawInclude = obj["includeSchema"], rawInclude != .null {
            guard let flag = rawInclude.boolValue else {
                return .failure(requestID, .invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "includeSchema"), status: .rejected)
            }
            explicitIncludeSchema = flag
        } else {
            explicitIncludeSchema = nil
        }

        var matched: [ToolDefinition]
        if unmatchedSourceName != nil {
            matched = []
        } else {
            matched = authorized
            if let sourceFilter {
                matched = matched.filter { $0.source == sourceFilter }
            }
            if let requestedNames {
                matched = matched.filter { requestedNames.contains($0.name) }
            }
            if let effectFilter {
                matched = matched.filter { $0.effect == effectFilter }
            }
            if let query {
                let tokens = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
                matched = matched
                    .compactMap { def -> (ToolDefinition, Int)? in
                        let score = matchScore(def, tokens: tokens)
                        return score > 0 ? (def, score) : nil
                    }
                    .sorted { lhs, rhs in
                        if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                        return lhs.0.name < rhs.0.name
                    }
                    .map(\.0)
            }
        }

        let isTargeted = requestedNames != nil || sourceFilter != nil || query != nil
        let includeSchema = explicitIncludeSchema ?? (
            requestedNames != nil
                || sourceFilter != nil
                || (isTargeted && matched.count <= Self.autoIncludeSchemaLimit)
        )

        let toolItems: [JSONValue] = matched.map { def in
            var item: [String: JSONValue] = [
                "name": .string(def.name),
                "source": .string(def.source.rawValue),
                "effect": .string(def.effect.rawValue),
                "summary": .string(def.summary),
            ]
            if includeSchema {
                var schema = def.inputSchema
                if schema.objectValue == nil || schema["type"] == nil {
                    schema = ["type": "object", "properties": [:]]
                }
                item["inputSchema"] = schema
            }
            return .object(item)
        }

        let allSourcesJSON: [JSONValue] = sourceSummary(for: authorized).map { s in
            [
                "source": .string(s.source.rawValue),
                "count": .number(Double(s.count)),
                "readCount": .number(Double(s.readCount)),
                "writeCount": .number(Double(s.writeCount)),
            ]
        }

        var output: [String: JSONValue] = [
            "totalAuthorized": .number(Double(authorized.count)),
            "matched": .number(Double(matched.count)),
            "readOnly": .bool(instance.readOnly),
            "schemasIncluded": .bool(includeSchema),
            "sources": .array(allSourcesJSON),
            "tools": .array(toolItems),
        ]
        if !includeSchema && !matched.isEmpty {
            output["hint"] = .string(CoreLocalization.text(
                "当前仅返回轻量目录以节省上下文；传 source、names、query 或 includeSchema: true 可获取完整 inputSchema，然后调用 asky_call_tool 执行"
            ))
        } else if matched.isEmpty {
            if let unmatchedSourceName {
                output["hint"] = .string(CoreLocalization.format(
                    "未识别的数据源：%@，请参考 sources 字段中的已授权数据源",
                    unmatchedSourceName
                ))
            } else if authorized.isEmpty {
                output["hint"] = .string(CoreLocalization.text("当前实例尚未授权任何数据源，请在 Asky 设置中开启"))
            } else {
                output["hint"] = .string(CoreLocalization.text("未匹配到工具，请放宽 query 或参考 sources 字段中的已授权数据源"))
            }
        }
        return ExecutionResult(requestID: requestID, status: .completed, output: .object(output))
    }

    private static func resolveSourceID(_ raw: String) -> DataSourceID? {
        if let direct = DataSourceID(rawValue: raw) { return direct }
        let normalized = normalizeIdentifier(raw)
        return DataSourceID.allCases.first { candidate in
            normalizeIdentifier(candidate.rawValue) == normalized
                || sourceAliases(candidate).contains { normalizeIdentifier($0) == normalized }
        }
    }

    private static func normalizeIdentifier(_ value: String) -> String {
        value.lowercased().filter { $0 != "_" && $0 != "-" && !$0.isWhitespace }
    }

    private static func matchScore(_ def: ToolDefinition, tokens: [String]) -> Int {
        let name = def.name.lowercased()
        let summary = def.summary.lowercased()
        let sourceRaw = def.source.rawValue.lowercased()
        let aliases = sourceAliases(def.source).map { $0.lowercased() }
        var total = 0
        for token in tokens {
            var tokenScore = 0
            if name == token {
                tokenScore = 100
            } else if name.contains(token) {
                tokenScore = 40
            } else if sourceRaw == token || aliases.contains(token) {
                tokenScore = 30
            } else if sourceRaw.contains(token) || aliases.contains(where: { $0.contains(token) }) {
                tokenScore = 20
            } else if summary.contains(token) {
                tokenScore = 15
            } else {
                return 0
            }
            total += tokenScore
        }
        return total
    }

    private static func sourceAliases(_ source: DataSourceID) -> [String] {
        switch source {
        case .calendar: ["日历", "日程", "会议", "event", "schedule"]
        case .reminders: ["提醒", "提醒事项", "待办", "todo", "task"]
        case .notes: ["备忘录", "苹果备忘录", "apple notes"]
        case .contacts: ["通讯录", "联系人", "contact", "people"]
        case .chrome: ["浏览器", "标签页", "书签", "tab", "bookmark", "browser"]
        case .shortcuts: ["快捷指令", "shortcut"]
        case .messages: ["短信", "信息", "imessage", "sms"]
        case .terminal: ["终端", "命令行", "shell", "cli"]
        case .memory: ["记忆", "个人记忆", "偏好", "preference"]
        case .clipboard: ["剪贴板", "粘贴板", "pasteboard"]
        case .maps: ["地图", "路线", "导航", "地点", "route", "place"]
        case .plugins: ["插件", "扩展", "技能", "skill", "extension", "cli"]
        case .web: ["网页", "联网", "搜索", "search", "fetch"]
        case .snippets: ["文本片段", "片段", "模板", "snippet"]
        case .quicklinks: ["快速链接", "快链", "链接", "quicklink"]
        case .windowManagement: ["窗口", "分屏", "布局", "window", "tile", "room"]
        case .systemActions: ["系统操作", "系统动作", "系统控制", "system"]
        case .askySettings: ["设置", "状态", "配置", "计算器", "settings", "status", "calculator"]
        case .notepad: ["记事本", "笔记", "markdown", "note"]
        case .conversations: ["对话", "聊天记录", "历史对话", "chat", "history"]
        case .launcher: ["启动器", "搜索", "打开", "open", "search"]
        }
    }

    public func listResources(credential: String) async -> [MCPResourceDescriptor]? {
        guard let inst = authenticate(credential), inst.enabled else { return nil }
        let origin = CallerOrigin.mcp(instanceID: inst.id)
        var out: [MCPResourceDescriptor] = []

        if await tools.isSourceAllowed(.askySettings, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://status",
                name: CoreLocalization.text("Asky 运行状态"),
                description: CoreLocalization.text("Asky 运行概况、各模块计数与近期使用统计"),
                mimeType: "application/json",
                source: .askySettings
            ))
            out.append(MCPResourceDescriptor(
                uri: "asky://settings",
                name: CoreLocalization.text("Asky 当前配置"),
                description: CoreLocalization.text("Asky 快捷键、指令词、数据源与通用设置快照（不含密钥）"),
                mimeType: "application/json",
                source: .askySettings
            ))
        }
        if await tools.isSourceAllowed(.notepad, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://notepad",
                name: CoreLocalization.text("Asky 记事本目录"),
                description: CoreLocalization.text("Asky 内置记事本的所有笔记索引"),
                mimeType: "application/json",
                source: .notepad
            ))
            for note in NotepadStore(store).notes().prefix(30) {
                let title = note.derivedTitle?.isEmpty == false ? note.derivedTitle! : note.id
                out.append(MCPResourceDescriptor(
                    uri: "asky://notepad/\(note.id)",
                    name: title,
                    description: CoreLocalization.text("Asky 记事本 Markdown 笔记"),
                    mimeType: "text/markdown",
                    source: .notepad
                ))
            }
        }
        if await tools.isSourceAllowed(.snippets, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://snippets",
                name: CoreLocalization.text("Asky 文本片段"),
                description: CoreLocalization.text("所有已保存的文本片段模板与别名"),
                mimeType: "application/json",
                source: .snippets
            ))
        }
        if await tools.isSourceAllowed(.quicklinks, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://quicklinks",
                name: CoreLocalization.text("Asky 快速链接"),
                description: CoreLocalization.text("所有已配置的快速链接模板"),
                mimeType: "application/json",
                source: .quicklinks
            ))
        }
        if await tools.isSourceAllowed(.conversations, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://conversations",
                name: CoreLocalization.text("Asky 历史对话"),
                description: CoreLocalization.text("近期保存的 Asky AI 对话列表"),
                mimeType: "application/json",
                source: .conversations
            ))
        }
        if await tools.isSourceAllowed(.memory, for: origin) {
            out.append(MCPResourceDescriptor(
                uri: "asky://memory/index",
                name: CoreLocalization.text("memory.resourceName"),
                description: CoreLocalization.text("memory.resourceDescription"),
                mimeType: "text/markdown",
                source: .memory
            ))
        }
        return out
    }

    public func readResource(credential: String, uri: String) async -> Result<MCPResourceContent, ToolError> {
        guard let inst = authenticate(credential), inst.enabled else {
            return .failure(ToolError(.permissionDenied, CoreLocalization.text("MCP 实例未启用或已撤销")))
        }
        let origin = CallerOrigin.mcp(instanceID: inst.id)
        let iso = ISO8601DateFormatter()

        func encodeJSON(_ value: JSONValue) -> String {
            String(decoding: value.canonicalData(), as: UTF8.self)
        }

        if uri == "asky://status" {
            guard await tools.isSourceAllowed(.askySettings, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            var counts: [String: JSONValue] = [:]
            if await tools.isSourceAllowed(.notepad, for: origin) {
                counts["notepadNotes"] = .number(Double(NotepadStore(store).notes().count))
            }
            if await tools.isSourceAllowed(.snippets, for: origin) {
                counts["snippets"] = .number(Double(SnippetStore(store).all().count))
            }
            if await tools.isSourceAllowed(.conversations, for: origin) {
                counts["conversations"] = .number(Double(ConversationStore(store).list(limit: 500).count))
            }
            var obj: [String: JSONValue] = ["counts": .object(counts)]
            if case .object(let extra) = await tools.resourceSnapshot(for: origin, read: resources.runtimeStatus) {
                for (k, v) in extra { obj[k] = v }
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(.object(obj))))
        }

        if uri == "asky://settings" {
            guard await tools.isSourceAllowed(.askySettings, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            let value = await tools.resourceSnapshot(for: origin, read: resources.settingsSnapshot)
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(value)))
        }

        if uri == "asky://notepad" {
            guard await tools.isSourceAllowed(.notepad, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            let items: [JSONValue] = NotepadStore(store).notes().map { note in
                [
                    "id": .string(note.id),
                    "uri": .string("asky://notepad/\(note.id)"),
                    "title": .string(note.derivedTitle ?? ""),
                    "pinned": .bool(note.isPinned),
                    "updatedAt": .string(iso.string(from: note.updatedAt)),
                ]
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(.array(items))))
        }

        if uri.hasPrefix("asky://notepad/") {
            guard await tools.isSourceAllowed(.notepad, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            let id = String(uri.dropFirst("asky://notepad/".count))
            guard let note = NotepadStore(store).notes().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
                return .failure(ToolError(.targetNotFound, CoreLocalization.text("未找到指定的记事本笔记")))
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "text/markdown", text: note.content))
        }

        if uri == "asky://snippets" {
            guard await tools.isSourceAllowed(.snippets, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            let items: [JSONValue] = SnippetStore(store).all().map { item in
                [
                    "id": .string(item.id),
                    "name": .string(item.name),
                    "keyword": .string(item.normalizedKeyword),
                    "enabled": .bool(item.enabled),
                    "content": .string(item.content),
                ]
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(.array(items))))
        }

        if uri == "asky://quicklinks" {
            guard await tools.isSourceAllowed(.quicklinks, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(resources.quicklinks())))
        }

        if uri == "asky://conversations" {
            guard await tools.isSourceAllowed(.conversations, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            let items: [JSONValue] = ConversationStore(store).list(limit: 50).map { conv in
                [
                    "id": .string(conv.id),
                    "title": .string(conv.title),
                    "updatedAt": .string(iso.string(from: conv.updatedAt)),
                ]
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "application/json", text: encodeJSON(.array(items))))
        }

        if uri == "asky://memory/index" {
            guard await tools.isSourceAllowed(.memory, for: origin) else {
                return .failure(ToolError(.permissionDenied, CoreLocalization.text("该实例未获准访问此资源")))
            }
            return .success(MCPResourceContent(uri: uri, mimeType: "text/markdown", text: resources.memoryIndex()))
        }

        return .failure(ToolError(.targetNotFound, CoreLocalization.format("未找到资源：%@", uri)))
    }
}

/// Listens on a same-user Unix socket for bridge connections. Bounded connections and frames.
public final class MCPLinkServer: Sendable {
    public static let maxConnections = 64

    private let path: String
    private let endpoint: LinkEndpoint
    private struct State {
        var listenFD: Int32 = -1
        var source: DispatchSourceRead?
        var socketInode: ino_t?
        var connections: [Int32: Connection] = [:]
    }
    private let lifecycle = NSLock()
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "asky.mcp.link")
    private let activity = OSAllocatedUnfairLock<(inFlight: Int, last: Date)>(initialState: (0, .distantPast))

    public init(socketPath: String = MCPLink.defaultSocketPath(), gateway: MCPGateway) {
        path = socketPath
        endpoint = .external(gateway)
    }

    init(socketPath: String, session: AgentSessionEndpoint) {
        path = socketPath
        endpoint = .session(session)
    }

    deinit { stop() }

    public func start() throws {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        stopLocked()
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if path == MCPLink.defaultSocketPath() {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
        }
        if Self.hasActiveListener(at: path) {
            throw POSIXError(.EADDRINUSE)
        }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        let rc = withUnixAddress(path) { bind(fd, $0, $1) }
        guard rc == 0, chmod(path, 0o600) == 0, listen(fd, Int32(Self.maxConnections)) == 0 else {
            let e = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EADDRINUSE)
        }
        var createdStat = stat()
        let inode: ino_t? = lstat(path, &createdStat) == 0 ? createdStat.st_ino : nil
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.acceptPending(fd) }
        src.setCancelHandler { close(fd) }
        state.withLock { $0 = State(listenFD: fd, source: src, socketInode: inode) }
        src.activate()
    }

    /// Probes an existing Unix domain socket with a non-blocking `connect()` to distinguish
    /// a live listening server from a stale socket file left behind after a crash.
    static func hasActiveListener(at path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { return false }
        defer { close(probe) }
        _ = fcntl(probe, F_SETNOSIGPIPE, 1)
        let flags = fcntl(probe, F_GETFL)
        if flags >= 0 { _ = fcntl(probe, F_SETFL, flags | O_NONBLOCK) }
        let rc = withUnixAddress(path) { connect(probe, $0, $1) }
        if rc == 0 { return true }
        let err = errno
        return err == EINPROGRESS || err == EAGAIN || err == EWOULDBLOCK || err == EISCONN
    }

    /// Stops listening and removes the socket only if its inode still matches the socket we created.
    public func stop() {
        lifecycle.withLock { stopLocked() }
    }

    private func stopLocked() {
        let old = state.withLock { current in
            defer { current = State() }
            return current
        }
        guard let source = old.source else { return }
        source.cancel()
        if let expectedInode = old.socketInode {
            var currentStat = stat()
            if lstat(path, &currentStat) == 0, currentStat.st_ino == expectedInode {
                unlink(path)
            }
        }
        for connection in old.connections.values { connection.stop() }
    }

    private func acceptPending(_ listenFD: Int32) {
        while true {
            let c = accept(listenFD, nil, nil)
            guard c >= 0 else { return }
            _ = fcntl(c, F_SETNOSIGPIPE, 1)
            guard Self.peerIsCurrentUser(c), fcntl(c, F_SETFL, fcntl(c, F_GETFL) | O_NONBLOCK) == 0 else {
                close(c)
                continue
            }
            let connection = makeConnection(c)
            let admitted = state.withLock { s -> Bool in
                guard s.listenFD == listenFD else { return false }
                if s.connections.count >= Self.maxConnections {
                    let idle = s.connections.values.compactMap { connection in
                        connection.idleSince.map { (connection, $0) }
                    }.sorted { $0.1 < $1.1 }
                    // A read may have started since the snapshot. Claim only an unchanged idle slot.
                    guard let victim = idle.first(where: { $0.0.evict(ifIdleSince: $0.1) }) else { return false }
                    s.connections[victim.0.fd] = nil
                }
                s.connections[c] = connection
                connection.start()
                return true
            }
            if !admitted { close(c) }
        }
    }

    /// True while a bridge request is being handled or one finished within `window`.
    /// Open but idle connections do not count: bridges reconnect after the app restarts.
    public func isBusy(within window: TimeInterval) -> Bool {
        activity.withLock { $0.inFlight > 0 || Date().timeIntervalSince($0.last) < window }
    }

    static func peerIsCurrentUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    private func makeConnection(_ fd: Int32) -> Connection {
        Connection(fd: fd, endpoint: endpoint, onActivity: { [weak self] began in
            self?.activity.withLock {
                $0.inFlight += began ? 1 : -1
                $0.last = Date()
            }
        }) { [weak self] in
            self?.state.withLock { $0.connections[fd] = nil }
        }
    }
}

private enum LinkEndpoint: Sendable {
    case external(MCPGateway)
    case session(AgentSessionEndpoint)
}

/// One bridge connection: frames handled strictly in order on an async loop.
private final class Connection: @unchecked Sendable {
    let fd: Int32
    let endpoint: LinkEndpoint
    let onActivity: @Sendable (Bool) -> Void
    let onClose: @Sendable () -> Void
    private let writer = DispatchQueue(label: "asky.mcp.connection.write")
    private var credential: String?
    private struct State {
        var source: DispatchSourceRead?
        var work: Task<Void, Never>?
        var authenticated = false
        var inFlight = false
        var lastActive = DispatchTime.now()
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(fd: Int32, endpoint: LinkEndpoint, onActivity: @escaping @Sendable (Bool) -> Void,
         onClose: @escaping @Sendable () -> Void) {
        self.fd = fd
        self.endpoint = endpoint
        self.onActivity = onActivity
        self.onClose = onClose
    }

    var idleSince: DispatchTime? {
        state.withLock { $0.source != nil && $0.authenticated && !$0.inFlight ? $0.lastActive : nil }
    }

    func evict(ifIdleSince timestamp: DispatchTime) -> Bool {
        state.withLock { current in
            guard current.source != nil, current.authenticated, !current.inFlight,
                  current.lastActive == timestamp else { return false }
            stop(&current)
            return true
        }
    }

    func stop() { state.withLock { stop(&$0) } }

    private func stop(_ current: inout State) {
        guard let source = current.source else { return }
        current.source = nil
        current.work?.cancel()
        // The suspended source keeps the descriptor alive until the writer returns.
        shutdown(fd, SHUT_RDWR)
        source.cancel()
    }

    func start() {
        let queue = DispatchQueue(label: "asky.mcp.connection")
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        queue.asyncAfter(deadline: .now() + .seconds(5)) { [weak self] in
            guard let self else { return }
            state.withLock { current in
                if !current.authenticated { stop(&current) }
            }
        }
        let framer = ConnectionFramer()
        state.withLock { $0.source = source }
        source.setCancelHandler { [fd, onClose] in onClose(); close(fd) }
        source.setEventHandler { [self] in
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            let n = Darwin.read(fd, &bytes, bytes.count)
            if n < 0, errno == EINTR || errno == EAGAIN { return }
            guard n > 0 else { stop(); return }
            var oversized = false
            let lines = framer.value.push(Data(bytes[..<n])) { oversized = true }
            guard !oversized else { stop(); return }
            guard !lines.isEmpty else { return }
            // Pause reads while the batch is handled. The socket supplies backpressure.
            state.withLock { current in
                guard current.source != nil else { return }
                current.inFlight = true
                source.suspend()
                current.work = Task { [self] in
                    defer {
                        state.withLock {
                            $0.work = nil
                            $0.inFlight = false
                            $0.lastActive = .now()
                        }
                        source.resume()
                    }
                    for line in lines {
                        guard !Task.isCancelled else { return }
                        onActivity(true)
                        let keep = await handle(line)
                        onActivity(false)
                        if !keep { stop(); return }
                    }
                }
            }
        }
        source.activate()
    }

    // Confined to the serial read-source queue.
    private final class ConnectionFramer: @unchecked Sendable { var value = LineFramer() }

    /// Returns false to drop the connection.
    private func handle(_ line: Data) async -> Bool {
        guard let frame = try? JSONDecoder().decode(MCPLink.ClientFrame.self, from: line) else { return false }
        switch endpoint {
        case .session(let session):
            switch frame {
            case .hello(let version, let token):
                guard version == MCPLink.version, session.claim(token) else {
                    return await reply(.denied(message: CoreLocalization.text("凭据无效或实例未启用"))) && false
                }
                state.withLock { $0.authenticated = true }
                return await reply(.welcome(instance: session.name))
            case .agent(let request):
                guard state.withLock({ $0.authenticated }) else { return false }
                return await reply(.agent(response: await session.respond(request)))
            default: return false
            }
        case .external(let gateway):
            return await handleExternal(frame, gateway)
        }
    }

    private func handleExternal(_ frame: MCPLink.ClientFrame, _ gateway: MCPGateway) async -> Bool {
        switch frame {
        case .agent: return false
        case .hello(let version, let cred):
            guard credential == nil else { return false }
            guard version == MCPLink.version else { return await reply(.denied(message: CoreLocalization.text("协议版本不匹配"))) && false }
            guard let inst = gateway.authenticate(cred), inst.enabled else {
                return await reply(.denied(message: CoreLocalization.text("凭据无效或实例未启用"))) && false
            }
            credential = cred
            state.withLock { $0.authenticated = true }
            return await reply(.welcome(instance: inst.name))
        case .listTools(let id):
            guard let cred = credential else { return false }
            guard let tools = await gateway.listTools(credential: cred) else {
                return await reply(.denied(message: CoreLocalization.text("MCP 实例未启用或已撤销"))) && false
            }
            return await reply(.tools(id: id, tools: tools))
        case .call(let id, let tool, let args):
            guard let cred = credential else { return false }
            return await reply(.result(id: id, result: await gateway.call(credential: cred, tool: tool, arguments: args)))
        case .listResources(let id):
            guard let cred = credential else { return false }
            guard let items = await gateway.listResources(credential: cred) else {
                return await reply(.denied(message: CoreLocalization.text("MCP 实例未启用或已撤销"))) && false
            }
            return await reply(.resources(id: id, resources: items))
        case .readResource(let id, let uri):
            guard let cred = credential else { return false }
            switch await gateway.readResource(credential: cred, uri: uri) {
            case .success(let content):
                return await reply(.resourceContent(id: id, content: content))
            case .failure(let error):
                if error.code == .permissionDenied, gateway.authenticate(cred)?.enabled != true {
                    return await reply(.denied(message: error.message)) && false
                }
                return await reply(.failure(id: id, message: error.message))
            }
        }
    }

    private func reply(_ f: MCPLink.ServerFrame) async -> Bool {
        guard let d = try? MCPLink.encode(f) else { return false }
        if d.count - 1 > MCPLink.maxFrameBytes {
            let id: Int
            switch f {
            case .result(let request, _), .tools(let request, _), .resources(let request, _), .resourceContent(let request, _): id = request
            default: return false
            }
            return await reply(.failure(id: id, message: CoreLocalization.text("模型响应超过大小上限")))
        }
        return await withCheckedContinuation { continuation in
            writer.async { [fd] in continuation.resume(returning: writeAll(fd, d)) }
        }
    }
}
