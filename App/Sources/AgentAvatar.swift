import SwiftUI

/// Built-in 3D companion presets displayed in the top-center of the AI chat window
/// inside a solid circular container above the Asky tag.
enum AgentAvatar: String, CaseIterable, Codable, Identifiable, Sendable {
    case moonstoneBear
    case warmCreamCat
    case mutedVioletSprite
    case chubbyAstronaut

    static let defaultPreset: AgentAvatar = .chubbyAstronaut

    var id: String { rawValue }

    var assetName: String {
        switch self {
        case .moonstoneBear: "AgentAvatarMoonstoneBear"
        case .warmCreamCat: "AgentAvatarWarmCreamCat"
        case .mutedVioletSprite: "AgentAvatarMutedVioletSprite"
        case .chubbyAstronaut: "AgentAvatarChubbyAstronaut"
        }
    }

    var title: String {
        switch self {
        case .moonstoneBear: NSLocalizedString("月光小熊", comment: "")
        case .warmCreamCat: NSLocalizedString("小狐狸", comment: "")
        case .mutedVioletSprite: NSLocalizedString("小精灵", comment: "")
        case .chubbyAstronaut: NSLocalizedString("宇航员", comment: "")
        }
    }

    /// Fractions of the circle diameter, tuned for each silhouette's ears, crest or helmet.
    fileprivate var portraitFraming: (scale: CGFloat, offsetY: CGFloat) {
        switch self {
        case .moonstoneBear: (1.18, 0.21)
        case .warmCreamCat: (1.30, 0.24)
        case .mutedVioletSprite: (1.40, 0.24)
        case .chubbyAstronaut: (1.42, 0.265)
        }
    }
}

/// A nil preset displays the selected upload. Keep the last upload when switching to a preset.
struct AgentAvatarSelection: Equatable, Sendable {
    static let customID = "custom"
    private(set) var preset: AgentAvatar?
    let custom: AgentAvatarImage?

    init(rawValue: String, custom: AgentAvatarImage?) {
        self.custom = custom
        preset = rawValue == Self.customID && custom != nil ? nil : AgentAvatar(rawValue: rawValue) ?? .defaultPreset
    }

    var rawValue: String { preset?.rawValue ?? Self.customID }
    var title: String { preset?.title ?? NSLocalizedString("自定义伙伴", comment: "") }

    mutating func select(_ preset: AgentAvatar) {
        self.preset = preset
    }

    private var artwork: Image {
        if let preset { return Image(preset.assetName) }
        if let custom { return Image(decorative: custom.image, scale: 1) }
        return Image(AgentAvatar.defaultPreset.assetName)
    }

    var fittedArtwork: some View {
        artwork.resizable().interpolation(.high).scaledToFit()
    }
}

/// Frame the transparent presets from the chest up. Custom images keep their own composition.
struct AgentAvatarPortrait: View {
    let avatar: AgentAvatarSelection
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Circle()
            .fill(SolidWindowPalette.agentAvatarBackdrop(colorScheme))
            .frame(width: size, height: size)
            .overlay {
                if let framing = avatar.preset?.portraitFraming {
                    let side = size * framing.scale
                    avatar.fittedArtwork
                        .frame(width: side, height: side)
                        .offset(y: size * framing.offsetY)
                } else {
                    avatar.fittedArtwork
                }
            }
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(
                        SolidWindowPalette.agentAvatarBorder(colorScheme, contrast: contrast),
                        lineWidth: contrast == .increased ? 1 : 0.75
                    )
            }
    }
}
