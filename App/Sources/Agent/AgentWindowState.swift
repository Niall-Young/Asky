import AppKit
import Contracts
import LocalStore
import ToolService

/// Presentation inputs for the window. A gallery pane owns its own editor and
/// local mutations. Only the application supplies a runtime for external actions.
@MainActor protocol AgentWindowState: AnyObject, Sendable {
    var runtime: AgentModel? { get }
    var items: [ChatItem] { get }
    var isRunning: Bool { get }
    var isGenerating: Bool { get }
    var approvalRequests: [ConfirmationRequest] { get }
    func resolveConfirmation(_ id: String, decision: ConfirmationDecision)
    var waitingTurn: AgentWaitingTurn? { get }
    var modelCatalog: ModelProfileCatalog { get }
    var reasoningEffort: ReasoningEffort? { get set }
    var effortFeedback: EffortFeedback { get }
    var canSwitchModel: Bool { get }
    func modelChoices(in catalog: ModelProfileCatalog) -> [ModelProfile]
    func switchModel(to id: String, name: String?) async

    var composerCapabilityEditor: ComposerCapabilityEditor { get }
    var draft: String { get set }
    var composerResetRevision: Int { get }
    var quoteFocusRevision: Int { get set }
    var quotes: [MessageQuote] { get set }
    var pastedTexts: [MessagePastedText] { get set }
    var attachments: [AttachmentRef] { get }
    var attachmentThumbnails: [String: Data] { get }
    var filePreview: GeneratedFilePreviewContent? { get }
    var attachmentHover: ComposerAttachmentHover { get }
    var pendingTextInsertions: [ComposerPlainTextInsertion] { get set }
    var capabilityTags: [MessageCapabilityTag] { get set }
    func removeAttachment(_ attachment: AttachmentRef)
    func send()
    func stop(taskID: String?)

    func formAnswers(_ messageID: String) -> [String: [String]]
    func setFormAnswers(_ values: [String: [String]], for messageID: String)
    func formIsActive(_ messageID: String) -> Bool
    @discardableResult func submitForm(_ messageID: String) -> Bool
    func setUserReaction(_ emoji: String?, for messageID: String)
    func toggleUserReaction(_ emoji: String, for messageID: String)
    func setCardReaction(_ emoji: String?, for messageID: String, cardID: String)
    func toggleCardReaction(_ emoji: String, for messageID: String, cardID: String)
}

struct AgentWaitingTurn: Equatable {
    let taskID: String
    let startedAt: Date
    let state: AgentTaskState
    let longWaitStatus: AgentLongWaitNarration.Status?
}

extension AgentModel {
    var runtime: AgentModel? { self }
    var filePreview: GeneratedFilePreviewContent? { nil }
    var approvalRequests: [ConfirmationRequest] { pendingAgentConfirmations.map(\.request) }
    var waitingTurn: AgentWaitingTurn? {
        waitingLane.map { .init(taskID: $0.taskID, startedAt: $0.startedAt, state: $0.state, longWaitStatus: $0.longWaitStatus) }
    }
}

