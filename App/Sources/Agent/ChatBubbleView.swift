import AppKit
import SwiftUI
import Contracts
import LocalStore
import Theme
import ToolService

@MainActor @Observable
private final class UserMessageHoverState {
    var bubbleHovered = false
}

@MainActor private enum ChatSideActionButtonLayout {
    static let iconSize: CGFloat = 16
    static let buttonSize: CGFloat = 28
}

private struct ChatCopyButton: View {
    let text: String
    @Binding var copyFeedbackID: UUID?

    var body: some View {
        Button {
            if MessageClipboard.copy(text) {
                copyFeedbackID = UUID()
            }
        } label: {
            Group {
                if copyFeedbackID != nil {
                    Image(mingCute: "checkmark", size: ChatSideActionButtonLayout.iconSize)
                } else {
                    Image("ChatCopy").resizable().scaledToFit()
                        .frame(width: ChatSideActionButtonLayout.iconSize, height: ChatSideActionButtonLayout.iconSize)
                }
            }
            .frame(width: ChatSideActionButtonLayout.buttonSize, height: ChatSideActionButtonLayout.buttonSize)
        }
        .buttonStyle(AgentIconButtonStyle()).foregroundStyle(ThemeColor("iconSubtlest"))
        .accessibilityLabel(copyFeedbackID != nil ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制消息", comment: ""))
        .task(id: copyFeedbackID) {
            guard let feedbackID = copyFeedbackID else { return }
            do {
                try await Task.sleep(for: .milliseconds(800))
            } catch {
                return
            }
            if copyFeedbackID == feedbackID {
                copyFeedbackID = nil
            }
        }
    }
}

private struct ChatSideIconButton<Icon: View>: View {
    let label: String
    var isActive: Bool = false
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button(action: action) {
            icon()
                .frame(width: ChatSideActionButtonLayout.buttonSize, height: ChatSideActionButtonLayout.buttonSize)
        }
        .buttonStyle(AgentIconButtonStyle())
        .foregroundStyle(isActive ? ThemeColor.kText : ThemeColor("iconSubtlest"))
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct ChatMoreButton: View {
    let isActive: Bool
    var isHiddenForOverlay: Bool = false
    let action: () -> Void

    var body: some View {
        ChatSideIconButton(label: NSLocalizedString("更多操作", comment: ""), isActive: isActive, action: action) {
            Image(mingCute: "ellipsis.vertical", size: ChatSideActionButtonLayout.iconSize)
                .rotationEffect(.degrees(90))
        }
        .opacity(isHiddenForOverlay ? 0 : 1)
        .allowsHitTesting(!isHiddenForOverlay)
    }
}

private struct TranscriptVisibleInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets(top: AgentLayout.headerHeight + 8, leading: 0, bottom: 102, trailing: 0)
}

extension EnvironmentValues {
    var transcriptVisibleInsets: EdgeInsets {
        get { self[TranscriptVisibleInsetsKey.self] }
        set { self[TranscriptVisibleInsetsKey.self] = newValue }
    }
}

private func bubbleSideActionCenterY(in proxy: GeometryProxy, barHeight: CGFloat, visibleInsets: EdgeInsets) -> CGFloat {
    let totalHeight = proxy.size.height
    guard totalHeight > barHeight else { return totalHeight / 2 }
    let edgePadding: CGFloat = 12
    let minCenter = min(totalHeight / 2, barHeight / 2 + edgePadding)
    let maxCenter = max(totalHeight / 2, totalHeight - barHeight / 2 - edgePadding)
    guard let viewport = proxy.bounds(of: .named("transcriptScroll")) else {
        return totalHeight / 2
    }
    let visibleTop = max(0, viewport.minY + visibleInsets.top)
    let visibleBottom = min(totalHeight, viewport.maxY - visibleInsets.bottom)
    guard visibleBottom > visibleTop else {
        return totalHeight / 2
    }
    let target = (visibleTop + visibleBottom) / 2
    return min(max(target, minCenter), maxCenter)
}

private struct ChatBubbleSideActionShell<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    let forceVisible: Bool
    fileprivate let hoverState: UserMessageHoverState
    @ViewBuilder let content: () -> Content

