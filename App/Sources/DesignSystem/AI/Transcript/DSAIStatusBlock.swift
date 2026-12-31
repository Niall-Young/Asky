import SwiftUI
import Theme

/// Plain system text shares reply metrics without accepting Markdown or reply actions.
struct DSAIStatusBlock: View {
    let text: String
    let isError: Bool
    let grouping: ChatBubbleGrouping
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        DSMaxWidthLayout(maxWidth: AgentLayout.assistantBubbleMaxWidth) {
            Group {
                if isError {
                    DSFeedback(message: text, messageStyle: .feedback)
                } else {
                    Text(verbatim: text)
                        .textStyle(AgentLayout.message)
                        .foregroundStyle(ThemeColor.kText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .chatCardMessage(grouping.shape(for: .leading), scheme: scheme, warning: isError)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
