import SwiftUI
import Theme

enum ChatCardBodyStyle: CaseIterable {
    case openContent, fadedInsetPreview, mediaStage, tintedDataBlock, interactiveForm

    static let dataInset: CGFloat = 8

    // Fade the complete inset, including its fill. No opaque gradient over text or images.
    static let previewStops: [Gradient.Stop] = [
        .init(color: .black, location: 0.54),
        .init(color: .black.opacity(0.72), location: 0.74),
        .init(color: .black.opacity(0.24), location: 0.90),
        .init(color: .clear, location: 1)
    ]
}

extension EnvironmentValues {
    @Entry var chatCardInForm = false
}

struct ChatCardBody<Content: View>: View {
    let style: ChatCardBodyStyle
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        switch style {
        case .interactiveForm:
            VStack(alignment: .leading, spacing: ChatFormMetrics.fieldSpacing, content: content)
                .environment(\.chatCardInForm, true)
                .environment(\.settingsInputStyle, .borderlessSolid)
                .environment(\.settingsInputHeight, ChatFormMetrics.controlHeight)
                .environment(\.settingsInputCornerRadius, ChatFormMetrics.controlCornerRadius)
        case .openContent:
            content().frame(maxWidth: .infinity, alignment: .leading)
        case .fadedInsetPreview, .mediaStage:
            content()
                .background(SolidWindowPalette.generatedFilePreviewFill(scheme))
                .clipShape(.rect(cornerRadius: ChatCardTokens.previewCornerRadius))
                .chatCardFade(style == .fadedInsetPreview)
        case .tintedDataBlock:
            content()
                .padding(ChatCardBodyStyle.dataInset)
                .background(SolidWindowPalette.chatCodeBlock(scheme))
                .clipShape(.rect(cornerRadius: ChatCardTokens.previewCornerRadius))
        }
    }
}

extension View {
    func chatCardBody(_ style: ChatCardBodyStyle) -> some View {
        ChatCardBody(style: style) { self }
    }

    @ViewBuilder fileprivate func chatCardFade(_ enabled: Bool) -> some View {
        if enabled {
            mask(LinearGradient(stops: ChatCardBodyStyle.previewStops, startPoint: .top, endPoint: .bottom))
        } else {
            self
        }
    }

    /// Edge-to-edge covers and short excerpts retain the connected corners of the link.
    func chatCardLinkStage(_ style: ChatCardBodyStyle, in shape: UnevenRoundedRectangle, fill: Color) -> some View {
        precondition(style == .fadedInsetPreview || style == .mediaStage)
        return background(fill).clipShape(shape).chatCardFade(style == .fadedInsetPreview)
    }
}
