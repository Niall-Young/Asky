#if DEBUG
import AppKit
import Contracts
import LocalStore
import ToolService

enum DSAIScene: String, CaseIterable {
    case window = "整窗", composer = "输入", messages = "消息", rich = "富文本"
    case wait = "等待", cards = "卡片", sources = "图片与附件"
}

@MainActor enum DSAIFixtures {
    static let prompt = "周五下午有空安排一小时的设计评审吗？"
    static let reply = "周五下午有两个空档，14:00 和 16:30 都能留出一小时。\n\n建议选 **14:00**，评审结束后还有时间整理反馈。"
    static let brief = """
    帮我把评审议程整理成一封邀请邮件，发给设计、产品和开发同事。时间定在本周五下午两点到三点，地点是三楼会议室，远程参会的同事可以用日历里的视频链接加入。开头先说明这次评审要确定哪些交互可以进入开发，哪些还需要补充原型。请大家提前看一下上周的访谈记录，挑一个自己最关心的问题带到会上。

    前十分钟由小林演示从输入问题到收到回复的完整流程。接下来半小时讨论输入框在窄窗口下的表现，以及引用较长的回复时，怎样让人看清上下文。

    最后留二十分钟确认分工和完成时间。请把需要提前阅读的材料放在邮件末尾，方便大家查找。不能参会的同事可以在周四下班前把意见留在设计稿里，我会在会上代为转达。
    """
    static let stream = ReplyStreamMarkdown(reply, streaming: false)
    static let rich = """
    建议把设计评审安排在 **周五下午**。

    > 请留出一小时讨论原型

    ```swift
    let slots = events.filter { $0.isFree }
    let next = slots.first
    ```

    | 事项 | 开始时间 | 时长 |
    | --- | --- | --- |
    | 设计评审 | 14:00 | 60 min |
    | 整理反馈 | 15:15 | 30 min |
    """
    static let form = """
    请确认会议名称
    <asky-form>
    {"title":"会议安排"}
    {"id":"title","type":"text","label":"会议名称","required":true}
    </asky-form>
    """
    static let excerpt = "设计评审\n\n确认原型范围和评审议程，整理反馈与后续安排"
    static let photo = NSImage(named: "ShareCardBackdropLight")?.tiffRepresentation
    static let image = AttachmentRef(id: "sky", kind: .image, path: "天空.tiff", mimeType: "image/tiff",
                                     byteSize: photo?.count ?? 0, temporary: false)
    static let catalog: ModelProfileCatalog = {
        let profiles = ModelProviderPreset.all.filter { $0.id == "deepseek" || $0.id == "openai" }.compactMap {
            preset -> ModelProfile? in
            guard let url = URL(string: preset.baseURL), let name = preset.models.first else { return nil }
            var configuration = ModelConfiguration(baseURL: url, modelName: name, credentialRef: "offline")
            configuration.reasoningEffort = configuration.availableEfforts.last
            return ModelProfile(id: preset.id, provider: preset.id, configuration: configuration, selectedModels: preset.models)
        }
        return .init(profiles: profiles, activeID: "deepseek")
    }()
}

/// Only data and intent handling. Keep the two AppKit editors, pending
/// insertions, hover targets and selections independent across appearances.
@MainActor @Observable
final class DSAIConversation: AgentWindowState {
    var items: [ChatItem] = []
    var approvalRequests: [ConfirmationRequest] = []
    var waitingTurn: AgentWaitingTurn?
    var isRunning: Bool { isGenerating || !approvalRequests.isEmpty }
    var isGenerating: Bool { waitingTurn != nil || items.last?.isStreaming == true }
    var modelCatalog = DSAIFixtures.catalog
    var effortFeedback = EffortFeedback()
    var canSwitchModel: Bool { !isRunning }
    let composerCapabilityEditor = ComposerCapabilityEditor()
    let attachmentHover = ComposerAttachmentHover()
    var draft = ""
    var composerResetRevision = 0
    var quoteFocusRevision = 0
    var quotes: [MessageQuote] = []
    var pastedTexts: [MessagePastedText] = []
    var attachments: [AttachmentRef] = []
    var attachmentThumbnails: [String: Data] = [:]
    var filePreview: GeneratedFilePreviewContent?
    var pendingTextInsertions: [ComposerPlainTextInsertion] = []
    var capabilityTags: [MessageCapabilityTag] = []
    var answers: [String: [String]] = ["title": ["设计评审"]]
    var onReplay: (() -> Void)?
    var onStop: (() -> Void)?

