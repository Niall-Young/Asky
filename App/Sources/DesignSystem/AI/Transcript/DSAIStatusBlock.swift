import SwiftUI
import Theme

/// Plain system text shares reply metrics without accepting Markdown or reply actions.
struct DSAIStatusBlock: View {
    let text: String
    let isError: Bool
    let grouping: ChatBubbleGrouping
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        DSAIMaxWidthLayout(maxWidth: AgentLayout.assistantBubbleMaxWidth) {
            HStack(alignment: .top, spacing: DSSpacing.sm) {
                if isError {
                    Image(mingCute: "warning", size: DSSizing.compactIcon).padding(.top, DSSizing.keyGap)
                }
                Text(verbatim: text)
                    .textStyle(AgentLayout.message)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(isError ? DSColor.AI.waitWarning : ThemeColor.kText)
            .chatCardMessage(grouping.shape(for: .leading), scheme: scheme, warning: isError)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Caps the proposed width to `maxWidth` without expanding compact children to fill it.
struct DSAIMaxWidthLayout: Layout {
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
