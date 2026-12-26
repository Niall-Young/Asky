import SwiftUI
import Theme

enum VoiceGlowStyle: String, CaseIterable, Codable, Sendable {
    case aurora, prism, plume, amber, mist

    var title: String {
        switch self {
        case .aurora: L10n.text("极光流幕")
        case .prism: L10n.text("液态棱镜")
        case .plume: L10n.text("竖向光羽")
        case .amber: L10n.text("晨曦暖金")
        case .mist: L10n.text("冰川银雾")
        }
    }

    /// Shared by the Metal renderer, the reduced-motion canvas and the settings swatches.
    struct Profile {
        let left: SIMD4<Float>
        let center: SIMD4<Float>
        let right: SIMD4<Float>
        let width: Float
        let rise: Float
        let speed: Float
        let shafts: Int
    }

    var profile: Profile {
        switch self {
        case .aurora:
            .init(left: [0.73, 0.38, 1, 1], center: [0.38, 0.48, 1, 1], right: [0.12, 0.89, 1, 1],
                  width: 0.135, rise: 0.54, speed: 0.86, shafts: 9)
        case .prism:
            .init(left: [0.14, 0.81, 1, 1], center: [0.89, 0.24, 0.97, 1], right: [1, 0.47, 0.35, 1],
                  width: 0.108, rise: 0.61, speed: 1.28, shafts: 11)
        case .plume:
            .init(left: [0.08, 0.95, 0.93, 1], center: [0.16, 0.67, 1, 1], right: [0.24, 0.33, 1, 1],
                  width: 0.042, rise: 0.75, speed: 1.05, shafts: 17)
        case .amber:
            .init(left: [1, 0.39, 0.14, 1], center: [1, 0.76, 0.27, 1], right: [1, 0.47, 0.22, 1],
                  width: 0.22, rise: 0.45, speed: 0.56, shafts: 7)
        case .mist:
            .init(left: [0.52, 0.69, 0.88, 1], center: [0.88, 0.96, 1, 1], right: [0.66, 0.77, 0.93, 1],
                  width: 0.32, rise: 0.36, speed: 0.4, shafts: 5)
        }
    }

    static func color(_ rgb: SIMD4<Float>) -> Color {
        let channels = SIMD4<UInt32>((rgb * 255).rounded(.toNearestOrEven))
        return RGBA(hex: channels.x << 16 | channels.y << 8 | channels.z, alpha: Double(rgb.w)).color
    }

    var tint: Color { Self.color(profile.center) }
}

struct VoiceGlowPicker: View {
    @Binding var selection: VoiceGlowStyle
    @State private var hovered: VoiceGlowStyle?

    var body: some View {
        LabeledContent {
            HStack(spacing: 5) {
                ForEach(VoiceGlowStyle.allCases, id: \.self) { style in
                    let selected = selection == style
                    Button { selection = style } label: {
                        VoiceGlowFallback(sample: .preview, style: style, phase: 3.5)
                            .frame(width: 42, height: 24)
                            .background(RGBA(hex: 0x161725, alpha: 1).color)
                            .clipShape(Capsule(style: .circular))
                            .padding(3)
                            .overlay {
                                Capsule(style: .circular).strokeBorder(ThemeColor.kText, lineWidth: 1.5)
                                    .opacity(selected ? 0.86 : (hovered == style ? 0.35 : 0))
                            }
                            .contentShape(Capsule(style: .circular))
                    }
                    .buttonStyle(.pressScale)
                    .onHover { isOver in
                        if isOver { hovered = style }
                        else if hovered == style { hovered = nil }
                    }
                    .help(style.title)
                    .accessibilityLabel(style.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .fixedSize()
        } label: {
            SettingsRowLabel(title: L10n.text("语音光效"), subtitle: selection.title)
        }
    }
}

private extension VoiceEnvelopeSample {
    static let preview = Self(rms: 0.87, bands: SIMD8(0.58, 0.95, 0.63, 0.85, 0.48, 0, 0, 0))
}
