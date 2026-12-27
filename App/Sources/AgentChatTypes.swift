import AppKit
import Contracts
import LocalStore
import Memory
import AgentHost
import UniformTypeIdentifiers
import ToolService
import Scheduler
import os


extension String {
    func limitedPaste(maxBytes: Int) -> String {
        guard utf8.count > maxBytes else { return self }
        var end = utf8.index(startIndex, offsetBy: maxBytes)
        while end.samePosition(in: unicodeScalars) == nil { end = utf8.index(before: end) }
        if let boundary = String.Index(end, within: self) { return String(self[..<boundary]) }
        // Remove the incomplete grapheme once, even for a long combining sequence.
        return String(String(decoding: utf8[..<end], as: UTF8.self).dropLast())
    }
}

struct LinkedAttachmentSource: Hashable, Sendable {
    let bundleIdentifier: String?
    let appName: String
    let windowTitle: String
    let stagedFileName: String
}

struct QueuedFollowUpItem: Identifiable, Equatable {
    let id: String
    let text: String
    let storedText: String
    let attachments: [AttachmentRef]
    let quotes: [MessageQuote]
    let pastedTexts: [MessagePastedText]
    let capabilityTags: [MessageCapabilityTag]
    let attachmentThumbnails: [String: Data]
    let linkedContexts: [String: ContextSnippet]
    let linkedSources: [String: LinkedAttachmentSource]
    let enqueuedAt: Date
    var correctedRequest: AgentRequest?
}

extension MessageQuote {
    private struct LineQuotePayload: Codable, Equatable {
        let filePath: String?
        let displayName: String
        let startLine: Int
        let endLine: Int
    }

    private static let lineQuoteCardPrefix = "line-quote:"

    static func lineQuote(from request: AskyLineQuoteRequest) -> MessageQuote {
        let trimmedText = request.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = LineQuotePayload(
            filePath: request.filePath,
            displayName: request.displayName,
            startLine: request.startLine,
            endLine: max(request.startLine, request.endLine)
        )
        let encodedCardID: String?
        if let data = try? JSONEncoder().encode(payload) {
            encodedCardID = Self.lineQuoteCardPrefix + data.base64EncodedString()
        } else {
            encodedCardID = nil
        }
        var detailLines: [String] = ["来源：\(request.displayReference)"]
        if let filePath = request.filePath, !filePath.isEmpty {
            detailLines.append("路径：\(filePath)")
        }
        return MessageQuote(
            sourceMessageID: "line-quote:\(request.source.rawValue)",
            text: trimmedText,
            kind: .selection,
            sourceCardID: encodedCardID,
            contextDetail: detailLines.joined(separator: "\n")
        )
    }

    private var decodedLineQuotePayload: LineQuotePayload? {
        guard let cardID = sourceCardID,
              cardID.hasPrefix(Self.lineQuoteCardPrefix) else { return nil }
        let encoded = String(cardID.dropFirst(Self.lineQuoteCardPrefix.count))
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return try? JSONDecoder().decode(LineQuotePayload.self, from: data)
    }

    var filePath: String? { decodedLineQuotePayload?.filePath }

    var lineRange: ClosedRange<Int>? {
        guard let payload = decodedLineQuotePayload else { return nil }
        return payload.startLine...max(payload.startLine, payload.endLine)
    }

    var lineQuoteDisplayName: String? {
        guard let payload = decodedLineQuotePayload else { return nil }
        if !payload.displayName.isEmpty { return payload.displayName }
        return payload.filePath.map { URL(filePath: $0).lastPathComponent }
    }

    var lineRangeLabel: String? {
        guard let range = lineRange else { return nil }
        return range.lowerBound == range.upperBound
            ? "L\(range.lowerBound)"
            : "L\(range.lowerBound)-L\(range.upperBound)"
    }

    var isFileLineQuote: Bool { decodedLineQuotePayload != nil }
}

struct ChatItem: Identifiable, Hashable {
    enum Kind: Hashable { case user, assistant, tool(ExecutionStatus?), toolNarration, notice, error }
    let id: String
    var kind: Kind
    var text: String
    var isStreaming = false
    var needsPermissionSettings = false
    var toolName: String? = nil
    var toolError: String? = nil
    var diffBefore: String? = nil
    var diffAfter: String? = nil
    var workSeconds: Int? = nil
    var createdAt: Date? = nil
    var completedAt: Date? = nil
    var responseID: String? = nil
    var attachments: [AttachmentRef] = []
    var conversationID: String? = nil
    var submittedFormValues: [String: [String]]? = nil
    var quotes: [MessageQuote] = []
    var pastedTexts: [MessagePastedText] = []
    var segments: [MessageSegment]? = nil
    var agentReaction: String? = nil
    var userReaction: String? = nil
    var cardReactions: [String: String] = [:]
    var resultCard: ToolResultCard? = nil
    var generatedFiles: [GeneratedFileCard] = []
    var capabilityTags: [MessageCapabilityTag] = []

    var toolDiffContent: ToolResultDiffContent? {
        guard let diffBefore, let diffAfter, diffBefore != diffAfter else { return nil }
        return ToolResultDiffContent(before: diffBefore, after: diffAfter)
    }