extension AgentWindowState {
    func addQuote(
        _ text: String,
        sourceMessageID: String,
        sourceCardID: String? = nil,
        contextDetail: String? = nil,
        kind: MessageQuote.Kind = .selection
    ) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let trimmedDetail = contextDetail?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDetail = (trimmedDetail?.isEmpty == false) ? trimmedDetail : nil
        if kind == .reply {
            quotes.removeAll { $0.kind == .reply }
            let quote = MessageQuote(
                sourceMessageID: sourceMessageID,
                text: text,
                kind: .reply,
                sourceCardID: sourceCardID,
                contextDetail: normalizedDetail
            )
            quotes.insert(quote, at: 0)
        } else if !quotes.contains(where: {
            $0.sourceMessageID == sourceMessageID
                && $0.sourceCardID == sourceCardID
                && $0.text == text
                && $0.kind == kind
        }) {
            let quote = MessageQuote(
                sourceMessageID: sourceMessageID,
                text: text,
                kind: kind,
                sourceCardID: sourceCardID,
                contextDetail: normalizedDetail
            )
            quotes.append(quote)
        }
        quoteFocusRevision += 1
    }

    func removeQuote(_ id: String) {
        quotes.removeAll { $0.id == id }
    }

    func quoteBannerTitle(for quote: MessageQuote, index: Int) -> String {
        if let displayName = quote.lineQuoteDisplayName {
            if let lineLabel = quote.lineRangeLabel {
                return L10n.format("%@：%@", displayName, lineLabel)
            }
            return displayName
        }
        if quote.kind == .reply {
            if let source = items.first(where: { $0.id == quote.sourceMessageID }) {
                return source.kind == .user
                    ? NSLocalizedString("正在回复自己", comment: "")
                    : NSLocalizedString("正在回复 Asky", comment: "")
            }
            return NSLocalizedString("正在回复", comment: "")
        }
        let selectionCount = quotes.filter { $0.kind == .selection && !$0.isFileLineQuote }.count
        if selectionCount > 1 {
            let selectionIndex = quotes.prefix(index + 1).filter { $0.kind == .selection && !$0.isFileLineQuote }.count
            return String(format: NSLocalizedString("引用内容 %d", comment: ""), selectionIndex)
        }
        return NSLocalizedString("引用内容", comment: "")
    }

    @discardableResult
    func collapsePastedTextIfNeeded(_ text: String) -> Bool {
        guard AgentModel.shouldCollapsePastedText(text) else { return false }
        let snippet = MessagePastedText(text: text.limitedPaste(maxBytes: 2 * 1024 * 1024))
        pastedTexts.append(snippet)
        quoteFocusRevision += 1
        return true
    }

    func removePastedText(_ id: String) {
        pastedTexts.removeAll { $0.id == id }
    }

    static func canExpandPastedText(_ snippet: MessagePastedText) -> Bool {
        snippet.text.utf8.count <= 64 * 1024
    }

    func expandPastedTextToDraft(_ snippet: MessagePastedText) {
        guard AgentModel.canExpandPastedText(snippet) else { return }
        pastedTexts.removeAll { $0.id == snippet.id }
        pendingTextInsertions.append(ComposerPlainTextInsertion(text: snippet.text))
        quoteFocusRevision += 1
    }

    func insertCapabilityMention() {
        pendingTextInsertions.append(ComposerPlainTextInsertion(text: "@"))
        quoteFocusRevision += 1
    }

    func consumeTextInsertions(_ ids: [UUID]) {
        let set = Set(ids)
        pendingTextInsertions.removeAll { set.contains($0.id) }
    }

    func syncDraftText(_ text: String) {
        draft = text
    }

    var isComposerEmpty: Bool {
        draft.isEmpty && attachments.isEmpty && quotes.isEmpty && pastedTexts.isEmpty && capabilityTags.isEmpty
    }

    var composerPrimaryAction: AgentModel.ComposerPrimaryAction {
        if isRunning && !canSend { return .stop }
        return .send(enabled: canSend)
    }

    var canSend: Bool {
        !isCleaningHistory && (
            !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !attachments.isEmpty
                || !quotes.isEmpty
                || !pastedTexts.isEmpty
        )
    }

    var runtime: AgentModel? { nil }
    var shortcutPreferences: SettingsPreferences { runtime?.shortcutPreferences ?? AgentWindowDefaults.shortcuts }
    var brandColor: BrandColor { runtime?.brandColor ?? .purple }
    var isCleaningHistory: Bool { runtime?.isCleaningHistory ?? false }
    var queuedFollowUps: [QueuedFollowUpItem] { runtime?.queuedFollowUps ?? [] }
    var hasOlder: Bool { runtime?.hasOlder ?? false }
    var hasNewer: Bool { runtime?.hasNewer ?? false }
    var conversationID: String? { runtime?.conversationID }
    var replyNavigation: AgentModel.ReplyNavigation? { runtime?.replyNavigation }
}

@MainActor private enum AgentWindowDefaults {
    static let shortcuts = SettingsPreferences()
}
