import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

struct OnboardingAIStage: View {
    let phase: OnboardingConversation.Phase
    let playing: Bool
    // Lazy ownership avoids constructing a new catalog and editor for each character.
    @StateObject private var conversation = OnboardingConversation()

    var body: some View {
        // The lower 140 pt lie outside the viewport. Lift the composer clear of
        // the fade while drafting and let it recede as the transcript arrives.
        AgentView(model: conversation, composerBottomInset: conversation.items.isEmpty ? 252 : 0)
            .onChange(of: phase, initial: true) { _, value in
                withAnimation(playing ? OnboardingFrame.chat(value).animation : nil) {
                    conversation.display(value)
                }
            }
    }
}

/// Presentation-only state for the production chat window. No AgentModel,
/// network, credentials, history, file access or action handlers.
@MainActor @Observable
final class OnboardingConversation: AgentWindowState, ObservableObject {
    enum Phase: Equatable {
        case empty, draft(String), sent, schedule, reply(String), complete
    }

    static let question = L10n.text("看看周五的日程，帮我安排评审前的准备工作", table: .onboarding)
    let prompt = ChatItem(id: "prompt", kind: .user, text: OnboardingConversation.question)
    let schedule = ChatItem(id: "schedule", kind: .tool(.completed), text: "",
        toolName: "calendar_search_events",
        resultCard: ToolResultCard(id: "friday", kind: .calendarSchedule, source: .calendar,
            categoryTitle: L10n.text("周五日程", table: .onboarding), headline: "",
            rows: [
                .init(id: "sync", title: L10n.text("设计同步会", table: .onboarding), trailing: "10:00–10:30"),
                .init(id: "review", title: L10n.text("产品原型评审", table: .onboarding), trailing: "14:00–15:00")
            ]))
    private static let paragraphs = [
        L10n.text("两场会议间隔 3 小时 30 分钟，建议这样安排", table: .onboarding),
        L10n.text("整理同步会反馈，更新原型并发给参会人", table: .onboarding),
        L10n.text("检查演示链接和访问权限，预演关键流程", table: .onboarding)
    ]
    private static let markers = ["", "\n\n• **10:30**  ", "\n\n• **13:30**  "]
    var items: [ChatItem] = []
    var isRunning: Bool { isGenerating }
    var isGenerating: Bool { waitingTurn != nil || items.last?.isStreaming == true }
    let approvalRequests: [ConfirmationRequest] = []
    var waitingTurn: AgentWaitingTurn?
    let modelCatalog = ModelProfileCatalog()
    var reasoningEffort: ReasoningEffort?
    let effortFeedback = EffortFeedback()
    let canSwitchModel = false
    let composerCapabilityEditor = ComposerCapabilityEditor()
    let attachmentHover = ComposerAttachmentHover()
    var draft = ""
    var composerResetRevision = 0
    var quoteFocusRevision = 0
    var quotes: [MessageQuote] = []
    var pastedTexts: [MessagePastedText] = []
    let attachments: [AttachmentRef] = []
    let attachmentThumbnails: [String: Data] = [:]
    let filePreview: GeneratedFilePreviewContent? = nil
    var pendingTextInsertions: [ComposerPlainTextInsertion] = []
    var capabilityTags: [MessageCapabilityTag] = []

    static func script() -> [OnboardingCue] {
        var cues = [OnboardingCue(.chat(.empty), 810)]
        let cadence = [116, 88, 145, 94, 125, 102]
        var draft = ""
        for (i, letter) in question.enumerated() {
            draft.append(letter)
            let beat = cadence[i % cadence.count]
            let pause = letter.isPunctuation ? 260 : (letter.isASCII ? beat / 2 : beat)
            cues.append(OnboardingCue(.chat(.draft(draft)), draft == question ? 720 : pause))
        }
        cues.append(OnboardingCue(.chat(.sent), 1260))
        cues.append(OnboardingCue(.chat(.schedule), 970))
        // Insert Markdown markers atomically, with a short pause between paragraphs.
        var text = ""
        for (marker, paragraph) in zip(markers, paragraphs) {
            text += marker
            for (i, letter) in paragraph.enumerated() {
                text.append(letter)
                let pause = letter.isPunctuation ? 145 : (letter.isASCII ? 34 : 54)
                cues.append(OnboardingCue(.chat(.reply(text)), i + 1 == paragraph.count ? 320 : pause))
            }
        }
        cues.append(OnboardingCue(.chat(.complete), 4400))
        return cues
    }

    func display(_ phase: Phase) {
        if case .draft(let value) = phase {
            // The AppKit editor consumes insertions, not a SwiftUI text binding.
            if !value.hasPrefix(draft) {
                pendingTextInsertions = []
                composerResetRevision += 1
                draft = ""
            }
            pendingTextInsertions.append(.init(text: String(value.dropFirst(draft.count))))
        } else if !draft.isEmpty || !pendingTextInsertions.isEmpty {
            pendingTextInsertions = []
            composerResetRevision += 1
            draft = ""
        }
        waitingTurn = nil
        switch phase {
        case .empty:
            items = []
        case .draft(let value):
            draft = value
            items = []
        case .sent:
            items = [prompt]
            // Reuse the transcript group so the native thinking-to-card transition runs.
            waitingTurn = AgentWaitingTurn(taskID: schedule.id, startedAt: .now, state: .running, longWaitStatus: nil)
        case .schedule:
            items = [prompt, schedule]
        case .reply(let text):
            displayReply(text)
        case .complete:
            displayReply()
        }
    }

    private func displayReply(_ partial: String? = nil) {
        let text = partial ?? zip(Self.markers, Self.paragraphs).map { $0 + $1 }.joined()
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
