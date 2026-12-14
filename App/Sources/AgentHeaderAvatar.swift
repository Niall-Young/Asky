import SwiftUI
import Theme

struct AgentHeaderAvatar: View {
    let selection: AgentAvatarSelection
    let isGenerating: Bool
    @Binding var showingPicker: Bool

    var body: some View {
        Button { showingPicker = true } label: {
            AgentAvatarBadge(selection: selection, isGenerating: isGenerating)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .accessibilityLabel(String(format: NSLocalizedString("虚拟形象：%@", comment: ""), selection.title))
        .accessibilityValue(isGenerating ? NSLocalizedString("思考中…", comment: "") : "")
        .accessibilityHint(NSLocalizedString("点击切换虚拟形象", comment: ""))
        .help(NSLocalizedString("切换虚拟形象", comment: ""))
        .accessibilityIdentifier("agent-header-avatar-trigger")
    }
}

struct AgentAvatarBadge: View {
    let selection: AgentAvatarSelection
    var isGenerating = false
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SolidActionButtonStyle.cornerRadius, style: .continuous)
        VStack(spacing: -AgentLayout.avatarTagOverlap) {
            AgentAvatarPortrait(avatar: selection, size: AgentLayout.avatarDiameter)
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.28 : 0.08), radius: 8, y: 3)
                .overlay(alignment: .topTrailing) {
                    if isGenerating {
                        Image(decorative: "AgentThinkingBulb")
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 26, height: 26)
                            .rotationEffect(.degrees(22))
                            .shadow(color: .orange.opacity(0.4), radius: 4)
                            .offset(x: 13, y: -6)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isGenerating)

            Text("Asky")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ThemeColor.kText.color(for: scheme))
                .lineLimit(1)
                .padding(.horizontal, 13)
                .frame(height: AgentLayout.avatarTagHeight)
                .background(SolidWindowPalette.settingsButtonBackground(scheme, hovered: hovered), in: shape)
                .overlay {
                    shape.strokeBorder(SolidWindowPalette.settingsButtonBorder(scheme, contrast: contrast, hovered: hovered), lineWidth: 1)
                }
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.30 : 0.10), radius: 6, y: 2)
                .zIndex(1)
        }
        .fixedSize()
        .onHover { hovered = $0 }
    }
}
