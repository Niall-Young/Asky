import SwiftUI
import Theme

struct SettingsIllustrationCard: View {
    let assetName: String
    let title: String
    let selected: Bool
    var showsCaption = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var borderColor: Color {
        if selected {
            return SolidWindowPalette.actionFill(scheme).opacity(contrast == .increased ? 1 : 0.85)
        }
        if hovered {
            return SettingsPalette.focusBorder(scheme, contrast: contrast)
        }
        return ThemeColor.kBorder.color(for: scheme)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(assetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 138, height: 84)
                    .grayscale(selected ? 0 : 1)
                    .contrast(selected ? 1 : 0.55)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .inset(by: scheme == .light && (selected || hovered) ? -3 : 0)
                            .strokeBorder(borderColor, lineWidth: selected ? (contrast == .increased ? 2 : 1.5) : 1)
                    }
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.08), radius: selected ? 6 : 3, y: 2)
                    .contentShape(Rectangle())
                if showsCaption {
                    Text(title)
                        .font(.system(size: 12))
                        .foregroundStyle(selected ? ThemeColor.kText : ThemeColor.kTextSubtle)
                }
            }
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
