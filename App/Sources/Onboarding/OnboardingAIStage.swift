import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

struct OnboardingAIStage: View {
    let playing: Bool
    @State private var conversation = OnboardingConversation()
    @State private var started = false

    var body: some View {
        AgentView(model: conversation)
            // Let the native transcript follow the reply before it reaches the stage fade.
            .frame(height: 546)
            .onboardingPreviewWindow()
            .task(id: playing) {
                do {
                    // Let AppKit report window activity before settling the static preview.
                    if !playing {
                        guard !started else { return }
                        try await Task.sleep(for: .milliseconds(150))
                        conversation.displayReply()
                        return
                    }
                    started = true
                    try await Task.sleep(for: .milliseconds(640))
                    try await conversation.stream()
                } catch { return }
            }
    }
}

/// Presentation-only state for the production chat window. No AgentModel,
/// network, credentials, history, file access or action handlers.
@MainActor @Observable
final class OnboardingConversation: AgentWindowState {
    let prompt = ChatItem(id: "prompt", kind: .user,
                          text: L10n.text("看看周五的日程，帮我安排评审前的准备工作", table: .onboarding))
    let schedule = ChatItem(id: "schedule", kind: .tool(.completed), text: "",
        toolName: "calendar_search_events",
        resultCard: ToolResultCard(id: "friday", kind: .calendarSchedule, source: .calendar,
            categoryTitle: L10n.text("周五日程", table: .onboarding), headline: "",
            rows: [
                .init(id: "sync", title: L10n.text("设计同步会", table: .onboarding), trailing: "10:00–10:30"),
                .init(id: "review", title: L10n.text("产品原型评审", table: .onboarding), trailing: "14:00–15:00")
            ]))
    private let paragraphs = [
        L10n.text("两场会议间隔 3 小时 30 分钟，建议这样安排", table: .onboarding),
        L10n.text("整理同步会反馈，更新原型并发给参会人", table: .onboarding),
        L10n.text("检查演示链接和访问权限，预演关键流程", table: .onboarding)
    ]
    private let markers = ["", "\n\n• **10:30**  ", "\n\n• **13:30**  "]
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

    init() { items = [prompt, schedule] }

    func stream() async throws {
        // Keep one message ID and resume in place after the window becomes active.
        // A completed turn stays readable until the user leaves this step.
        if items.last?.kind == .assistant && !isGenerating { return }
        let sent = isGenerating ? items.last?.text.count ?? 0 : 0
        var prefix = ""
        for (marker, paragraph) in zip(markers, paragraphs) {
            prefix += marker
            if !marker.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
            for letter in paragraph {
                prefix.append(letter)
                guard prefix.count > sent else { continue }
                try Task.checkCancellation()
                displayReply(prefix)
                try await Task.sleep(for: .milliseconds(letter.isASCII ? 24 : 48))
            }
        }
        displayReply()
    }

    func displayReply(_ partial: String? = nil) {
        let text = partial ?? zip(markers, paragraphs).map { $0 + $1 }.joined()
        items = [prompt, schedule, ChatItem(id: "reply", kind: .assistant, text: text, isStreaming: partial != nil)]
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