    init(_ scene: DSAIScene, alternate: Bool = false) {
        switch scene {
        case .window where !alternate: break
        case .window, .messages:
            replay(DSAIFixtures.reply, streaming: false)
            if scene == .messages {
                items[0].agentReaction = "👍"
                items[1].userReaction = "👏"
                items.append(.init(id: "follow", kind: .user, text: "那就两点吧，顺便列一下议程"))
                items.append(.init(id: "plan", kind: .assistant, text: "先看原型，再讨论两处交互细节。", responseID: "agenda"))
                items.append(.init(id: "steps", kind: .assistant, text: "1. 输入框的展开与收起\n2. 消息的引用与回复", responseID: "agenda"))
                items.append(.init(id: "brief", kind: .user, text: DSAIFixtures.brief))
            }
        case .composer:
            replay(DSAIFixtures.reply, streaming: false)
            quotes = [.init(sourceMessageID: "reply", text: DSAIFixtures.reply, kind: .reply)]
            attachments = [DSAIFixtures.image]
            attachmentThumbnails[DSAIFixtures.image.id] = DSAIFixtures.photo
            pendingTextInsertions = [.init(text: "把这张图片加到评审议程里")]
        case .rich:
            items = [.init(id: "rich", kind: .assistant, text: DSAIFixtures.rich)]
        case .wait:
            items = [.init(id: "request", kind: .user, text: "帮我整理下周的评审资料")]
            waitingTurn = .init(taskID: "waiting", startedAt: .now, state: .running, longWaitStatus: nil)
        case .cards where alternate:
            let file = GeneratedFileCard(id: "notes", fileName: "设计评审记录.rtf", path: "设计评审记录.rtf",
                                         byteSize: DSAIFixtures.excerpt.utf8.count, managed: false)
            filePreview = .richText(DSAIFixtures.excerpt)
            items = [.init(id: "file", kind: .tool(.completed), text: "", generatedFiles: [file]),
                     .init(id: "form", kind: .assistant, text: DSAIFixtures.form, conversationID: "offline")]
        case .cards:
            let result = ToolResultCard(id: "agenda", kind: .snippet, source: .snippets, categoryTitle: "已保存片段",
                                        headline: "评审议程", title: "原型演示与交互细节")
            items = [.init(id: "result", kind: .tool(.completed), text: "", resultCard: result)]
            approvalRequests = [.init(requestID: "edit", tool: "calendar_update_event", target: "日程「设计评审」",
                changes: ["地点：会议室 A → 会议室 B"], argumentsDigest: "edit", origin: .agent(sessionID: "offline"))]
        case .sources:
            attachmentThumbnails[DSAIFixtures.image.id] = DSAIFixtures.photo
            items = [.init(id: "photo", kind: .user, text: "这张图适合做封面吗？", attachments: [DSAIFixtures.image]),
                     .init(id: "response", kind: .assistant, text: "适合，标题可以放在留白处。")]
        }
    }

    func replay(_ text: String, streaming: Bool) {
        waitingTurn = nil
        approvalRequests = []
        items = [.init(id: "prompt", kind: .user, text: DSAIFixtures.prompt),
                 .init(id: "reply", kind: .assistant, text: text, isStreaming: streaming)]
    }