    @State private var rowHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transcriptVisibleInsets) private var visibleInsets
    @Environment(\.transcriptScrollActivity) private var scrollActivity

    private var isVisible: Bool {
        if forceVisible { return true }
        guard hoverState.bubbleHovered || rowHovering else { return false }
        return scrollActivity?.isScrolling != true
    }

    var body: some View {
        Group {
            if isVisible {
                GeometryReader { proxy in
                    HStack(spacing: 2, content: content)
                        .frame(width: width, height: height)
                        .onHover { rowHovering = $0 }
                        .position(
                            x: width / 2,
                            y: bubbleSideActionCenterY(in: proxy, barHeight: height, visibleInsets: visibleInsets)
                        )
                }
                .transition(.opacity)
            } else {
                Color.clear.allowsHitTesting(false)
            }
        }
        .frame(width: width)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isVisible)
    }
}

struct AssistantSideActionBar: View {
    nonisolated static let width: CGFloat = 86
    nonisolated static let height: CGFloat = 28

    let messageID: String
    let timestamp: Date?
    let currentReaction: String?
    let accentColor: Color
    fileprivate let hoverState: UserMessageHoverState
    let bubblePopover: ChatBubblePopoverController
    let onSelectReaction: (String) -> Void
    let onReply: () -> Void
    let onCopy: () -> Void
    var onCopyFullTurn: (() -> Void)? = nil
    let onShare: () -> Void
    @State private var emojiAnchor = ChatBubbleAnchorBox()
    @State private var moreAnchor = ChatBubbleAnchorBox()
    @FocusState private var actionFocused: Bool

    private var emojiTarget: ChatBubblePopoverTarget { .emojiPicker(messageID: messageID) }
    private var moreTarget: ChatBubblePopoverTarget { .assistantMore(messageID: messageID) }
    private var isEmojiOpen: Bool { bubblePopover.isActive(emojiTarget) }
    private var isMoreOpen: Bool { bubblePopover.isActive(moreTarget) }
    private var isMoreOverlayMounted: Bool { bubblePopover.isMorphOverlayMounted(moreTarget) }

    var body: some View {
        ChatBubbleSideActionShell(
            width: Self.width, height: Self.height,
            forceVisible: isEmojiOpen || isMoreOpen || isMoreOverlayMounted || actionFocused,
            hoverState: hoverState
        ) {
            ChatSideIconButton(label: NSLocalizedString("贴表情", comment: ""), isActive: isEmojiOpen) {
                guard let anchor = emojiAnchor.swiftUIFrameInWindow() else { return }
                bubblePopover.toggle(
                    emojiTarget,
                    anchor: anchor,
                    payload: .emojiPicker(
                        selectedEmoji: currentReaction,
                        accentColor: accentColor,
                        onSelect: onSelectReaction
                    )
                )
            } icon: {
                Image("ChatEmoji").resizable().scaledToFit()
                    .frame(width: ChatSideActionButtonLayout.iconSize, height: ChatSideActionButtonLayout.iconSize)
            }
            .background(ChatBubbleAnchorReader(box: emojiAnchor).allowsHitTesting(false))
            .focused($actionFocused)
            .accessibilityIdentifier("assistant-emoji-trigger-" + messageID)

            ChatSideIconButton(label: NSLocalizedString("回复消息", comment: ""), action: onReply) {
                Image(mingCute: "share_forward", size: ChatSideActionButtonLayout.iconSize)
            }
            .focused($actionFocused)

            ChatMoreButton(isActive: isMoreOpen, isHiddenForOverlay: isMoreOpen || isMoreOverlayMounted) {
                guard !isMoreOverlayMounted, let anchor = moreAnchor.swiftUIFrameInWindow() else { return }
                bubblePopover.toggle(
                    moreTarget,
                    anchor: anchor,
                    payload: .assistantMore(timestamp: timestamp, onCopy: onCopy, onCopyFullTurn: onCopyFullTurn, onShare: onShare)
                )
            }
            .background(ChatBubbleAnchorReader(box: moreAnchor).allowsHitTesting(false))
            .focused($actionFocused)
            .accessibilityIdentifier("assistant-more-trigger-" + messageID)
        }
    }
}

private struct AssistantInteractiveCardRow<Card: View>: View {
    let targetID: String
    let timestamp: Date?
    let currentReaction: String?
    let accentColor: Color
    let cornerRadii: RectangleCornerRadii
    let bubblePopover: ChatBubblePopoverController
    var showActions: Bool = true
    var topSpacing: CGFloat = 0
    let onSelectReaction: (String) -> Void
    let onClearReaction: () -> Void
    let onReply: () -> Void
    let onCopy: () -> Void
    let onShare: () -> Void
    @ViewBuilder let card: () -> Card

