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

    @State private var landing = true

    var body: some View {
        AgentView(model: conversation)
            .environment(\.chatUserMessageOffset, landing && playing ? 12 : 0)
            .environment(\.chatReplyContentWidth, ChatCardTokens.standardMaxWidth - 2 * ChatCardTokens.horizontalPadding)
            .task(id: playing) {
                guard playing, landing else { return }
                // Commit the sent bubble before animating its short settling motion.
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { landing = false }
            }
            .onChange(of: phase, initial: true) { _, value in
                withAnimation(playing ? value.animation : nil) {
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
        case sent, loading, schedule, reply(String), complete

        var animation: Animation? {
            switch self {
            case .reply, .complete: nil
            case .sent: .easeInOut(duration: 0.2)
            case .loading, .schedule: .spring(response: 0.33, dampingFraction: 0.86)
            }
        }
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
    private static let answer = zip(markers, paragraphs).map { $0 + $1 }.joined()
    private let reply = ChatItem(id: "reply", kind: .assistant, text: "")
    private(set) var items: [ChatItem] = []

    init() { items = [prompt] }
    var isRunning: Bool { isGenerating }
    var isGenerating: Bool { items.last?.kind != .assistant || items.last?.isStreaming == true }
    let approvalRequests: [ConfirmationRequest] = []
    var waitingTurn: AgentWaitingTurn?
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

    static func script() -> [OnboardingCue] {
        var cues = [OnboardingCue(.chat(.sent), 190), OnboardingCue(.chat(.loading), 1080),
                    OnboardingCue(.chat(.schedule), 520)]
        var text = ""
        for (marker, paragraph) in zip(markers, paragraphs) {
            // The first chunk includes the entire bullet, bold time and first
            // characters. The production splitter protects any inline markup.
            let plan = ReplyStreamMarkdown(paragraph, streaming: false)
            let beats = min(22, plan.steps)
            var start = 0
            text += marker
            for beat in 0..<beats {
                let steps = (beat + 1) * plan.steps / beats - beat * plan.steps / beats
                let end = plan.end(from: start, advancing: steps)
                text += paragraph.dropFirst(start).prefix(end - start)
                start = end
                let hold = beat == beats - 1 ? 145 : min(55, 890 / beats)
                cues.append(OnboardingCue(.chat(.reply(text)), hold))
            }
        }
        cues.append(OnboardingCue(.chat(.complete), 2530))
        return cues
    }

    func display(_ phase: Phase) {
        switch phase {
        case .sent:
            waitingTurn = nil
            items = [prompt]
        case .loading:
            // Cardless calls stay hidden. The waiting group renders ChatTypingBubble
            // and retains its identity when the native result card replaces it.
            items = [prompt, ChatItem(id: schedule.id, kind: .tool(nil), text: "",
                                     toolName: schedule.toolName, responseID: schedule.id)]
            waitingTurn = AgentWaitingTurn(taskID: schedule.id, startedAt: .now, state: .running, longWaitStatus: nil)
        case .schedule:
            waitingTurn = nil
            items = [prompt, schedule]
        case .reply(let text):
            displayReply(text, streaming: true)
        case .complete:
            displayReply(Self.answer, streaming: false)
        }
    }

    private func displayReply(_ text: String, streaming: Bool) {
        if items.last?.id != reply.id {
            // Also support jumping straight to a fixed frame for reduced motion.
            waitingTurn = nil
            items = [prompt, schedule, reply]
        }
        let index = items.endIndex - 1
        if items[index].text != text { items[index].text = text }
        if items[index].isStreaming != streaming { items[index].isStreaming = streaming }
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
