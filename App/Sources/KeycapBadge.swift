import SwiftUI
import Theme

/// A key has the same optical center whether it contains a MingCute vector or a text glyph.
struct KeycapBadge: View {
    enum Style {
        case standard, action, primaryAction
    }

    enum Size: CGFloat, CaseIterable {
        case compact = 18, standard = 20, recording = 34
        var height: CGFloat { rawValue }
        var radius: CGFloat { self == .recording ? 9 : 6 }
        var spacing: CGFloat { self == .compact ? 3 : 4 }
        var iconSize: CGFloat { self == .recording ? 19 : 12 }
        var fontSize: CGFloat { self == .recording ? 14 : 11 }

        func padding(_ text: String) -> CGFloat {
            if self == .recording { return text.count > 1 ? 8 : 0 }
            return text.count > 1 ? 5 : 3
        }

        func width(of token: LauncherShortcutToken) -> CGFloat {
            guard case .text(let text) = token else { return height }
            let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            return max(height, ceil(width) + 2 * padding(text))
        }
    }

    let token: LauncherShortcutToken
    let size: Size
    let style: Style
    private var leadingIcon: String?
    var rejected = false
    @Environment(\.colorScheme) private var scheme

    init(token: LauncherShortcutToken, size: Size, style: Style = .standard, leadingIcon: String? = nil) {
        self.token = token
        self.size = size
        self.style = style
        self.leadingIcon = leadingIcon
    }

    init(key: String, size: Size, rejected: Bool = false) {
        self.init(token: LauncherActionKeyCap.tokens(for: key).first ?? .text(key), size: size)
        self.rejected = rejected
    }

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: size.radius, style: .continuous)
        let ink = (rejected ? ThemeColor.kTextNegative : ThemeColor.kTextSubtle).color(for: scheme)
        let tint = rejected ? ink : (dark ? Color.white : Color.black)
        Group {
            switch token {
            case .icon(let symbol):
                Image(mingCute: symbol, size: size.iconSize)
            case .text(let label):
                HStack(spacing: size.spacing) {
                    if let leadingIcon {
                        Image(mingCute: leadingIcon, size: size.iconSize)
                            .accessibilityHidden(true)
                    }
                    Text(label)
                        .font(.system(size: size.fontSize, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, size.padding(label))
                .offset(y: size == .recording ? -0.5 : 0)
            }
        }
        .foregroundStyle(ink)
        .frame(minWidth: size.height)
        .frame(height: size.height)
        .background(style == .standard ? tint.opacity(dark ? 0.08 : 0.045) : .clear, in: shape)
        .overlay {
            switch style {
            case .standard:
                shape.strokeBorder(tint.opacity(rejected ? 0.5 : dark ? 0.18 : 0.13), lineWidth: 0.5)
            case .action, .primaryAction:
                let opacity = dark ? (style == .primaryAction ? 0.24 : 0.18) : 0.14
                shape.strokeBorder(tint.opacity(opacity), lineWidth: 0.75)
            }
        }
    }
}
