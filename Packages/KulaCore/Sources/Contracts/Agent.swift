import Foundation

public enum CapabilityStatus: String, Sendable, Codable {
    case unknown, available, unavailable
}

public struct ModelCapabilities: Sendable, Hashable, Codable {
    public var text: CapabilityStatus
    public var image: CapabilityStatus
    public var tools: CapabilityStatus
    public var checkedAt: Date?
    public init(text: CapabilityStatus = .unknown, image: CapabilityStatus = .unknown,
                tools: CapabilityStatus = .unknown, checkedAt: Date? = nil) {
        self.text = text
        self.image = image
        self.tools = tools
        self.checkedAt = checkedAt
    }
}

/// User-selectable reasoning/thinking depth for models that support tuning it.
public enum ReasoningEffort: String, Sendable, Hashable, Codable, CaseIterable {
    case off
    case on
    case low
    case medium
    case high
    case xhigh
    case max
}

public enum LocalAIError: LocalizedError, Equatable {
    case missing, signedOut, unavailable, disconnected, timeout, tooLarge, permissionDenied

    public var errorDescription: String? {
        switch self {
        case .timeout: CoreLocalization.text("连接或等待 AI 响应超时，请检查网络状况后重试")
        case .tooLarge: CoreLocalization.text("AI 返回的内容过大，超出了单次处理上限，请缩小问题范围后重试")
        case .missing: CoreLocalization.text("未找到本机 AI，请检查安装后重新连接")
        case .permissionDenied: CoreLocalization.text("本机 AI 拒绝了该操作，请检查命令行工具的权限设置")
        case .signedOut: CoreLocalization.text("请先在命令行工具中登录，然后重新连接")
        case .unavailable: CoreLocalization.text("无法连接本机 AI，请检查版本和配置")
        case .disconnected: CoreLocalization.text("本机 AI 已断开，请重新连接")
        }
    }
}

public enum LocalAIProvider: String, CaseIterable, Codable, Sendable {
    case codex, claude, cursor, opencode, antigravity

    public var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .cursor: "Cursor"
        case .opencode: "OpenCode"
        case .antigravity: "Antigravity"
        }
    }
}

/// The API key itself never lives here — only a Keychain account reference.
public struct ModelConfiguration: Sendable, Hashable, Codable {
    public var baseURL: URL
    public var modelName: String
    public var credentialRef: String
    public var capabilities: ModelCapabilities
    public var reasoningEffort: ReasoningEffort?

    public var localProvider: LocalAIProvider?
    public var localEfforts: [ReasoningEffort]?

    private enum CodingKeys: String, CodingKey {
        case localProvider, localEfforts, baseURL, modelName, credentialRef, capabilities, reasoningEffort, reasoningEnabled
    }

    public init(baseURL: URL, modelName: String, credentialRef: String, capabilities: ModelCapabilities = .init(),
                reasoningEffort: ReasoningEffort? = nil) {
        self.baseURL = baseURL
        self.modelName = modelName
        self.credentialRef = credentialRef
        self.capabilities = capabilities
        self.reasoningEffort = reasoningEffort
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        localProvider = try container.decodeIfPresent(LocalAIProvider.self, forKey: .localProvider)
        localEfforts = try container.decodeIfPresent([ReasoningEffort].self, forKey: .localEfforts)
        baseURL = try container.decode(URL.self, forKey: .baseURL)
        modelName = try container.decode(String.self, forKey: .modelName)
        credentialRef = try container.decode(String.self, forKey: .credentialRef)
        capabilities = try container.decodeIfPresent(ModelCapabilities.self, forKey: .capabilities) ?? .init()
        if let effort = try container.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort) {
            reasoningEffort = effort
        } else if (try container.decodeIfPresent(Bool.self, forKey: .reasoningEnabled)) == true {
            reasoningEffort = .high
        } else {
            reasoningEffort = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(localProvider, forKey: .localProvider)
        try container.encodeIfPresent(localEfforts, forKey: .localEfforts)
        try container.encode(baseURL, forKey: .baseURL)
        try container.encode(modelName, forKey: .modelName)
        try container.encode(credentialRef, forKey: .credentialRef)
        try container.encode(capabilities, forKey: .capabilities)
        try container.encodeIfPresent(reasoningEffort, forKey: .reasoningEffort)
    }
}

public enum AttachmentKind: String, Sendable, Codable {
    case image, text, file
}

/// Attachments are passed by file reference; never as repeated Base64 copies through layers.
public struct AttachmentRef: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var kind: AttachmentKind
    public var path: String
    public var mimeType: String
    public var byteSize: Int
    public var temporary: Bool
    public init(id: String = UUID().uuidString, kind: AttachmentKind, path: String, mimeType: String,
                byteSize: Int, temporary: Bool) {
        self.id = id
        self.kind = kind
        self.path = path
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.temporary = temporary
    }
}

public struct AgentRequest: Sendable, Hashable, Codable {
    public var sessionID: String
    public var taskID: String
    public var text: String
    public var attachments: [AttachmentRef]
    public var context: [ContextSnippet]
    public var parallelGroupID: String?
    public init(sessionID: String, taskID: String = UUID().uuidString, text: String,
                attachments: [AttachmentRef] = [], context: [ContextSnippet] = []) {
        self.sessionID = sessionID
        self.taskID = taskID
        self.text = text
        self.attachments = attachments
        self.context = context
    }
}

/// An authorised context fragment with provenance, as assembled by the native side.
public struct ContextSnippet: Sendable, Hashable, Codable {
    public var sourceID: String
    public var text: String
    public init(sourceID: String, text: String) {
        self.sourceID = sourceID
        self.text = text
    }
}

public enum AgentTaskState: String, Sendable, Codable {
    case starting, running, compacting, awaitingInput, awaitingConfirmation, completed, cancelled, failed, pendingVerification

    public var isTerminal: Bool {
        switch self {
        case .completed, .cancelled, .failed, .pendingVerification: true
        default: false
        }
    }
}

public enum AgentEvent: Sendable, Hashable {
    case taskState(taskID: String, AgentTaskState)
    case heartbeat(taskID: String)
    case textDelta(taskID: String, String)
    case message(taskID: String, String)
    case toolCall(taskID: String, ActionRequest)
    case toolResult(taskID: String, ExecutionResult)
    case clarification(taskID: String, question: String)
    case confirmationRequired(taskID: String, ConfirmationRequest)
    case error(taskID: String?, String)
    case runtimeExited(code: Int32)
}