    var reasoningEffort: ReasoningEffort? {
        get { modelCatalog.activeProfile?.currentEffort }
        set {
            guard let index = modelCatalog.profiles.firstIndex(where: { $0.id == modelCatalog.activeID }),
                  let old = reasoningEffort, let newValue, old != newValue else { return }
            let options = modelCatalog.profiles[index].configuration.availableEfforts
            guard let from = options.firstIndex(of: old), let to = options.firstIndex(of: newValue) else { return }
            effortFeedback = .init(previous: old, direction: to > from ? 1 : -1)
            modelCatalog.profiles[index].configuration.reasoningEffort = newValue
        }
    }

    func modelChoices(in catalog: ModelProfileCatalog) -> [ModelProfile] { catalog.modelChoices(localCatalogs: [:]) }
    func switchModel(to id: String, name: String?) async {
        guard canSwitchModel else { return }
        _ = modelCatalog.select(.init(profileID: id, modelName: name), localCatalogs: [:])
    }

    func removeAttachment(_ attachment: AttachmentRef) { attachments.removeAll { $0.id == attachment.id } }
    func resolveConfirmation(_ id: String, decision: ConfirmationDecision) { approvalRequests.removeAll { $0.id == id } }
    func formAnswers(_ messageID: String) -> [String: [String]] { answers }
    func setFormAnswers(_ values: [String: [String]], for messageID: String) { answers = values }
    func formIsActive(_ messageID: String) -> Bool { items.contains { $0.id == messageID && $0.canAnswerForm } }
    func submitForm(_ messageID: String) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == messageID && $0.canAnswerForm }) else { return false }
        items[index].submittedFormValues = answers
        return true
    }
    func setUserReaction(_ emoji: String?, for messageID: String) {
        if let index = items.firstIndex(where: { $0.id == messageID }) { items[index].userReaction = emoji }
    }
    func toggleUserReaction(_ emoji: String, for messageID: String) {
        let current = items.first { $0.id == messageID }?.userReaction
        setUserReaction(current == emoji ? nil : emoji, for: messageID)
    }
    func setCardReaction(_ emoji: String?, for messageID: String, cardID: String) {
        if let index = items.firstIndex(where: { $0.id == messageID }) { items[index].cardReactions[cardID] = emoji }
    }
    func toggleCardReaction(_ emoji: String, for messageID: String, cardID: String) {
        let current = items.first { $0.id == messageID }?.cardReactions[cardID]
        setCardReaction(current == emoji ? nil : emoji, for: messageID, cardID: cardID)
    }

    func send() {
        guard canSend else { return }
        draft = ""
        composerResetRevision += 1
        quotes = []
        attachments = []
        pastedTexts = []
        onReplay?()
    }

    func stop(taskID: String?) {
        waitingTurn = nil
        onStop?()
    }
}

@MainActor @Observable
final class DSAIPreviewState {
    let scene: DSAIScene
    let alternate: Bool
    let light: DSAIConversation
    let dark: DSAIConversation
    var progress = DSAIFixtures.reply.count
    var playing = false

    init(_ scene: DSAIScene, alternate: Bool = false) {
        self.scene = scene
        self.alternate = alternate
        light = DSAIConversation(scene, alternate: alternate)
        dark = DSAIConversation(scene, alternate: alternate)
        for pane in [light, dark] {
            pane.onReplay = { [weak self] in self?.toggleReplay() }
            pane.onStop = { [weak self] in self?.finishReplay() }
        }
    }

    var streaming: Bool { progress < DSAIFixtures.reply.count }
    var reply: String { String(DSAIFixtures.reply.prefix(progress)).trimmingCharacters(in: .newlines) }

    func toggleReplay() {
        if !streaming { progress = 1; update() }
        playing.toggle()
    }
    func advance() {
        progress = DSAIFixtures.stream.end(from: progress, advancing: 1)
        update()
        if !streaming { playing = false }
    }
    func finishReplay() {
        guard streaming else { return }
        progress = DSAIFixtures.reply.count
        playing = false
        update()
    }
    private func update() {
        for pane in [light, dark] { pane.replay(reply, streaming: streaming) }
    }
}
#endif