    @State private var hoverState = UserMessageHoverState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: showActions ? AgentLayout.sideActionSpacing : 0) {
            card()
                .background {
                    if showActions {
                        TranscriptPositionMarker(prefix: "transcript-reply-", id: targetID)
                    }
                }
                .overlay {
                    if showActions {
                        ReplyRevealRippleOverlay(
                            messageID: targetID,
                            cornerRadii: cornerRadii
                        )
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if showActions {
                        ChatReactionBadge(
                            emoji: currentReaction,
                            side: .trailing,
                            accentColor: accentColor,
                            accessibilityLabelFormat: NSLocalizedString("已贴表情 %@", comment: ""),
                            helpText: NSLocalizedString("移除表情", comment: ""),
                            accessibilityID: "user-reaction-badge-" + targetID,
                            onTap: onClearReaction
                        )
                    }
                }
            if showActions {
                Color.clear
                    .frame(width: AssistantSideActionBar.width, height: AssistantSideActionBar.height)
                    .layoutPriority(1)
            }
        }
        .overlay(alignment: .trailing) {
            if showActions {
                AssistantSideActionBar(
                    messageID: targetID,
                    timestamp: timestamp,
                    currentReaction: currentReaction,
                    accentColor: accentColor,
                    hoverState: hoverState,
                    bubblePopover: bubblePopover,
                    onSelectReaction: onSelectReaction,
                    onReply: onReply,
                    onCopy: onCopy,
                    onShare: onShare
                )
            }
        }
        .padding(.top, showActions ? topSpacing : 0)
        .padding(.bottom, (showActions && currentReaction != nil) ? ChatReactionBadgeLayout.verticalOverhang : 0)
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: currentReaction != nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onHover { hoverState.bubbleHovered = showActions && $0 }
    }
}

struct UserSideActionBar: View {
    nonisolated static let width: CGFloat = 58
    nonisolated static let height: CGFloat = 28

    let messageID: String
    let text: String
    let timestamp: Date?
    let canDelete: Bool
    fileprivate let hoverState: UserMessageHoverState
    let bubblePopover: ChatBubblePopoverController
    let onReply: () -> Void
    let onDelete: () -> Void
    @State private var copyFeedbackID: UUID?
    @State private var moreAnchor = ChatBubbleAnchorBox()
    @FocusState private var actionFocused: Bool

    private var moreTarget: ChatBubblePopoverTarget { .userMore(messageID: messageID) }
    private var isMoreOpen: Bool { bubblePopover.isActive(moreTarget) }
    private var isMoreOverlayMounted: Bool { bubblePopover.isMorphOverlayMounted(moreTarget) }

    var body: some View {
        ChatBubbleSideActionShell(
            width: Self.width, height: Self.height,
            forceVisible: isMoreOpen || isMoreOverlayMounted || actionFocused || copyFeedbackID != nil,
            hoverState: hoverState
        ) {
            ChatMoreButton(isActive: isMoreOpen, isHiddenForOverlay: isMoreOpen || isMoreOverlayMounted) {
                guard !isMoreOverlayMounted, let anchor = moreAnchor.swiftUIFrameInWindow() else { return }
                bubblePopover.toggle(
                    moreTarget,
                    anchor: anchor,
                    payload: .userMore(timestamp: timestamp, canDelete: canDelete, onReply: onReply, onDelete: onDelete)
                )
            }
            .background(ChatBubbleAnchorReader(box: moreAnchor).allowsHitTesting(false))
            .focused($actionFocused)
            .accessibilityIdentifier("user-more-trigger-" + messageID)

            ChatCopyButton(text: text, copyFeedbackID: $copyFeedbackID)
                .focused($actionFocused)
        }
    }
}

/// Caps the proposed width to `maxWidth` without expanding compact children to fill it.
private struct MaxWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let cappedWidth = proposal.width.map { min($0, maxWidth) } ?? maxWidth
        return subview.sizeThatFits(ProposedViewSize(width: cappedWidth, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let cappedWidth = min(bounds.width, maxWidth)
        subview.place(at: bounds.origin, anchor: .topLeading,
                      proposal: ProposedViewSize(width: cappedWidth, height: bounds.height))
    }
}

struct ChatBubble: View {
    @Environment(\.colorScheme) private var scheme
    let item: ChatItem
    let model: AgentModel
    let bubblePopover: ChatBubblePopoverController
    var grouping: ChatBubbleGrouping = .solo
    var fullTurnText: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoverState = UserMessageHoverState()
    @State private var replyUnavailable = false
    @State private var linkCardVisible = false

