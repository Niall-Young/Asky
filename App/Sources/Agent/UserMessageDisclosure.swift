import SwiftUI

/// Lives with the transcript, even when an offscreen group releases its native text views.
@MainActor @Observable
final class UserMessageExpansion {
    private(set) var expandedIDs: Set<String> = []

    func toggle(_ id: String) {
        if !expandedIDs.insert(id).inserted { expandedIDs.remove(id) }
    }
}

struct UserMessageDisclosure: ViewModifier {
    nonisolated static let threshold = DSAIType.body.lineHeight * 8
    private static let previewHeight = threshold - DSSpacing.xs - DSSizing.buttonHeight

    let messageID: String
    @Environment(\.transcriptViewport) private var viewport
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var localExpansion = UserMessageExpansion()
    @State private var overflowHeight: CGFloat?
    @State private var hovered = false

    private var expansion: UserMessageExpansion { viewport?.userMessageExpansion ?? localExpansion }

    func body(content: Content) -> some View {
        let expanded = expansion.expandedIDs.contains(messageID)
        let collapsed = overflowHeight != nil && !expanded
        VStack(spacing: DSSpacing.xs) {
            // Measure the one selectable Markdown tree at its actual wrapping width, before clipping.
            content
                .onGeometryChange(for: CGFloat?.self) { proxy in
                    proxy.size.height > Self.threshold ? proxy.size.height : nil
                } action: { overflowHeight = $0 }
                .frame(height: collapsed ? Self.previewHeight : overflowHeight, alignment: .top)
                .frame(maxHeight: overflowHeight == nil && !expanded ? Self.threshold : nil, alignment: .top)
                .mask {
                    // Reveal the original layered brand tint instead of painting over it.
                    if collapsed {
                        VStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: DSAIType.body.lineHeight * 1.5)
                        }
                    } else {
                        Rectangle()
                    }
                }
                .contentShape(.rect)
            if overflowHeight != nil {
                disclosure(expanded: expanded)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func disclosure(expanded: Bool) -> some View {
        let title = expanded ? L10n.text("收起") : L10n.text("展开全部")
        let ink = hovered ? DSColor.Text.primary : DSColor.Text.secondary
        return Button {
            let update = {
                withAnimation(reduceMotion ? nil : DSAIMotion.snap) { expansion.toggle(messageID) }
            }
            if let viewport { viewport.preserveReadingPositionForAsyncLayoutChange(update) }
            else { update() }
        } label: {
            HStack(spacing: DSSpacing.xs) {
                DSLabel(title).dsTextStyle(.caption, color: ink)
                Image(mingCute: "chevron.down", size: DSSizing.glyph)
                    .foregroundStyle(ink)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .padding(.horizontal, DSSpacing.sm)
            .frame(height: DSSizing.buttonHeight)
            .background(hovered ? DSColor.Interaction.hover : .clear, in: DSRadius.shape(DSRadius.sm))
            .contentShape(.rect)
        }
        .buttonStyle(.pressScale)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .accessibilityIdentifier("user-message-disclosure-" + messageID)
    }
}
