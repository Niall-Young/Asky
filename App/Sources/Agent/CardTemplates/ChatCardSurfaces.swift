import SwiftUI
import Theme

/// A form, narration or status already belongs to its message. Keep one bubble and its reveal mask.
extension View {
    func chatCardMessage(_ shape: UnevenRoundedRectangle, scheme: ColorScheme,
                         warning: Bool = false, vertical: CGFloat = ChatCardTokens.bodyVerticalPadding) -> some View {
        padding(.horizontal, ChatCardTokens.horizontalPadding)
            .padding(.vertical, vertical)
            .background(shape.fill(warning ? ThemeColor.kBackgroundWarningSubtle.color(for: scheme)
                                           : ChatCardTokens.background(scheme)))
    }

    func chatCardMediaSurface(fill: Color, radius: CGFloat = ChatCardTokens.previewCornerRadius) -> some View {
        background(fill).clipShape(.rect(cornerRadius: radius))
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
                        .padding(.horizontal, 8).padding(.vertical, 4)
                }
                row(url)
            }
        }
        .padding(ChatCardTokens.sourceInset)
        .frame(width: ChatCardTokens.sourceWidth, alignment: .leading)
    }
}
