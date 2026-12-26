import SwiftUI
import Theme

enum ChatCardActionRole: CaseIterable {
    case primary, secondary
}

struct ChatCardAction {
    fileprivate enum Intent {
        case perform(() -> Void)
        case diff(ToolResultDiffContent, String)
    }
    let title: String
    let identifier: String
    fileprivate let intent: Intent

    init(title: String, identifier: String, action: @escaping () -> Void) {
        self.title = title
        self.identifier = identifier
        intent = .perform(action)
    }

    init(diff: ToolResultDiffContent, headline: String, identifier: String) {
        title = NSLocalizedString("查看改动", comment: "")
        self.identifier = identifier
        intent = .diff(diff, headline)
    }
}

enum ChatCardPassiveFooter {
    case single(ChatCardAction)
    case stacked(ChatCardAction, ChatCardAction)
    case inlinePair(ChatCardAction, ChatCardAction)
}

/// Callers choose an intent. Only the renderer assigns emphasis, order and width.
enum ChatCardFooter: View {
    case none
    case passive(ChatCardPassiveFooter)
    case decision(primary: ChatCardAction, secondary: [ChatCardAction])

    var isEmpty: Bool {
        if case .none = self { return true }
        return false
    }

    var buttons: [(item: ChatCardAction, role: ChatCardActionRole)] {
        switch self {
        case .none: return []
        case .passive(.single(let action)): return [(action, .secondary)]
        case .passive(.stacked(let a, let b)), .passive(.inlinePair(let a, let b)):
            return [(a, .secondary), (b, .secondary)]
        case .decision(let primary, let secondary):
            precondition(secondary.count <= 2, "A decision has at most two secondary actions")
            return [(primary, .primary)] + secondary.map { ($0, .secondary) }
        }
    }

    var body: some View {
        let items = buttons
        let controls = ForEach(items.indices, id: \.self) { index in
            let button = items[index]
            ChatCardActionButton(item: button.item, role: button.role)
                .id(button.item.identifier)
        }
        switch self {
        case .none: EmptyView()
        case .passive(.inlinePair):
            HStack(spacing: ChatCardTokens.pairSpacing) { controls }
        case .passive, .decision:
            VStack(spacing: ChatCardTokens.actionSpacing) { controls }
        }
    }
}

private struct ChatCardActionButton: View {
    let item: ChatCardAction
    let role: ChatCardActionRole
    @State private var showingDiff = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatCardInForm) private var inForm
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var highlighted: Bool { enabled && hovered }

    private var foreground: Color {
        switch role {
        case .primary:
            SolidWindowPalette.actionForeground(scheme).opacity(enabled ? 1 : 0.65)
        case .secondary:
            (highlighted ? ThemeColor.kText : ThemeColor.kTextSubtle)
                .color(for: scheme).opacity(enabled ? 1 : 0.45)
        }
    }

    private var fill: Color {
        switch role {
        case .primary:
            SolidWindowPalette.actionFill(scheme).opacity(enabled ? (highlighted ? 0.90 : 1) : 0.45)
        case .secondary:
            ThemeColor(highlighted ? "borderIntense" : "backgroundPrimarySubtle").color(for: scheme)
        }
    }

    var body: some View {
        switch item.intent {
        case .perform(let action):
            button(action)
        case .diff(let content, let headline):
            button { showingDiff.toggle() }
                .popover(isPresented: $showingDiff, arrowEdge: .trailing) {
                    ChatCardDiffView(title: headline, diffContent: content)
                }
        }
    }

    private func button(_ action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: inForm ? ChatFormMetrics.submitCornerRadius : ChatCardTokens.buttonCornerRadius,
                                     style: inForm ? ChatFormMetrics.submitCornerStyle : .continuous)
        return Button(action: action) {
            Text(item.title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: ChatCardTokens.buttonHeight)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
        .buttonStyle(.pressScale)
        .actionArrowCursor(enabled: enabled)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
        .accessibilityLabel(item.title)
        .chatCardAccessibility(item.identifier, action: action)
    }
}
