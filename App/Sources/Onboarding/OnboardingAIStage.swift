import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

struct OnboardingAIStage: View {
    let playing: Bool
    @State private var conversation = OnboardingConversation()

    var body: some View {
        AgentView(model: conversation)
            .frame(height: WindowMetrics.agentInitialSize.height)
            .onboardingPreviewWindow()
            .task(id: playing) {
                guard playing else { conversation.displayReply(); return }
                do {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(3))
                        conversation.items = [conversation.prompt]
                        try await Task.sleep(for: .milliseconds(450))
                        let reply = conversation.reply
                        for end in stride(from: 1, to: reply.count, by: 2) {
                            conversation.displayReply(length: end)
                            try await Task.sleep(for: .milliseconds(85))
                        }
                        conversation.displayReply()
                    }
                } catch { return }
            }
    }
}

/// Presentation-only state for the production chat window. No AgentModel,
/// network, credentials, history, file access or action handlers.
@MainActor @Observable
private final class OnboardingConversation: AgentWindowState {
    let prompt = ChatItem(id: "prompt", kind: .user,
                          text: L10n.text("把这句话整理成待办：周五两点评审，提前发原型", table: .onboarding))
    let reply = [L10n.text("提前发送原型", table: .onboarding),
                 L10n.text("周五 14:00 参加评审", table: .onboarding)].enumerated()
        .map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    var items: [ChatItem] = []
    var isRunning: Bool { isGenerating }
    var isGenerating: Bool { items.last?.isStreaming == true }
    let approvalRequests: [ConfirmationRequest] = []
    let waitingTurn: AgentWaitingTurn? = nil
    let modelCatalog = ModelProfileCatalog()
    var reasoningEffort: ReasoningEffort?
    let effortFeedback = EffortFeedback()
    let canSwitchModel = false
    let composerCapabilityEditor = ComposerCapabilityEditor()
    let attachmentHover = ComposerAttachmentHover()
    var draft = ""
    let composerResetRevision = 0
    var quoteFocusRevision = 0
    var quotes: [MessageQuote] = []
    var pastedTexts: [MessagePastedText] = []
    let attachments: [AttachmentRef] = []
    let attachmentThumbnails: [String: Data] = [:]
    let filePreview: GeneratedFilePreviewContent? = nil
    var pendingTextInsertions: [ComposerPlainTextInsertion] = []
    var capabilityTags: [MessageCapabilityTag] = []

    init() { displayReply() }

    func displayReply(length: Int? = nil) {
        items = [prompt, ChatItem(id: "reply", kind: .assistant,
                                  text: String(reply.prefix(length ?? reply.count)), isStreaming: length != nil)]
    }

    func modelChoices(in catalog: ModelProfileCatalog) -> [ModelProfile] { [] }
    func switchModel(to id: String, name: String?) async {}
    func resolveConfirmation(_ id: String, decision: ConfirmationDecision) {}
    func removeAttachment(_ attachment: AttachmentRef) {}
    func send() {}
    func stop(taskID: String?) {}
    func formAnswers(_ messageID: String) -> [String: [String]] { [:] }
    func setFormAnswers(_ values: [String: [String]], for messageID: String) {}
    func formIsActive(_ messageID: String) -> Bool { false }
    func submitForm(_ messageID: String) -> Bool { false }
    func setUserReaction(_ emoji: String?, for messageID: String) {}
    func toggleUserReaction(_ emoji: String, for messageID: String) {}
    func setCardReaction(_ emoji: String?, for messageID: String, cardID: String) {}
    func toggleCardReaction(_ emoji: String, for messageID: String, cardID: String) {}
}
