import SwiftUI
import Theme

extension DSColor {
    enum AI {
        static func assistantFill(_ scheme: ColorScheme) -> Color {
            scheme == .dark ? .white.opacity(0.08) : .black.opacity(0.07)
        }
        static func userBase(_ scheme: ColorScheme) -> Color { SolidWindowPalette.userBubbleBase(scheme) }
        static func userTint(_ brand: BrandColor, _ scheme: ColorScheme) -> Color { brand.userBubbleTint(for: scheme) }
        static func codeFill(_ scheme: ColorScheme) -> Color { SolidWindowPalette.chatCodeBlock(scheme) }
        static let waitWarning = ThemeColor.kWarning
        static let diffAdded = ThemeColor.kTextPositive
        static let diffRemoved = ThemeColor.kTextNegative
        static let effortTrack = ThemeColor.kInteractionHover
        static func effortSheen(_ scheme: ColorScheme) -> Color { .white.opacity(scheme == .dark ? 0.16 : 0.22) }
        static func effortRim(_ scheme: ColorScheme) -> Color { .black.opacity(scheme == .dark ? 0.08 : 0.06) }
        static func effortDot(_ scheme: ColorScheme, hovered: Bool, covered: Bool, off: Bool) -> Color {
            if covered {
                if off { return ThemeColor.kTextSubtlest.color(for: scheme).opacity(hovered ? 0.72 : 0.45) }
                return SolidWindowPalette.actionForeground(scheme).opacity(hovered ? 1 : 0.78)
            }
            return scheme == .dark ? .white.opacity(hovered ? 0.50 : 0.26) : .black.opacity(hovered ? 0.42 : 0.20)
        }
        static let disabledSend = 0.35
    }
}

enum DSAIType: CGFloat {
    case body = 14
    var lineHeight: CGFloat { rawValue + 8 }
}

extension View {
    func dsAIThumbShadow(_ scheme: ColorScheme) -> some View {
        shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.16), radius: 3, y: 1)
    }
}

extension DSRadius {
    enum AI {
        static let composer = DSAISizing.composer / 2
        static let composerButton = DSRadius.concentric(outer: composer, inset: DSAISizing.toolbarInset)
        static let sideAction = DSRadius.md
        static let citation = DSRadius.sm
        static let bubble: CGFloat = 21.5, joined = DSRadius.xs
        static let field = DSRadius.lg, snapshot = DSRadius.lg
        static let toolbar = Capsule(style: .circular)
    }
}

enum DSAISizing {
    static let width: CGFloat = WindowMetrics.agentWidth, height: CGFloat = WindowMetrics.agentInitialSize.height
    static let chromeInset = GlassWindowLayout.edgeInset
    static let messagePadding = DSSpacing.xl
    static let header: CGFloat = 86, headerAction: CGFloat = 48
    static let headerControl = DSLauncherSizing.action
    static let citationHeight = DSSizing.tagHeight, citationInset = DSSpacing.tagInset
    static let avatar: CGFloat = 48, avatarInset: CGFloat = 10, nameplate: CGFloat = 26
    static let composer: CGFloat = 48, composerButton: CGFloat = 36
    static let toolbarInset = (composer - composerButton) / 2
    static let tool: CGFloat = 28, returnToBottom: CGFloat = 32
    static let typingDot: CGFloat = 5
    static let modelGap: CGFloat = 5, modelInset: CGFloat = 7, menu: CGFloat = 220
    static let trackInset: CGFloat = 12, thumbInset: CGFloat = 3, detent: CGFloat = 5
    static let track = menu - trackInset * 2, thumb = tool - thumbInset * 2
    static let previewInset = EdgeInsets(top: 11, leading: 14, bottom: 14, trailing: 14)
    static let column = width - messagePadding * 2
    static let composerWidth = width - chromeInset * 2
    static let assistantRail: CGFloat = 86, userRail: CGFloat = 58
    static let pane: CGFloat = 600, sceneBar: CGFloat = 40
}

enum DSAIMotion {
    static let frameInterval = 1.0 / 60
    static func typingDot(_ index: Int, time: Double?) -> (scale: CGFloat, y: CGFloat, opacity: Double) {
        let phase = (time ?? 0) * (2 * Double.pi / 1.15) - Double(index) * 0.85
        let wave: Double = time == nil ? 0.5 : (sin(phase) + 1) / 2
        return (CGFloat(0.8 + wave * 0.5), time == nil ? 0 : CGFloat(-wave * 2), 0.35 + wave * 0.65)
    }

    static let replayStep = Duration.milliseconds(34)
    static let snap = Animation.easeOut(duration: 0.14)
}
