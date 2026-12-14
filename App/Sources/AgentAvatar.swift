import SwiftUI

/// Built-in 3D companion presets displayed in the top-center of the AI chat window
/// inside a solid circular container above a Liquid Glass tag.
enum AgentAvatar: String, CaseIterable, Codable, Identifiable, Sendable {
    case moonstoneBear
    case warmCreamCat
    case mutedVioletSprite
    case chubbyAstronaut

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
        case .warmCreamCat: NSLocalizedString("小橘猫", comment: "")
        case .mutedVioletSprite: NSLocalizedString("泡泡精灵", comment: "")
        case .chubbyAstronaut: NSLocalizedString("宇航员", comment: "")
        }
    }

    /// Fractions of the circle diameter, tuned for each silhouette's ears, crest or helmet.
    fileprivate var portraitFraming: (scale: CGFloat, offsetY: CGFloat) {
        switch self {
        case .moonstoneBear: (1.74, 0.47)
        case .warmCreamCat: (1.62, 0.425)
        case .mutedVioletSprite: (1.46, 0.335)
        case .chubbyAstronaut: (1.77, 0.43)
        }
    }
}

/// A nil preset denotes the user's image. Switching back to a preset keeps that image available.
struct AgentAvatarSelection: Equatable, Sendable {
    static let customID = "custom"
    private(set) var preset: AgentAvatar?
    private(set) var custom: AgentAvatarImage?

    init(rawValue: String, custom: AgentAvatarImage?) {
        self.custom = custom
        preset = rawValue == Self.customID && custom != nil ? nil : AgentAvatar(rawValue: rawValue) ?? .moonstoneBear
    }

    var rawValue: String { preset?.rawValue ?? Self.customID }
    var title: String { preset?.title ?? NSLocalizedString("自定义形象", comment: "") }
    var count: Int { AgentAvatar.allCases.count + (custom == nil ? 0 : 1) }
    var index: Int { AgentAvatar.allCases.firstIndex { $0 == preset } ?? AgentAvatar.allCases.count }

    mutating func step(_ delta: Int) {
        let next = min(count - 1, max(0, index + delta))
        preset = next < AgentAvatar.allCases.count ? AgentAvatar.allCases[next] : nil
    }

    mutating func selectCustom(_ image: AgentAvatarImage) {
        custom = image
        preset = nil
    }

    mutating func removeCustom() {
        custom = nil
        if preset == nil { preset = .moonstoneBear }
    }

    private var artwork: Image {
        if let preset { return Image(preset.assetName) }
        if let custom { return Image(decorative: custom.image, scale: 1) }
        return Image(AgentAvatar.moonstoneBear.assetName)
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
                    avatar.fittedArtwork.padding(size * 0.03)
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
