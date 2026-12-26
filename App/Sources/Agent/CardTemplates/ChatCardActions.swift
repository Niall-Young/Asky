import SwiftUI
import Theme

enum ChatCardActionRole: CaseIterable {
    case primary, secondary
}

/// Accept only unmodified template buttons, including conditional actions.
@resultBuilder
enum ChatCardActionBuilder {
    static func buildExpression(_ button: ChatCardActionButton) -> [ChatCardActionButton] { [button] }
    static func buildBlock(_ groups: [ChatCardActionButton]...) -> [ChatCardActionButton] { groups.flatMap { $0 } }
    static func buildOptional(_ group: [ChatCardActionButton]?) -> [ChatCardActionButton] { group ?? [] }
}

struct ChatCardActionBar: View {
    enum Layout { case stacked, inlinePair, approval }
    let layout: Layout
    private let buttons: [ChatCardActionButton]

    init(layout: Layout, @ChatCardActionBuilder content: () -> [ChatCardActionButton]) {
        self.layout = layout
        buttons = content()
    }

    var body: some View {
        let actions = ForEach(buttons, id: \.identifier) { $0 }
        switch layout {
        case .stacked, .approval:
            VStack(spacing: ChatCardTokens.actionSpacing) { actions }
        case .inlinePair:
            HStack(spacing: ChatCardTokens.pairSpacing) { actions }
        }
    }
}

struct ChatCardActionButton: View {
    private enum Intent {
        case perform(() -> Void)
        case diff(ToolResultDiffContent, String)
    }

    let title: String
    let role: ChatCardActionRole
    let identifier: String
    private let compact: Bool
    private let intent: Intent
    @State private var showingDiff = false

    init(title: String, role: ChatCardActionRole = .secondary, identifier: String,
         compact: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.identifier = identifier
        self.compact = compact
        self.intent = .perform(action)
    }

    init(diff: ToolResultDiffContent, headline: String, identifier: String) {
        title = NSLocalizedString("查看改动", comment: "")
        role = .secondary
        self.identifier = identifier
        compact = false
        intent = .diff(diff, headline)
    }

    @Environment(\.colorScheme) private var scheme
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
        switch intent {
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
        let radius = compact ? ChatCardTokens.formControlRadius : ChatCardTokens.buttonCornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, compact ? ChatCardTokens.horizontalPadding : 0)
                .frame(minWidth: compact ? 96 : 0, maxWidth: compact ? nil : .infinity)
                .frame(height: compact ? ChatCardTokens.formControlHeight : ChatCardTokens.buttonHeight)
                .background(shape.fill(fill))
                .contentShape(shape)
        }
        .buttonStyle(.pressScale)
        .actionArrowCursor(enabled: enabled)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
        .accessibilityLabel(title)
        .chatCardAccessibility(identifier, action: action)
    }
}
