import SwiftUI
import Theme

enum DSLauncherSizing {
    static let width = WindowMetrics.launcherWidth
    static let expanded: CGFloat = 480, search: CGFloat = 64, footer: CGFloat = 56
    static let section: CGFloat = 32, row: CGFloat = 40, icon: CGFloat = 24
    static let action: CGFloat = 36, answer: CGFloat = 124, gridRow: CGFloat = 70
    static let list: CGFloat = 272, iconGap: CGFloat = 10
    static let accessoryInset = DSSpacing.md, accessoryGap = DSSpacing.sm
    static let compactKey: CGFloat = 18, actionKey: CGFloat = 20
    static let labelGap: CGFloat = 6, checkbox: CGFloat = 16
    static let option: CGFloat = 36, fieldOption: CGFloat = 32
    static let pickerColumns = 6, pickerCell: CGFloat = 32, pickerGap: CGFloat = 6
    static let narrowDivider: CGFloat = 32, wideDivider: CGFloat = 120
    static let splitWidth = 2 * (width + 2 * DSSpacing.xl)
}

extension DSRadius {
    static let launcherWindow: CGFloat = 24
    static let launcherRow = lg
}

enum DSLauncherType {
    case search, title, form, subtitle, option, fieldOption, answer, tag, section, message
    var size: CGFloat {
        switch self {
        case .search: 18
        case .title: 14.5
        case .answer: 36
        case .form, .fieldOption, .option, .message: 14
        case .section: 12
        case .subtitle, .tag: 13
        }
    }
    var lineHeight: CGFloat { size + 8 }
    var weight: Font.Weight {
        switch self {
        case .tag, .section: .medium
        default: .regular
        }
    }
    @MainActor static let formBaseline: CGFloat = {
        let font = NSFont.systemFont(ofSize: form.size, weight: .regular)
        return (ceil(font.ascender) - (form.lineHeight + font.capHeight) / 2).rounded()
    }()
    @MainActor static let answerFont = DINish.bold(DSLauncherType.answer.size)
    @MainActor var font: Font {
        self == .answer ? Font(Self.answerFont) : .system(size: size, weight: weight)
    }
}

extension View {
    // Micro labels use the intrinsic glyph bounds, never the taller paragraph line box.
    func launcherMicroLabel(height: CGFloat) -> some View {
        lineLimit(1).fixedSize().frame(minWidth: height).frame(height: height, alignment: .center)
    }

    @ViewBuilder func launcherText(_ role: DSLauncherType) -> some View {
        if #available(macOS 26, *) {
            if role == .form {
                font(role.font).lineHeight(.exact(points: role.lineHeight)).baselineOffset(DSLauncherType.formBaseline)
            } else {
                font(role.font).lineHeight(.exact(points: role.lineHeight))
            }
        } else {
            font(role.font).frame(minHeight: role.lineHeight)
        }
    }
}
