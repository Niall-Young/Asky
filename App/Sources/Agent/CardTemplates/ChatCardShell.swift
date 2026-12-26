import SwiftUI
import Theme

enum ChatCardTemplate {
    case approval, result, file

    // The approval stack sits 4 pt closer to the detail list than a result or file action.
    var footerGap: CGFloat {
        ChatCardTokens.footerTopPadding + (self == .approval ? 0 : ChatCardTokens.detailSpacing)
    }
}

/// Omit unavailable content and use .none for missing actions. The divider and
/// insets follow the visible slots, including when a file is removed after mounting.
struct ChatCardShell<Content: View>: View {
    let template: ChatCardTemplate
    let grouping: ChatBubbleGrouping
    let identifier: String
    let menu: ChatCardMenu?
    let header: ChatCardHeader
    let content: Content?
    let footer: ChatCardFooter

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ template: ChatCardTemplate = .result, grouping: ChatBubbleGrouping = .solo,
         identifier: String, menu: ChatCardMenu? = nil,
         header: () -> ChatCardHeader,
         content: () -> Content? = { EmptyView?.none },
         footer: () -> ChatCardFooter = { .none }) {
        self.template = template
        self.grouping = grouping
        self.identifier = identifier
        self.menu = menu
        self.header = header()
        self.content = Content.self == EmptyView.self ? nil : content()
        self.footer = footer()
        switch (template, self.footer) {
        case (.approval, .decision), (.result, .passive), (.file, .passive), (_, .none): break
        default: preconditionFailure("Only approvals use decision footers in a card shell")
        }
    }

    private var headerGap: CGFloat {
        if content != nil { return ChatCardTokens.bodyVerticalPadding - ChatCardTokens.dividerHeight }
        return footer.isEmpty ? 0 : ChatCardTokens.bodyVerticalPadding
    }

    var body: some View {
        let shape = ChatCardTokens.bubbleShape(for: grouping)
        VStack(alignment: .leading, spacing: 0) {
            header
                .chatCardMeasurement(identifier + "-header")
                .padding(.top, ChatCardTokens.edgeInset)
                .padding(.bottom, headerGap)
            if let content {
                Rectangle()
                    .fill(ChatCardTokens.divider(contrast: contrast))
                    .frame(height: ChatCardTokens.dividerHeight)
                content
                    .chatCardBody(.openContent)
                    .padding(.top, ChatCardTokens.bodyVerticalPadding)
            }
            if !footer.isEmpty {
                footer
                    .padding(.top, content == nil ? 0 : template.footerGap)
            }
        }
        .padding(.bottom, ChatCardTokens.bottomPadding)
        .padding(.horizontal, ChatCardTokens.horizontalPadding)
        .frame(width: template == .file ? ChatCardTokens.standardMaxWidth : nil, alignment: .leading)
        .frame(maxWidth: ChatCardTokens.standardMaxWidth, alignment: .leading)
        .background(shape.fill(ChatCardTokens.background(scheme)))
        .contentShape(shape)
        .modifier(ChatCardMenuModifier(menu: menu))
        .accessibilityElement(children: .contain)
        .chatCardAccessibility(identifier)
        .frame(maxWidth: template == .approval ? .infinity : nil, alignment: .leading)
    }
}

/// Domain actions precede the standard transcript commands. An empty menu installs no handler.
struct ChatCardMenu {
    struct Action {
        let title: String
        let perform: () -> Void
    }

    var actions: [Action] = []
    var copyTitle = NSLocalizedString("复制", comment: "")
    var separatesCopy = false
    var onCopy: (() -> Void)?
    var onReply: (() -> Void)?
    var onShare: (() -> Void)?

    var hasTranscriptActions: Bool { onCopy != nil || onReply != nil || onShare != nil }
}

struct ChatCardMenuModifier: ViewModifier {
    let menu: ChatCardMenu?

    @ViewBuilder func body(content: Content) -> some View {
        if let menu, !menu.actions.isEmpty || menu.hasTranscriptActions {
            content.contextMenu {
                ForEach(menu.actions.indices, id: \.self) { index in
                    let item = menu.actions[index]
                    Button(item.title, action: item.perform)
                }
                if !menu.actions.isEmpty && menu.hasTranscriptActions { Divider() }
                if let copy = menu.onCopy { Button(menu.copyTitle, action: copy) }
                if menu.separatesCopy && menu.onCopy != nil && (menu.onReply != nil || menu.onShare != nil) { Divider() }
                if let reply = menu.onReply { Button(NSLocalizedString("回复消息", comment: ""), action: reply) }
                if let share = menu.onShare { Button(NSLocalizedString("分享回复", comment: ""), action: share) }
            }
        } else {
            content
        }
    }
}

#if DEBUG
extension EnvironmentValues {
    @Entry var chatCardTestMarkers = false
}
#endif

extension View {
    /// Measure the actual layout slot without adding an accessibility element or a hit target.
    @ViewBuilder func chatCardMeasurement(_ identifier: String) -> some View {
        #if DEBUG
        background(ChatCardTestMarker(identifier: identifier, action: nil))
        #else
        self
        #endif
    }

    /// Hidden windows can omit the SwiftUI accessibility tree. Mirror the same identifier
    /// and callback into the existing native control marker only for offscreen tests.
    func chatCardAccessibility(_ identifier: String, action: (() -> Void)? = nil) -> some View {
        accessibilityIdentifier(identifier)
            #if DEBUG
            .background(ChatCardTestMarker(identifier: identifier, action: action))
            #endif
    }
}

#if DEBUG
private struct ChatCardTestMarker: View {
    let identifier: String
    let action: (() -> Void)?
    @Environment(\.chatCardTestMarkers) private var mounted
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        if mounted {
            ChatFormControlMarker(id: "card-test-" + identifier, trigger: enabled ? action : nil)
                .allowsHitTesting(false)
        }
    }
}
#endif
