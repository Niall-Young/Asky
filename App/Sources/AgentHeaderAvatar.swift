import SwiftUI
import Theme

struct AgentHeaderAvatar: View {
    let selection: AgentAvatarSelection
    @Binding var showingPicker: Bool

    var body: some View {
        Button { showingPicker = true } label: {
            AgentAvatarBadge(selection: selection)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .accessibilityLabel(String(format: NSLocalizedString("虚拟形象：%@", comment: ""), selection.title))
        .accessibilityHint(NSLocalizedString("点击切换虚拟形象", comment: ""))
        .help(NSLocalizedString("切换虚拟形象", comment: ""))
        .accessibilityIdentifier("agent-header-avatar-trigger")
    }
}

struct AgentAvatarBadge: View {
    let selection: AgentAvatarSelection
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: -AgentLayout.avatarTagOverlap) {
            AgentAvatarPortrait(avatar: selection, size: AgentLayout.avatarDiameter)
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.28 : 0.08), radius: 8, y: 3)

            Text("Asky")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(ThemeColor.kText.color(for: scheme))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: AgentLayout.avatarTagHeight)
                .nativeGlassBackground(in: Capsule(), interactive: true)
                .glassHoverFeedback(in: Capsule())
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.30 : 0.10), radius: 6, y: 2)
                .zIndex(1)
        }
        .fixedSize()
    }
}
