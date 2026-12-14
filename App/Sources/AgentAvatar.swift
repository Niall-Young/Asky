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
        case .warmCreamCat: NSLocalizedString("奶油小猫", comment: "")
        case .mutedVioletSprite: NSLocalizedString("雾紫精灵", comment: "")
        case .chubbyAstronaut: NSLocalizedString("宇航员", comment: "")
        }
    }

    func backdropColor(for scheme: ColorScheme) -> Color {
        SolidWindowPalette.agentAvatarBackdrop(self, scheme: scheme)
    }
}

/// Circular upper-body bust container for a transparent-background `AgentAvatar` artwork
/// resting over a solid color circle fill.
struct AgentAvatarPortrait: View {
    let avatar: AgentAvatar
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let artworkSize = size * 1.18
        ZStack {
            Circle()
                .fill(avatar.backdropColor(for: colorScheme))
            Image(avatar.assetName)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: artworkSize, height: artworkSize)
                .offset(y: size * 0.14)
        }
        .frame(width: size, height: size)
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