    private var userPlainBodyText: String {
        if let segments = item.segments, !segments.isEmpty {
            let textOnly = segments.compactMap { segment -> String? in
                if case .text(let value) = segment { return value }
                return nil
            }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            return textOnly
        }
        if !item.capabilityTags.isEmpty { return item.text }
        return item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        switch item.kind {
        case .user:
            let bodyText = userPlainBodyText
            let hasQuotes = !item.quotes.isEmpty
            let hasArtifacts = !item.attachments.isEmpty || !item.pastedTexts.isEmpty
            let showsTextBubble = !bodyText.isEmpty || !item.capabilityTags.isEmpty || (!hasQuotes && !hasArtifacts)
            let link = ChatLinkCardCandidate.firstLink(in: bodyText.isEmpty ? item.text : bodyText,
                                                       skippingCitations: false)
            let connectsLinkCard = showsTextBubble && link != nil
                && (linkCardVisible || ChatLinkCard.hasCachedContent(for: link!))
            let textGrouping = ChatBubbleGrouping(connectsAbove: grouping.connectsAbove,
                                                  connectsBelow: grouping.connectsBelow || connectsLinkCard)
            let cardGrouping = ChatBubbleGrouping(connectsAbove: showsTextBubble,
                                                  connectsBelow: grouping.connectsBelow)
            let bubbleShape = textGrouping.shape(for: .trailing)
            VStack(alignment: .trailing, spacing: 8) {
                if hasArtifacts {
                    SentAttachmentDeck(
                        attachments: item.attachments,
                        pastedTexts: item.pastedTexts
                    )
                }
                VStack(alignment: .trailing, spacing: 0) {
                    if hasQuotes {
                        SentQuoteBubbleCard(
                            quotes: item.quotes,
                            overlapsBelow: showsTextBubble,
                            canRevealReply: { sourceID in
                                !(model.isRunning && !model.items.contains { $0.id == sourceID && $0.isReplyRevealable })
                            },
                            onRevealReply: { quote in
                                replyUnavailable = !model.revealReply(quote.sourceMessageID, cardID: quote.sourceCardID)
                            }
                        )
                        .zIndex(0)
                    }
                    if showsTextBubble {
                        HStack(alignment: .center, spacing: AgentLayout.sideActionSpacing) {
                            Color.clear
                                .frame(width: UserSideActionBar.width, height: UserSideActionBar.height)
                                .layoutPriority(1)
                            MaxWidthLayout(maxWidth: AgentLayout.userBubbleMaxWidth) {
                                bubble(text: bodyText.isEmpty ? item.text : bodyText)
                                    .background {
                                        TranscriptPositionMarker(prefix: "transcript-reply-", id: item.id)
                                    }
                                    .padding(.horizontal, AgentLayout.messageHorizontalInset).padding(.vertical, AgentLayout.userMessageVerticalInset)
                                    .background {
                                        bubbleShape.fill(SolidWindowPalette.userBubbleBase(scheme))
                                            .overlay {
                                                bubbleShape.fill(model.brandColor.userBubbleTint(for: scheme))
                                            }
                                    }
                                    .overlay {
                                        ReplyRevealRippleOverlay(
                                            messageID: item.id,
                                            cornerRadii: textGrouping.cornerRadii(for: .trailing)
                                        )
                                    }
                                    .overlay(alignment: .bottomLeading) {
                                        ChatReactionBadge(
                                            emoji: item.agentReaction,
                                            side: .leading,
                                            accentColor: SolidWindowPalette.actionFill(scheme),
                                            accessibilityLabelFormat: NSLocalizedString("Asky 回应了 %@", comment: "")
                                        )
                                    }
                            }
                        }
                        .overlay(alignment: .leading) {
                            UserSideActionBar(
                                messageID: item.id,
                                text: item.copyableText,
                                timestamp: item.createdAt,
                                canDelete: !model.isRunning && !model.isCleaningHistory,
                                hoverState: hoverState,
                                bubblePopover: bubblePopover,
                                onReply: { model.addQuote(item.copyableText, sourceMessageID: item.id, kind: .reply) },
                                onDelete: { model.confirmAndDeleteUserMessage(item) }
                            )
                        }
                        .padding(.top, hasQuotes ? -12 : 0)
                        .padding(.bottom, item.agentReaction == nil ? 0 : ChatReactionBadgeLayout.verticalOverhang)
                        .zIndex(1)
                    }
                    if let link {
                        ChatLinkCard(
                            url: link,
                            tone: .user(model.brandColor),
                            grouping: cardGrouping,
                            topSpacing: AgentLayout.linkedBubbleSpacing,
                            messageID: item.id,
                            onVisibilityChange: { linkCardVisible = $0 },
                            onCopy: { model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success) },
                            onReply: { model.addQuote(ChatLinkCard.replyQuoteText(for: link), sourceMessageID: item.id, kind: .reply) }
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            // Include the leading side action bar and the gap next to the bubble in
            // hover tracking, so moving to Copy never hides it mid-gesture.
            .contentShape(.rect)
            .onHover { hoverState.bubbleHovered = $0 }
            .appDialog(NSLocalizedString("原回复已不可用", comment: ""), isPresented: $replyUnavailable,
                       message: "", buttons: [NSLocalizedString("确定", comment: "")])
        case .assistant:
            let contextActions = item.isStreaming ? nil : assistantContextActions
            let link = item.isStreaming
                ? nil
                : ChatLinkCardCandidate.firstLink(in: item.text, skippingCitations: true)
            let connectsLinkCard = link != nil
                && (linkCardVisible || ChatLinkCard.hasCachedContent(for: link!))
            let linkCardReaction = item.reaction(forCard: "link")
            let connectsTextToLink = connectsLinkCard && item.userReaction == nil
            let textGrouping = ChatBubbleGrouping(
                connectsAbove: grouping.connectsAbove,
                connectsBelow: connectsLinkCard
                    ? connectsTextToLink
                    : (grouping.connectsBelow && item.userReaction == nil)
            )
            let cardGrouping = ChatBubbleGrouping(
                connectsAbove: connectsTextToLink,
                connectsBelow: grouping.connectsBelow && linkCardReaction == nil
            )
            let bubbleShape = textGrouping.shape(for: .leading)
            let hasForm = !item.isStreaming && ChatReplyContent.resolve(item.text).form != nil
            let linkTopSpacing: CGFloat = item.userReaction == nil
                ? AgentLayout.linkedBubbleSpacing
                : AgentLayout.groupInternalSpacing
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: AgentLayout.sideActionSpacing) {
                    MaxWidthLayout(maxWidth: AgentLayout.assistantBubbleMaxWidth) {
                        ChatReplyView(text: item.text, isStreaming: item.isStreaming,
                            values: hasForm ? Binding(get: { model.formAnswers(item.id) },
                                                      set: { model.setFormAnswers($0, for: item.id) }) : .constant([:]),
                            active: hasForm && model.formIsActive(item.id), submit: { model.submitForm(item.id) })
                            .environment(\.chatQuoteAction, item.isStreaming ? nil : { model.addQuote($0, sourceMessageID: item.id) })
                            .environment(\.chatCopyFeedbackAction, selectionCopyFeedbackAction)
                            .environment(\.chatRichCopyToastAction, { model.showToast(L10n.text("复制成功"), kind: .success) })
                            .environment(\.chatBubbleContextActions, contextActions)
                            .environment(\.chatMarkdownInBubble, true)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .background {
                                TranscriptPositionMarker(prefix: "transcript-reply-", id: item.id)
                            }
                            .padding(.horizontal, AgentLayout.messageHorizontalInset).padding(.vertical, AgentLayout.messageVerticalInset)
                            .background {
                                bubbleShape.fill(SolidWindowPalette.chatBubble(scheme))
                            }
                            .overlay {
                                ReplyRevealRippleOverlay(
                                    messageID: item.id,
                                    cornerRadii: textGrouping.cornerRadii(for: .leading)
                                )
                            }
                            .overlay(alignment: .bottomTrailing) {
                                userReactionBadge
                            }
                            .contextMenu {
                                if let actions = contextActions {
                                    assistantContextMenuItems(actions)
                                }
                            }
                    }
                    if contextActions != nil {
                        Color.clear
                            .frame(width: AssistantSideActionBar.width, height: AssistantSideActionBar.height)
                            .layoutPriority(1)
                    }
                }
                .overlay(alignment: .trailing) {
                    if let actions = contextActions {
                        AssistantSideActionBar(
                            messageID: item.id,
                            timestamp: item.completedAt ?? item.createdAt,
                            currentReaction: item.userReaction,
                            accentColor: SolidWindowPalette.actionFill(scheme),
                            hoverState: hoverState,
                            bubblePopover: bubblePopover,
                            onSelectReaction: { model.toggleUserReaction($0, for: item.id) },
                            onReply: actions.reply,
                            onCopy: actions.copy,
                            onCopyFullTurn: actions.copyFullTurn,
                            onShare: actions.share
                        )
                    }
                }
                .padding(.bottom, item.userReaction == nil ? 0 : ChatReactionBadgeLayout.verticalOverhang)
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: item.userReaction != nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onHover { hoverState.bubbleHovered = $0 }

                if let link {
                    let linkTargetID = AgentModel.cardTargetID(messageID: item.id, cardID: "link")
                    let linkCopyAction: () -> Void = {
                        if MessageClipboard.copy(link.absoluteString) {
                            model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success)
                        }
                    }
                    let linkReplyAction: () -> Void = {
                        model.addQuote(
                            ChatLinkCard.replyQuoteText(for: link),
                            sourceMessageID: item.id,
                            sourceCardID: "link",
                            kind: .reply
                        )
                    }
                    let linkShareAction: () -> Void = {
                        ChatShareWindowController.shared.show(
                            text: ChatLinkCard.replyQuoteText(for: link),
                            fullTurnText: fullTurnText,
                            colorScheme: scheme
                        )
                    }
                    AssistantInteractiveCardRow(
                        targetID: linkTargetID,
                        timestamp: item.completedAt ?? item.createdAt,
                        currentReaction: linkCardReaction,
                        accentColor: SolidWindowPalette.actionFill(scheme),
                        cornerRadii: ChatLinkCard.cardCornerRadii(grouping: cardGrouping, side: .leading),
                        bubblePopover: bubblePopover,
                        showActions: connectsLinkCard,
                        topSpacing: linkTopSpacing,
                        onSelectReaction: { model.toggleCardReaction($0, for: item.id, cardID: "link") },
                        onClearReaction: { model.setCardReaction(nil, for: item.id, cardID: "link") },
                        onReply: linkReplyAction,
                        onCopy: linkCopyAction,
                        onShare: linkShareAction
                    ) {
                        ChatLinkCard(
                            url: link,
                            tone: .assistant,
                            grouping: cardGrouping,
                            topSpacing: 0,
                            allowsCopy: true,
                            messageID: item.id,
                            onVisibilityChange: { linkCardVisible = $0 },
                            onCopy: { model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success) },
                            onReply: linkReplyAction,
                            onShare: linkShareAction
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .toolNarration:
            let contextActions = item.isStreaming ? nil : assistantContextActions
            let bubbleShape = grouping.shape(for: .leading)
            HStack(alignment: .center, spacing: AgentLayout.sideActionSpacing) {
                MaxWidthLayout(maxWidth: AgentLayout.assistantBubbleMaxWidth) {
                    ChatMarkdownView(text: item.text, isStreaming: item.isStreaming).equatable()
                        .environment(\.chatQuoteAction, item.isStreaming ? nil : { model.addQuote($0, sourceMessageID: item.id) })
                        .environment(\.chatCopyFeedbackAction, selectionCopyFeedbackAction)
                        .environment(\.chatRichCopyToastAction, { model.showToast(L10n.text("复制成功"), kind: .success) })
                        .environment(\.chatBubbleContextActions, contextActions)
                        .environment(\.chatMarkdownInBubble, true)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background {
                            TranscriptPositionMarker(prefix: "transcript-reply-", id: item.id)
                        }
                        .padding(.horizontal, AgentLayout.messageHorizontalInset)
                        .padding(.vertical, AgentLayout.messageVerticalInset)
                        .background {
                            bubbleShape.fill(SolidWindowPalette.chatBubble(scheme))
                        }
                        .overlay {
                            ReplyRevealRippleOverlay(
                                messageID: item.id,
                                cornerRadii: grouping.cornerRadii(for: .leading)
                            )
                        }
                        .overlay(alignment: .bottomTrailing) {
                            userReactionBadge
                        }
                        .contextMenu {
                            if let actions = contextActions {
                                assistantContextMenuItems(actions)
                            }
                        }
                }
                if contextActions != nil {
                    Color.clear
                        .frame(width: AssistantSideActionBar.width, height: AssistantSideActionBar.height)
                        .layoutPriority(1)
                }
            }
            .overlay(alignment: .trailing) {
                if let actions = contextActions {
                    AssistantSideActionBar(
                        messageID: item.id,
                        timestamp: item.completedAt ?? item.createdAt,
                        currentReaction: item.userReaction,
                        accentColor: SolidWindowPalette.actionFill(scheme),
                        hoverState: hoverState,
                        bubblePopover: bubblePopover,
                        onSelectReaction: { model.toggleUserReaction($0, for: item.id) },
                        onReply: actions.reply,
                        onCopy: actions.copy,
                        onShare: actions.share
                    )
                }
            }
            .padding(.bottom, item.userReaction == nil ? 0 : ChatReactionBadgeLayout.verticalOverhang)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: item.userReaction != nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onHover { hoverState.bubbleHovered = $0 }
        case .tool:
            if item.resultCard != nil || !item.generatedFiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let card = item.resultCard {
                        let resultCardID = "result"
                        let resultTargetID = AgentModel.cardTargetID(messageID: item.id, cardID: resultCardID)
                        let resultReaction = item.reaction(forCard: resultCardID)
                        let resultGrouping = ChatBubbleGrouping(
                            connectsAbove: grouping.connectsAbove,
                            connectsBelow: item.generatedFiles.isEmpty && grouping.connectsBelow && resultReaction == nil
                        )
                        let summary = card.summaryText
                        let copyAction: () -> Void = {
                            if MessageClipboard.copy(summary) {
                                model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success)
                            }
                        }
                        let replyAction: () -> Void = {
                            model.addQuote(
                                summary,
                                sourceMessageID: item.id,
                                sourceCardID: resultCardID,
                                kind: .reply
                            )
                        }
                        let shareAction: () -> Void = {
                            ChatShareWindowController.shared.show(
                                text: summary,
                                fullTurnText: fullTurnText,
                                colorScheme: scheme
                            )
                        }
                        AssistantInteractiveCardRow(
                            targetID: resultTargetID,
                            timestamp: item.completedAt ?? item.createdAt,
                            currentReaction: resultReaction,
                            accentColor: SolidWindowPalette.actionFill(scheme),
                            cornerRadii: resultGrouping.cornerRadii(for: .leading, outerRadius: ToolResultCardView.cardCornerRadius),
                            bubblePopover: bubblePopover,
                            onSelectReaction: { model.toggleCardReaction($0, for: item.id, cardID: resultCardID) },
                            onClearReaction: { model.setCardReaction(nil, for: item.id, cardID: resultCardID) },
                            onReply: replyAction,
                            onCopy: copyAction,
                            onShare: shareAction
                        ) {
                            ToolResultCardView(
                                card: card,
                                grouping: resultGrouping,
                                diffContent: item.toolDiffContent,
                                onCopy: copyAction,
                                onReply: replyAction,
                                onShare: shareAction
                            ) { action in
                                model.performCardAction(action)
                            }
                        }
                    }
                    if !item.generatedFiles.isEmpty {
                        let baseGrouping = item.resultCard == nil ? grouping : .solo
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(item.generatedFiles.enumerated()), id: \.element.id) { index, file in
                                let fileCardID = "file:\(file.id)"
                                let fileTargetID = AgentModel.cardTargetID(messageID: item.id, cardID: fileCardID)
                                let fileReaction = item.reaction(forCard: fileCardID)
                                let prevHasReaction = index > 0
                                    && item.reaction(forCard: "file:\(item.generatedFiles[index - 1].id)") != nil
                                let fileGrouping = ChatBubbleGrouping(
                                    connectsAbove: index == 0 ? baseGrouping.connectsAbove : !prevHasReaction,
                                    connectsBelow: index == item.generatedFiles.count - 1
                                        ? (baseGrouping.connectsBelow && fileReaction == nil)
                                        : (fileReaction == nil)
                                )
                                let fileTopSpacing: CGFloat = index == 0
                                    ? 0
                                    : (prevHasReaction ? AgentLayout.groupInternalSpacing : 8)
                                let replyAction: () -> Void = {
                                    model.addQuote(
                                        file.replyDisplayText,
                                        sourceMessageID: item.id,
                                        sourceCardID: fileCardID,
                                        contextDetail: file.replyContextDetail,
                                        kind: .reply
                                    )
                                }
                                let copyAction: () -> Void = {
                                    model.copyGeneratedFileForCardAction(file)
                                }
                                let shareAction: () -> Void = {
                                    ChatShareWindowController.shared.show(
                                        text: model.shareTextForGeneratedFile(file),
                                        fullTurnText: fullTurnText,
                                        colorScheme: scheme
                                    )
                                }
                                AssistantInteractiveCardRow(
                                    targetID: fileTargetID,
                                    timestamp: item.completedAt ?? item.createdAt,
                                    currentReaction: fileReaction,
                                    accentColor: SolidWindowPalette.actionFill(scheme),
                                    cornerRadii: fileGrouping.cornerRadii(
                                        for: .leading,
                                        outerRadius: ChatGeneratedFileCard.cardCornerRadius,
                                        linkedRadius: ChatGeneratedFileCard.linkedCornerRadius
                                    ),
                                    bubblePopover: bubblePopover,
                                    topSpacing: fileTopSpacing,
                                    onSelectReaction: { model.toggleCardReaction($0, for: item.id, cardID: fileCardID) },
                                    onClearReaction: { model.setCardReaction(nil, for: item.id, cardID: fileCardID) },
                                    onReply: replyAction,
                                    onCopy: copyAction,
                                    onShare: shareAction
                                ) {
                                    ChatGeneratedFileCard(
                                        card: file,
                                        grouping: fileGrouping,
                                        onPreview: { model.previewGeneratedFile(file) },
                                        onSave: { model.saveGeneratedFile(file) },
                                        onCopy: { model.copyGeneratedFileContent(file) },
                                        onOpenExternal: { model.openGeneratedFileExternally(file) },
                                        onRevealInFinder: { model.revealGeneratedFileInFinder(file) },
                                        onReply: replyAction,
                                        onShare: shareAction
                                    )
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                EmptyView()
            }
        case .notice, .error:
            ChatStatusBubble(text: item.text, isError: item.kind == .error, grouping: grouping)
        }
    }

    private var userReactionBadge: some View {
        ChatReactionBadge(
            emoji: item.userReaction,
            side: .trailing,
            accentColor: SolidWindowPalette.actionFill(scheme),
            accessibilityLabelFormat: NSLocalizedString("已贴表情 %@", comment: ""),
            helpText: NSLocalizedString("移除表情", comment: ""),
            accessibilityID: "user-reaction-badge-" + item.id,
            onTap: { model.setUserReaction(nil, for: item.id) }
        )
    }

    private var selectionCopyFeedbackAction: () -> Void {
        { model.showToast(NSLocalizedString("已复制", comment: ""), kind: .success) }
    }

    private var assistantContextActions: ChatBubbleContextActions {
        let turn = item.kind == .assistant ? fullTurnText : nil
        func copy(_ text: String) {
            if MessageClipboard.copy(text) { selectionCopyFeedbackAction() }
        }
        return ChatBubbleContextActions(
            copy: { copy(item.text) },
            copyFullTurn: turn.map { text in { copy(text) } },
            reply: { model.addQuote(item.text, sourceMessageID: item.id, kind: .reply) },
            share: { ChatShareWindowController.shared.show(text: item.text, fullTurnText: fullTurnText, colorScheme: scheme) }
        )
    }

    @ViewBuilder
    private func assistantContextMenuItems(_ actions: ChatBubbleContextActions) -> some View {
        Button(NSLocalizedString("复制", comment: ""), action: actions.copy)
        if let copyFullTurn = actions.copyFullTurn {
            Button(NSLocalizedString("复制整轮回复", comment: ""), action: copyFullTurn)
        }
        Button(NSLocalizedString("回复消息", comment: ""), action: actions.reply)
        Button(NSLocalizedString("分享回复", comment: ""), action: actions.share)
    }

    private func bubble(text: String) -> some View {
        let inline = SentCapabilityText(text: text, tags: item.capabilityTags)
        return ChatMarkdownView(text: inline.markdown).equatable()
            .environment(\.sentCapabilities, inline.badges)
            .environment(\.chatQuoteAction, { model.addQuote($0, sourceMessageID: item.id) })
            .environment(\.chatCopyFeedbackAction, selectionCopyFeedbackAction)
            .environment(\.chatRichCopyToastAction, { model.showToast(L10n.text("复制成功"), kind: .success) })
            .environment(\.chatMarkdownInBubble, true)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Plain system text shares reply metrics without accepting Markdown or reply actions.
struct ChatStatusBubble: View {
    let text: String
    let isError: Bool
    let grouping: ChatBubbleGrouping
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        MaxWidthLayout(maxWidth: AgentLayout.assistantBubbleMaxWidth) {
            HStack(alignment: .top, spacing: 8) {
                if isError {
                    Image(mingCute: "warning", size: 16).padding(.top, 3)
                }
                Text(verbatim: text)
                    .textStyle(AgentLayout.message)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(isError ? ThemeColor.kWarning : ThemeColor.kText)
            .padding(.horizontal, AgentLayout.messageHorizontalInset)
            .padding(.vertical, AgentLayout.messageVerticalInset)
            .background {
                grouping.shape(for: .leading).fill(isError
                    ? ThemeColor.kBackgroundWarningSubtle.color(for: scheme)
                    : SolidWindowPalette.chatBubble(scheme))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
