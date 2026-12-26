import SwiftUI
import Theme

struct ChatCardActionBar<Content: View>: View {
    enum Layout { case stacked, inlinePair, approval }
    let layout: Layout
    @ViewBuilder let content: () -> Content

    var body: some View {
        switch layout {
        case .stacked, .approval:
            VStack(spacing: ChatCardTokens.actionSpacing, content: content)
        case .inlinePair:
            HStack(spacing: ChatCardTokens.pairSpacing, content: content)
        }
    }
}

struct ChatCardActionButton: View {
    enum Role { case primary, secondary, neutral }

    let title: String
    var role: Role = .secondary
    let identifier: String
    var compact = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var highlighted: Bool { enabled && hovered }

    private var foreground: Color {
        switch role {
        case .primary:
            SolidWindowPalette.actionForeground(scheme).opacity(enabled ? 1 : 0.65)
        case .secondary, .neutral:
            (highlighted || role == .neutral ? ThemeColor.kText : ThemeColor.kTextSubtle)
                .color(for: scheme).opacity(enabled ? 1 : 0.45)
        }
    }

    private var fill: Color {
        switch role {
        case .primary:
            SolidWindowPalette.actionFill(scheme).opacity(enabled ? (highlighted ? 0.90 : 1) : 0.45)
        case .secondary, .neutral:
            ThemeColor(highlighted ? "borderIntense" : "backgroundPrimarySubtle").color(for: scheme)
        }
    }

    var body: some View {
        let radius = compact ? ChatCardTokens.formControlRadius : ChatCardTokens.buttonCornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Button(action: action) {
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
