import AppKit
import SwiftUI

/// User-selectable brand accent. Purple is the default; every hue keeps a deeper light-mode
/// value and a brighter dark-mode value so filled controls stay legible on both surfaces.
enum BrandColor: String, CaseIterable, Codable, Sendable {
    case purple, blue, green, red, pink, orange, yellow

    var title: String {
        switch self {
        case .purple: "紫色"
        case .blue: "蓝色"
        case .green: "绿色"
        case .red: "红色"
        case .pink: "粉色"
        case .orange: "橙色"
        case .yellow: "黄色"
        }
    }

    private var hex: (light: UInt32, dark: UInt32) {
        switch self {
        case .purple: (0x6A4FE0, 0x9580F5)
        case .blue: (0x2F6FEB, 0x5B9BFF)
        case .green: (0x23A15A, 0x4CC97F)
        case .red: (0xE0453A, 0xFF6B60)
        case .pink: (0xDE4A90, 0xF47BB4)
        case .orange: (0xEB7A1F, 0xFF9A45)
        case .yellow: (0xE0A800, 0xF2C33D)
        }
    }

    func color(for scheme: ColorScheme) -> Color {
        Self.color(scheme == .dark ? hex.dark : hex.light)
    }

    /// Appearance-adaptive tint for places that do not read the color scheme themselves.
    var tint: Color { Color(nsColor: nsColor) }

    var nsColor: NSColor {
        let hex = hex
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return Self.nsColor(dark ? hex.dark : hex.light)
        }
    }

    /// Text and glyph color drawn on top of a filled brand surface.
    func foreground(for scheme: ColorScheme) -> Color {
        self == .yellow ? Color(.sRGB, red: 0.16, green: 0.12, blue: 0.02, opacity: 0.92) : .white
    }

    /// A hint of the brand hue sits over the neutral user-message surface.
    func userBubbleTint(for scheme: ColorScheme) -> Color {
        color(for: scheme).opacity(scheme == .dark ? 0.16 : 0.08)
    }

    struct StarlightPalette {
        let stops: [Gradient.Stop]
        let primaryGlow: Color
        let secondaryGlow: Color
    }

    /// Multi-stop cosmic nebula gradient used by the max reasoning effort slider track.
    var starlightPalette: StarlightPalette {
        switch self {
        case .purple:
            return StarlightPalette(
                stops: [
                    .init(color: Self.color(0x174CE6), location: 0.00),
                    .init(color: Self.color(0x4745F0), location: 0.24),
                    .init(color: Self.color(0xA66BFC), location: 0.55),
                    .init(color: Self.color(0x9163FA), location: 0.80),
                    .init(color: Self.color(0x7D54F5), location: 1.00),
                ],
                primaryGlow: Self.color(0xC78AFF),
                secondaryGlow: Self.color(0x3D7AFF)
            )
        case .blue:
            return StarlightPalette(
                stops: [
                    .init(color: Self.color(0x0F38BD), location: 0.00),
                    .init(color: Self.color(0x2166F0), location: 0.28),
                    .init(color: Self.color(0x4FA8FF), location: 0.58),
                    .init(color: Self.color(0x3882F7), location: 1.00),
                ],
                primaryGlow: Self.color(0x8AD1FF),
                secondaryGlow: Self.color(0x3370FF)
            )
        case .green:
            return StarlightPalette(
                stops: [
                    .init(color: Self.color(0x0D6B5C), location: 0.00),
                    .init(color: Self.color(0x1A9970), location: 0.28),
                    .init(color: Self.color(0x4DD99C), location: 0.58),
                    .init(color: Self.color(0x29B37A), location: 1.00),
                ],
                primaryGlow: Self.color(0x85F2BF),
                secondaryGlow: Self.color(0x1FA394)
            )
        case .red:
            return StarlightPalette(
                stops: [
                    .init(color: Self.color(0x9E1F42), location: 0.00),
                    .init(color: Self.color(0xD9384A), location: 0.28),
                    .init(color: Self.color(0xFF707A), location: 0.58),
                    .init(color: Self.color(0xE64557), location: 1.00),
                ],
                primaryGlow: Self.color(0xFF9EA3),
                secondaryGlow: Self.color(0xCC2E6B)
            )
        case .pink:
            return StarlightPalette(
                stops: [
                    .init(color: Self.color(0x592BC7), location: 0.00),
                    .init(color: Self.color(0xBA3DA8), location: 0.28),
                    .init(color: Self.color(0xF77AC2), location: 0.58),
                    .init(color: Self.color(0xD957A6), location: 1.00),
                ],
                primaryGlow: Self.color(0xFFA8DB),
                secondaryGlow: Self.color(0x8A4DF0)
            )
        case .orange:
            return StarlightPalette(
                stops: [
                    .init(color: Self.color(0xB53B14), location: 0.00),
                    .init(color: Self.color(0xE66B1F), location: 0.28),
                    .init(color: Self.color(0xFFB052), location: 0.58),
                    .init(color: Self.color(0xF0802B), location: 1.00),
                ],
                primaryGlow: Self.color(0xFFD185),
                secondaryGlow: Self.color(0xEB522E)
            )
        case .yellow:
            return StarlightPalette(
                stops: [
                    .init(color: Self.color(0xB86B0A), location: 0.00),
                    .init(color: Self.color(0xDE9914), location: 0.28),
                    .init(color: Self.color(0xFFD65E), location: 0.58),
                    .init(color: Self.color(0xE8B324), location: 1.00),
                ],
                primaryGlow: Self.color(0xFFEB94),
                secondaryGlow: Self.color(0xE6851A)
            )
        }
    }

    private static func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 0xFF) / 255,
              green: Double((rgb >> 8) & 0xFF) / 255,
              blue: Double(rgb & 0xFF) / 255, opacity: 1)
    }

    private static func nsColor(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

/// Live brand selection shared by static palette helpers; reading it inside a view body
/// registers Observation tracking, so every surface repaints when the preference changes.
@MainActor @Observable final class BrandTheme {
    static let shared = BrandTheme()
    var color: BrandColor = .purple
}

/// Row of brand swatches for Settings; the selected hue carries a ring and a checkmark.
struct BrandColorPicker: View {
    @Binding var selection: BrandColor
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            ForEach(BrandColor.allCases, id: \.self) { item in
                let selected = item == selection
                Button { selection = item } label: {
                    Circle()
                        .fill(item.color(for: scheme))
                        .overlay {
                            Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.5).blendMode(.plusLighter)
                        }
                        .overlay {
                            if selected {
                                Image(mingCute: "checkmark", size: 11)
                                    .foregroundStyle(item.foreground(for: scheme))
                            }
                        }
                        .frame(width: 18, height: 18)
                        .padding(3)
                        .overlay {
                            Circle().strokeBorder(item.color(for: scheme).opacity(selected ? 0.9 : 0), lineWidth: 1.5)
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.pressless)
                .focusable(false)
                .help(NSLocalizedString(item.title, comment: ""))
                .accessibilityLabel(NSLocalizedString(item.title, comment: ""))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("brand-color-" + item.rawValue)
            }
        }
        .animation(.easeOut(duration: 0.12), value: selection)
    }
}
