import SwiftUI

enum DSTypography {
    // Move the entire native 14 pt field, including its prompt and insertion point.
    static let editorOffset: CGFloat = -1.5
    // The 14 pt body editor sits half a point below its static label.
    static let aliasEditorOffset: CGFloat = -0.5

    static let keySymbol = Font.system(size: 10.5, weight: .medium)
    static let minusSymbol = Font.system(size: 10.5, weight: .semibold)
    static let clearSymbol = Font.system(size: 10, weight: .medium)
    static func specimen(_ index: Int) -> Font {
        .system(size: [12, 14, 17][min(index, 2)], weight: .regular)
    }
    @MainActor static var bodyParagraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = Token.body.lineHeight
        style.maximumLineHeight = Token.body.lineHeight
        return style
    }

    enum Token: String, CaseIterable {
        case feedback, feedbackAction, bannerTitle
        case metricValue, heroTitle, pageTitle, dialogTitle, alertTitle, alertBody, sectionHeader, cardTitle, body, cellTitle
        case subheadline, cellSubtitle, compactRow, control, button, tag, caption, kbd, monoCode

        var fontSize: CGFloat {
            switch self {
            case .metricValue: 42
            case .feedback, .bannerTitle: 14
            case .feedbackAction: 13
            case .dialogTitle, .alertTitle: 16
            case .alertBody: 13
            case .heroTitle, .pageTitle: 20
            case .cardTitle, .body, .cellTitle, .compactRow, .control, .button: 14
            case .sectionHeader, .subheadline, .cellSubtitle, .tag, .caption, .kbd, .monoCode: 12
            }
        }
        var lineHeight: CGFloat { fontSize + 8 }
        @MainActor var font: NSFont {
            switch self {
            case .metricValue: DINish.bold(fontSize)
            case .heroTitle, .pageTitle, .alertTitle: .systemFont(ofSize: fontSize, weight: .semibold)
            case .feedbackAction, .bannerTitle: .systemFont(ofSize: fontSize, weight: .medium)
            case .monoCode: .monospacedSystemFont(ofSize: fontSize, weight: .regular)
            default: .systemFont(ofSize: fontSize, weight: .regular)
            }
        }
        @MainActor var naturalFontLineHeight: CGFloat { font.ascender - font.descender + font.leading }
        @MainActor var lineSpacing: CGFloat { max(0, lineHeight - naturalFontLineHeight) }
        @MainActor var halfLeading: CGFloat { lineSpacing / 2 }
        // SwiftUI exact line height puts the baseline at the rounded-up ascender.
        // Center the capital band once per font, leaving descenders below that band.
        @MainActor func baselineOffset(scale: CGFloat) -> CGFloat {
            let target = (lineHeight + font.capHeight) / 2
            return ((ceil(font.ascender) - target) * scale).rounded() / scale
        }
    }
}

private struct DSTextStyle: ViewModifier {
    @Environment(\.displayScale) private var scale
    let token: DSTypography.Token
    let color: Color
    let alignment: TextAlignment

    func body(content: Content) -> some View {
        let label = content.font(Font(token.font)).multilineTextAlignment(alignment)
            .foregroundStyle(token == .metricValue
                ? AnyShapeStyle(LinearGradient(colors: [color.opacity(0.57), color], startPoint: .top, endPoint: .bottom))
                : AnyShapeStyle(color))
        Group {
            if #available(macOS 26, *) {
                if token == .metricValue {
                    // SwiftUI clamps positive baseline offsets for DINish's tall ascender.
                    // Correct the whole digit band and its unit alignment together.
                    let lift: CGFloat = 2
                    label.lineHeight(.exact(points: token.lineHeight))
                        .offset(y: -lift)
                        .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] - lift }
                } else {
                    label.lineHeight(.exact(points: token.lineHeight))
                        .baselineOffset(token.baselineOffset(scale: scale))
                }
            } else {
                label.lineSpacing(token.lineSpacing).padding(.vertical, token.halfLeading)
            }
        }
        .dsMetrics(line: token.lineHeight)
    }
}

struct DSLabel: View {
    private let value: String
    init(_ value: String) { self.value = value }
    var body: some View { Text(verbatim: value) }
}

extension View {
    func dsTextStyle(_ token: DSTypography.Token, color: Color = DSColor.Text.primary,
                     alignment: TextAlignment = .leading) -> some View {
        modifier(DSTextStyle(token: token, color: color, alignment: alignment))
    }
}
