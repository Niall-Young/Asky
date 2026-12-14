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
        let next = (index + delta + count) % count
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

    var artwork: Image {
        if let preset { return Image(preset.assetName) }
        if let custom { return Image(decorative: custom.image, scale: 1) }
        return Image(AgentAvatar.moonstoneBear.assetName)
    }

    func backdropColor(for scheme: ColorScheme) -> Color {
        preset?.backdropColor(for: scheme) ?? SolidWindowPalette.separator(scheme)
    }
}

/// Circular upper-body bust container for a transparent-background `AgentAvatar` artwork
/// resting over a solid color circle fill.
struct AgentAvatarPortrait: View {
    let avatar: AgentAvatarSelection
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let artworkSize = size * (avatar.preset == nil ? 0.94 : 1.18)
        ZStack {
            Circle()
                .fill(avatar.backdropColor(for: colorScheme))
            avatar.artwork
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: artworkSize, height: artworkSize)
                .offset(y: avatar.preset == nil ? 0 : size * 0.14)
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
