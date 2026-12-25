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

    /// Pastel variant for tag rings and pills: keeps the hue but lifts it toward white.
    func softened(for scheme: ColorScheme, amount: Double = 0.3) -> Color {
        let base = scheme == .dark ? hex.dark : hex.light
        func channel(_ shift: UInt32) -> Double {
            let value = Double((base >> shift) & 0xFF)
            return (value + (255 - value) * amount) / 255
        }
        return Color(.sRGB, red: channel(16), green: channel(8), blue: channel(0), opacity: 1)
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
    @State private var hovered: BrandColor?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            ForEach(BrandColor.allCases, id: \.self) { item in
                let selected = item == selection
                let showHover = enabled && hovered == item && !selected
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
                            Circle().strokeBorder(
                                item.color(for: scheme).opacity(selected ? 0.9 : (showHover ? 0.45 : 0)),
                                lineWidth: 1.5
                            )
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showHover)
                        .contentShape(Circle())
                }
                .buttonStyle(.pressScale)
                .onHover { over in
                    if over {
                        hovered = item
                    } else if hovered == item {
                        hovered = nil
                    }
                }
                .focusable(false)
                .help(NSLocalizedString(item.title, comment: ""))
                .accessibilityLabel(NSLocalizedString(item.title, comment: ""))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("brand-color-" + item.rawValue)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selection)
    }
}
