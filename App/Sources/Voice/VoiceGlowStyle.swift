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

    /// Shared by the Metal renderer, the reduced-motion canvas and the static settings preview.
    struct Profile {
        var left: SIMD4<Float>
        var center: SIMD4<Float>
        var right: SIMD4<Float>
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

    var body: some View {
        VStack(spacing: SettingsMetrics.rowSpacing) {
            LabeledContent(L10n.text("语音光效")) {
                SettingsChoice(selection: $selection, options: VoiceGlowStyle.allCases.map { ($0, $0.title) })
                    .fixedSize()
            }
            VoiceGlowPreview(style: selection)
        }
    }
}

struct VoiceGlowPreview: View {
    let style: VoiceGlowStyle
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    // A fixed peak frame, independent of the live audio stream and rendering clock.
    private static let peak = VoiceEnvelopeSample(rms: 0.95, bands: SIMD8(0.72, 0.98, 0.78, 0.95, 0.66, 0, 0, 0))

    private var glowProfile: VoiceGlowStyle.Profile {
        var profile = style.profile
        if scheme == .light && style == .mist {
            // Keep the silver-blue haze distinct from the white ground and the white crest.
            profile.left = [0.38, 0.59, 0.83, 1]
            profile.center = [0.65, 0.83, 0.98, 1]
            profile.right = [0.52, 0.64, 0.87, 1]
        }
        return profile
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SettingsMetrics.cardCornerRadius, style: .continuous)
        let dark = scheme == .dark
        let sky = RGBA(hex: dark ? 0x10111E : 0xFFFFFF, alpha: 1).color
        let horizon = RGBA(hex: dark ? 0x191D34 : 0xF4F7FE, alpha: 1).color
        let rim = RGBA(hex: dark ? 0xD1DCFF : 0x6582BC, alpha: dark ? 0.15 : 0.19).color
        VoiceGlowFallback(sample: Self.peak, profile: glowProfile, phase: 3.5)
            .frame(maxWidth: .infinity)
            .frame(height: 112)
            .background(LinearGradient(colors: [sky, horizon], startPoint: .top, endPoint: .bottom))
            .overlay {
                VoiceCaptionText(text: L10n.text("帮我整理明天的日程"), style: style, fontSize: 18)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 32)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(rim, lineWidth: 1 / displayScale) }
            .accessibilityHidden(true)
    }
}
