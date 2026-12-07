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
        let auroraA: Color
        let auroraB: Color
        let sheenTint: Color
        let sparkTint: Color
    }

    /// Deep jewel-toned base, drifting aurora, and optical sheen used by the max reasoning effort slider track.
    var starlightPalette: StarlightPalette {
        switch self {
        case .purple:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x19154A), location: 0.00),
                    .init(color: Self.color(0x2E2285), location: 0.32),
                    .init(color: Self.color(0x5332C2), location: 0.68),
                    .init(color: Self.color(0x6E44E6), location: 1.00),
                ],
                auroraA: Self.color(0x3D8BFF),
                auroraB: Self.color(0xC76BFF),
                sheenTint: Self.color(0xE3CCFF),
                sparkTint: Self.color(0xD6B8FF)
            )
        case .blue:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x0A1F5C), location: 0.00),
                    .init(color: Self.color(0x123C9E), location: 0.34),
                    .init(color: Self.color(0x1D60D6), location: 0.70),
                    .init(color: Self.color(0x2B7CF0), location: 1.00),
                ],
                auroraA: Self.color(0x36D1FF),
                auroraB: Self.color(0x6B78FF),
                sheenTint: Self.color(0xCFEAFF),
                sparkTint: Self.color(0xB3E2FF)
            )
        case .green:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x073632), location: 0.00),
                    .init(color: Self.color(0x0E5E4F), location: 0.34),
                    .init(color: Self.color(0x178767), location: 0.70),
                    .init(color: Self.color(0x1FA67A), location: 1.00),
                ],
                auroraA: Self.color(0x38E8C6),
                auroraB: Self.color(0x5CF29B),
                sheenTint: Self.color(0xCFFCE8),
                sparkTint: Self.color(0xB0FAD9)
            )
        case .red:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x4F0E24), location: 0.00),
                    .init(color: Self.color(0x8A1A36), location: 0.34),
                    .init(color: Self.color(0xBD2B44), location: 0.70),
                    .init(color: Self.color(0xD63E52), location: 1.00),
                ],
                auroraA: Self.color(0xFF6B78),
                auroraB: Self.color(0xFF5CA8),
                sheenTint: Self.color(0xFFD4DA),
                sparkTint: Self.color(0xFFBCC7)
            )
        case .pink:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x381366), location: 0.00),
                    .init(color: Self.color(0x751F7D), location: 0.34),
                    .init(color: Self.color(0xB02E91), location: 0.70),
                    .init(color: Self.color(0xCC3FA0), location: 1.00),
                ],
                auroraA: Self.color(0xFF6BC2),
                auroraB: Self.color(0xA66BFF),
                sheenTint: Self.color(0xFFD6F0),
                sparkTint: Self.color(0xFFC2EB)
            )
        case .orange:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x591B08), location: 0.00),
                    .init(color: Self.color(0x993510), location: 0.34),
                    .init(color: Self.color(0xCC5518), location: 0.70),
                    .init(color: Self.color(0xE67122), location: 1.00),
                ],
                auroraA: Self.color(0xFFBB4A),
                auroraB: Self.color(0xFF7547),
                sheenTint: Self.color(0xFFE8C4),
                sparkTint: Self.color(0xFFDCA6)
            )
        case .yellow:
            return StarlightPalette(
                baseStops: [
                    .init(color: Self.color(0x593205), location: 0.00),
                    .init(color: Self.color(0x945B0A), location: 0.34),
                    .init(color: Self.color(0xC28212), location: 0.70),
                    .init(color: Self.color(0xDB9E1E), location: 1.00),
                ],
                auroraA: Self.color(0xFFE066),
                auroraB: Self.color(0xFFAA3B),
                sheenTint: Self.color(0xFFF5CC),
                sparkTint: Self.color(0xFFECB3)
            )
        }
    }

    struct DitherPalette: Sendable {
        struct RGB: Sendable {
            let r: Double
            let g: Double
            let b: Double

            init(hex: UInt32) {
                self.r = Double((hex >> 16) & 0xFF) / 255
                self.g = Double((hex >> 8) & 0xFF) / 255
                self.b = Double(hex & 0xFF) / 255
            }

            init(r: Double, g: Double, b: Double) {
                self.r = r
                self.g = g
                self.b = b
            }

            func interpolated(to other: RGB, t: Double) -> RGB {
                let u = min(max(t, 0), 1)
                return RGB(
                    r: r + (other.r - r) * u,
                    g: g + (other.g - g) * u,
                    b: b + (other.b - b) * u
                )
            }

            func color(opacity: Double = 1) -> Color {
                Color(.sRGB, red: r, green: g, blue: b, opacity: opacity)
            }
        }

        /// Luminous warm/analogous edge highlight (upper-left / crest of the dither dome).
        let highlight: RGB
        /// Primary brand hue (center of the dither dome).
        let primary: RGB
        /// Deeper resonant companion hue (lower-right / base of the dither dome).
        let deep: RGB

        /// Smoothly blends across the 3-tone chromatic gradient for a normalized parameter in `0...1`.
        func color(at t: Double, opacity: Double) -> Color {
            let clamped = min(max(t, 0), 1)
            let rgb: RGB
            if clamped < 0.5 {
                rgb = highlight.interpolated(to: primary, t: clamped * 2)
            } else {
                rgb = primary.interpolated(to: deep, t: (clamped - 0.5) * 2)
            }
            return rgb.color(opacity: opacity)
        }
    }

    /// Three-tone chromatic palette for the empty-chat composer dither backdrop, calibrated
    /// separately for dark and light canvases so every brand hue feels atmospheric and crisp.
    func ditherPalette(for scheme: ColorScheme) -> DitherPalette {
        switch (self, scheme == .dark) {
        case (.purple, true):
            return DitherPalette(highlight: .init(hex: 0xD95CEB), primary: .init(hex: 0x8F6BFF), deep: .init(hex: 0x4563F2))
        case (.purple, false):
            return DitherPalette(highlight: .init(hex: 0xBA48D6), primary: .init(hex: 0x6A4FE0), deep: .init(hex: 0x4663E6))

        case (.blue, true):
            return DitherPalette(highlight: .init(hex: 0x4DD0F5), primary: .init(hex: 0x5B9BFF), deep: .init(hex: 0x4361EE))
        case (.blue, false):
            return DitherPalette(highlight: .init(hex: 0x26A3D9), primary: .init(hex: 0x2F6FEB), deep: .init(hex: 0x4259DB))

        case (.green, true):
            return DitherPalette(highlight: .init(hex: 0x45E6B8), primary: .init(hex: 0x4CC97F), deep: .init(hex: 0x219E94))
        case (.green, false):
            return DitherPalette(highlight: .init(hex: 0x1DB88A), primary: .init(hex: 0x23A15A), deep: .init(hex: 0x17857C))

        case (.red, true):
            return DitherPalette(highlight: .init(hex: 0xFF828F), primary: .init(hex: 0xFF6B60), deep: .init(hex: 0xE03E72))
        case (.red, false):
            return DitherPalette(highlight: .init(hex: 0xEB5E6B), primary: .init(hex: 0xE0453A), deep: .init(hex: 0xC93464))

        case (.pink, true):
            return DitherPalette(highlight: .init(hex: 0xFF94CC), primary: .init(hex: 0xF47BB4), deep: .init(hex: 0xA261F5))
        case (.pink, false):
            return DitherPalette(highlight: .init(hex: 0xEB6AA8), primary: .init(hex: 0xDE4A90), deep: .init(hex: 0x8750D9))

        case (.orange, true):
            return DitherPalette(highlight: .init(hex: 0xFFC252), primary: .init(hex: 0xFF9A45), deep: .init(hex: 0xF05E43))
        case (.orange, false):
            return DitherPalette(highlight: .init(hex: 0xE89B24), primary: .init(hex: 0xEB7A1F), deep: .init(hex: 0xDB5537))

        case (.yellow, true):
            return DitherPalette(highlight: .init(hex: 0xFFE26B), primary: .init(hex: 0xF2C33D), deep: .init(hex: 0xEB9426))
        case (.yellow, false):
            return DitherPalette(highlight: .init(hex: 0xD9AE1C), primary: .init(hex: 0xD49900), deep: .init(hex: 0xD67A18))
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
