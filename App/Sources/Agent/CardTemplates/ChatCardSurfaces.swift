import SwiftUI
import Theme

/// One outer surface per reply, including prose followed by a form. The ripple uses the same shape.
struct ChatCardReplySurface {
    let shape: UnevenRoundedRectangle
    let verticalInset: CGFloat

    init(_ grouping: ChatBubbleGrouping, structured: Bool) {
        shape = structured ? ChatCardTokens.bubbleShape(for: grouping) : grouping.shape(for: .leading)
        verticalInset = structured ? ChatCardTokens.edgeInset : ChatCardTokens.bodyVerticalPadding
    }

    // Classify block-level markup without parsing a table or rendering Markdown a second time.
    static func hasRichBlock(_ text: String) -> Bool {
        if text.contains("```") || text.contains("~~~") {
            var tracker = ChatMarkdownFenceTracker(includesBlockquotes: true)
            if text.split(whereSeparator: \.isNewline).contains(where: { tracker.consumes(String($0)) }) { return true }
        }
        guard text.contains("|") else { return false }
        return text.range(of: #"(?m)^[ \t]*(?:\|[ \t]*)?:?-+:?[ \t]*\|[:|\- \t]*$"#,
                          options: .regularExpression) != nil
    }
}

/// A form, narration or status already belongs to its message. Keep one bubble and its reveal mask.
extension View {
    func chatCardReply(_ surface: ChatCardReplySurface, scheme: ColorScheme) -> some View {
        chatCardMessage(surface.shape, scheme: scheme, vertical: surface.verticalInset)
    }

    func chatCardMessage(_ shape: UnevenRoundedRectangle, scheme: ColorScheme,
                         warning: Bool = false, vertical: CGFloat = ChatCardTokens.bodyVerticalPadding) -> some View {
        padding(.horizontal, ChatCardTokens.horizontalPadding)
            .padding(.vertical, vertical)
            .background(shape.fill(warning ? ThemeColor.kBackgroundWarningSubtle.color(for: scheme)
                                           : ChatCardTokens.background(scheme)))
    }
}

struct ChatCardFormField<Control: View>: View {
    let label: String?
    let required: Bool
    @ViewBuilder let control: () -> Control

    var body: some View {
        VStack(alignment: .leading, spacing: ChatFormMetrics.labelControlSpacing) {
            if let label {
                HStack(spacing: ChatCardTokens.detailSpacing) {
                    Text(label).font(.system(size: 13, weight: .medium)).foregroundStyle(ThemeColor.kTextSubtle)
                    if required {
                        Text(verbatim: "*")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextNegative)
                            .accessibilityLabel(NSLocalizedString("必填", comment: ""))
                    }
                }
                .chatCardMeasurement("form-label-" + label)
            }
            control()
        }
    }
}

/// The source panel owns its glass backing. Only the rows draw separators.
struct ChatCardSourceList<Row: View>: View {
    let sources: [URL]
    @ViewBuilder let row: (URL) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(sources.enumerated()), id: \.element) { index, url in
                if index > 0 {
                    Rectangle().fill(ThemeColor.kBorder).frame(height: ChatCardTokens.dividerHeight)
                        .padding(.horizontal, ChatCardTokens.sourceRowInset).padding(.vertical, 4)
                }
                row(url)
            }
        }
        .padding(ChatCardTokens.sourceInset)
        .frame(width: ChatCardTokens.sourceWidth, alignment: .leading)
    }
}
