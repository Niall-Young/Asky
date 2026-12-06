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
        let baseStops: [Gradient.Stop]
        let shimmerEdge: Color
        let shimmerCore: Color
    }

    /// Deep cosmic base and chromatic shimmer pulse used by the max reasoning effort slider track.
    var starlightPalette: StarlightPalette {
        switch self {
        case .purple:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x1447E0), location: 0.00),
                    .init(color: Self.color(0x373CEB), location: 0.34),
                    .init(color: Self.color(0x6C4BF2), location: 0.72),
                    .init(color: Self.color(0x6345EB), location: 1.00),
                ],
                shimmerEdge: Self.color(0xA66BFF),
                shimmerCore: Self.color(0xD4A8FF)
            )
        case .blue:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x0D33B3), location: 0.00),
                    .init(color: Self.color(0x1956E0), location: 0.36),
                    .init(color: Self.color(0x2B73F5), location: 0.74),
                    .init(color: Self.color(0x2362EB), location: 1.00),
                ],
                shimmerEdge: Self.color(0x52B2FF),
                shimmerCore: Self.color(0xA3DCFF)
            )
        case .green:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x0B5E52), location: 0.00),
                    .init(color: Self.color(0x148262), location: 0.36),
                    .init(color: Self.color(0x20A676), location: 0.74),
                    .init(color: Self.color(0x1A9468), location: 1.00),
                ],
                shimmerEdge: Self.color(0x52E6A8),
                shimmerCore: Self.color(0xA6FAD4)
            )
        case .red:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x8F1B3B), location: 0.00),
                    .init(color: Self.color(0xC22D42), location: 0.36),
                    .init(color: Self.color(0xDB4250), location: 0.74),
                    .init(color: Self.color(0xCC3546), location: 1.00),
                ],
                shimmerEdge: Self.color(0xFF7A85),
                shimmerCore: Self.color(0xFFB8BF)
            )
        case .pink:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x4E24B8), location: 0.00),
                    .init(color: Self.color(0x9E3199), location: 0.36),
                    .init(color: Self.color(0xCC449C), location: 0.74),
                    .init(color: Self.color(0xBD3A94), location: 1.00),
                ],
                shimmerEdge: Self.color(0xFF7EC9),
                shimmerCore: Self.color(0xFFC2E6)
            )
        case .orange:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0xA63410), location: 0.00),
                    .init(color: Self.color(0xD45A18), location: 0.36),
                    .init(color: Self.color(0xEB7724), location: 0.74),
                    .init(color: Self.color(0xDE681C), location: 1.00),
                ],
                shimmerEdge: Self.color(0xFFB55C),
                shimmerCore: Self.color(0xFFE0A8)
            )
        case .yellow:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0xA85F08), location: 0.00),
                    .init(color: Self.color(0xCC8910), location: 0.36),
                    .init(color: Self.color(0xE0A51C), location: 0.74),
                    .init(color: Self.color(0xD49614), location: 1.00),
                ],
                shimmerEdge: Self.color(0xFFDA66),
                shimmerCore: Self.color(0xFFF0B3)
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
