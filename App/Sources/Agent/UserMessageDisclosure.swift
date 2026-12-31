import SwiftUI

/// Lives with the transcript, even when an offscreen group releases its native text views.
@MainActor @Observable
final class UserMessageExpansion {
    private(set) var expandedIDs: Set<String> = []

    func expand(_ id: String) {
        expandedIDs.insert(id)
    }
}

struct UserMessageDisclosure: ViewModifier {
    nonisolated static let threshold = DSAIType.body.lineHeight * 8

    let messageID: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.transcriptViewport) private var viewport
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var localExpansion = UserMessageExpansion()
    @State private var overflowHeight: CGFloat?
    @State private var hovered = false
    @State private var disclosureAnchor = ChatBubbleAnchorBox()

    private var expansion: UserMessageExpansion { viewport?.userMessageExpansion ?? localExpansion }

    func body(content: Content) -> some View {
        let expanded = expansion.expandedIDs.contains(messageID)
        let collapsed = overflowHeight != nil && !expanded
        ZStack(alignment: .bottom) {
            // Measure the one selectable Markdown tree at its actual wrapping width, before clipping.
            content
                .environment(\.chatDisclosureAnchor, collapsed ? disclosureAnchor : nil)
                .onGeometryChange(for: CGFloat?.self) { proxy in
                    proxy.size.height > Self.threshold ? proxy.size.height : nil
                } action: { overflowHeight = $0 }
                .frame(height: collapsed ? Self.threshold : overflowHeight, alignment: .top)
                .frame(maxHeight: overflowHeight == nil && !expanded ? Self.threshold : nil, alignment: .top)
                .mask {
                    // Reveal the original layered brand tint instead of painting over it.
                    if collapsed {
                        VStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: DSAIType.body.lineHeight * 2)
                            Color.clear.frame(height: DSAIType.body.lineHeight)
                        }
                    } else {
                        Rectangle()
                    }
                }
                .contentShape(.rect)
            if collapsed { disclosure.transition(.opacity) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var disclosure: some View {
        let title = L10n.text("展开全部")
        let ink = hovered ? DSColor.Text.primary : DSColor.Text.secondary
        return Button {
            let update = {
                withAnimation(reduceMotion ? nil : DSAIMotion.snap) { expansion.expand(messageID) }
            }
            if let viewport { viewport.preserveReadingPositionForAsyncLayoutChange(update) }
            else { update() }
        } label: {
            HStack(spacing: DSSpacing.xs) {
                DSLabel(title).dsTextStyle(.caption, color: ink)
                Image(mingCute: "chevron.down", size: DSSizing.glyph)
                    .foregroundStyle(ink)
            }
            .padding(.horizontal, DSSpacing.md)
            .frame(height: DSAISizing.tool)
            .background {
                DSRadius.AI.toolbar.fill(DSColor.Surface.segment)
                    .overlay {
                        DSRadius.AI.toolbar.strokeBorder(hovered ? DSColor.Border.default : DSColor.Border.subtle,
                                                         lineWidth: DSBorderWidth.hairline)
                    }
                    .dsAIThumbShadow(scheme)
            }
            .contentShape(DSRadius.AI.toolbar)
        }
        .buttonStyle(.pressScale)
        .background(ChatBubbleAnchorReader(box: disclosureAnchor).allowsHitTesting(false))
        .actionArrowCursor()
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .accessibilityIdentifier("user-message-disclosure-" + messageID)
    }
}