    mutating func applyToolResult(_ result: ExecutionResult, request: ActionRequest?) {
        let tool = request?.tool ?? toolName ?? ""
        kind = .tool(result.status)
        text = text.replacingOccurrences(of: "…", with: "")
        needsPermissionSettings = result.error?.code == .permissionDenied || result.error?.code == .sourceDisabled
        toolError = result.error?.message
        let before = result.readback?["before"]?.stringValue ?? result.output?["before"]?.stringValue
        let after = result.readback?["after"]?.stringValue ?? result.output?["after"]?.stringValue
        if let before, let after, before != after {
            diffBefore = before
            diffAfter = after
        }
        resultCard = ToolResultCard.from(tool: tool, arguments: request?.arguments, result: result,
                                         intent: request?.intent ?? .aiSuggested)
        generatedFiles = GeneratedFileCard.from(tool: tool, result: result)
        let managedAttachments = generatedFiles.filter(\.managed).map(\.attachmentRef)
        if !managedAttachments.isEmpty { attachments = managedAttachments }
    }

    var canAnswerForm: Bool {
        kind == .assistant && conversationID != nil && submittedFormValues == nil
    }

    var isLiveCalendarResult: Bool {
        kind == .tool(.completed) && resultCard?.kind == .calendarEvent
            && (toolName == "calendar_create_event" || toolName == "calendar_update_event")
    }

    var isToolCard: Bool {
        if case .tool = kind {
            return resultCard != nil || !generatedFiles.isEmpty
        }
        return false
    }

    var isReplyRevealable: Bool {
        switch kind {
        case .user, .assistant, .toolNarration: true
        case .tool: resultCard != nil || !generatedFiles.isEmpty
        case .notice, .error: false
        }
    }

    func reaction(forCard cardID: String) -> String? {
        cardReactions[cardID]
    }

    var storedRole: String {
        switch kind {
        case .user: "user"
        case .assistant: "assistant"
        case .tool: "tool"
        case .toolNarration: "tool_narration"
        case .notice: "notice"
        case .error: "error"
        }
    }

    var copyableText: String {
        if kind == .assistant || kind == .toolNarration { return AgentReplyProtocol.visible(text) }
        let plain = MessagePresentation.copyableText(
            fallback: text, segments: segments,
            quotes: quotes, attachments: attachments,
            pastedTexts: pastedTexts
        )
        return SentCapabilityText.inserting(capabilityTags, into: plain) { "@" + $0.badgeText }
    }

    var presentation: MessagePresentation {
        let status: ExecutionStatus?
        if case .tool(let value) = kind { status = value } else { status = nil }
        return MessagePresentation(responseID: responseID, toolName: toolName, toolStatus: status,
            toolError: toolError, needsPermissionSettings: needsPermissionSettings,
            workSeconds: workSeconds, completedAt: completedAt, submittedFormValues: submittedFormValues,
            quotes: quotes.isEmpty ? nil : quotes,
            pastedTexts: pastedTexts.isEmpty ? nil : pastedTexts,
            segments: segments,
            agentReaction: agentReaction,
            userReaction: userReaction,
            cardReactions: cardReactions.isEmpty ? nil : cardReactions,
            resultCard: resultCard,
            generatedFiles: generatedFiles.isEmpty ? nil : generatedFiles,
            capabilityTags: capabilityTags.isEmpty ? nil : capabilityTags)
    }

    var pluginID: String? {
        guard let name = toolName, name.hasPrefix("plugin_"),
              let end = name.range(of: "__") else { return nil }
        return String(name[name.index(name.startIndex, offsetBy: 7)..<end.lowerBound])
    }

    var toolSymbol: String {
        let name = toolName ?? ""
        switch name {
        case let n where n.hasPrefix("calendar_"): return "calendar"
        case let n where n.hasPrefix("reminders_"): return "checklist"
        case let n where n.hasPrefix("notes_"): return "note.text"
        case let n where n.hasPrefix("contacts_"): return "person.crop.circle"
        case let n where n.hasPrefix("messages_"): return "message"
        case let n where n.hasPrefix("chrome_"): return "globe"
        case let n where n.hasPrefix("shortcuts_"): return "square.stack.3d.up"
        case let n where n.hasPrefix("snippets_"): return "doc.text"
        case let n where n.hasPrefix("clipboard_"): return "doc.on.clipboard"
        case let n where n.hasPrefix("quicklinks_"): return "link"
        case let n where n.hasPrefix("window_"): return "layout_4_line"
        case let n where n.hasPrefix("system_actions_"): return "bolt"
        case let n where n.hasPrefix("calculator_"): return "equal.square"
        case "asky_inspect_settings": return "gearshape"
        case let n where n.hasPrefix("plugin_"): return "tool"
        case "web_search": return "magnifyingglass"
        case FileCreateTool.toolName: return "text.document"
        case "memory_read", "memory_search", "memory_save", "memory_correct", "memory_forget": return "brain"
        default: return "gearshape"
        }
    }
}
