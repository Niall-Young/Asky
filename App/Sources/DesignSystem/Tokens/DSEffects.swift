import SwiftUI

enum DSElevation {
    enum Level: String, CaseIterable {
        case none, subtle, card, menu, popover, floatingHUD
        fileprivate var radius: CGFloat {
            switch self {
            case .none: 0
            case .subtle: 1
            case .card: 4
            case .menu: 10
            case .popover: 16
            case .floatingHUD: 24
            }
        }
    }
}

enum DSBackdropBlur: String, CaseIterable {
    case edgeProgressive, subtleMaterial, liquidGlassControl, liquidGlassMenu, liquidGlassFloating
}

extension View {
    @ViewBuilder func dsElevation(_ level: DSElevation.Level) -> some View {
        if level == .none {
            self
        } else {
            let radius = level.radius
            shadow(color: DSColor.Overlay.shadow, radius: min(radius / 3, 3), y: 0.5)
                .shadow(color: DSColor.Overlay.shadow, radius: radius, y: radius / 2)
        }
    }

    @ViewBuilder func dsBackdropBlur<S: InsettableShape>(_ style: DSBackdropBlur, in shape: S) -> some View {
        switch style {
        case .edgeProgressive:
            overlay {
                ScrollEdgeBlurOverlay(spec: ScrollEdgeBlurSpec(topFadeEnd: 32, topMaxRadius: 8))
                    .clipShape(shape).allowsHitTesting(false)
            }
        case .subtleMaterial:
            background(.thinMaterial, in: shape)
        case .liquidGlassControl:
            nativeGlassBackground(in: shape, interactive: true, followsLiquidGlassSetting: true,
                                  fallbackBorderWidth: DSBorderWidth.thin)
        case .liquidGlassMenu, .liquidGlassFloating:
            nativeGlassBackground(in: shape, followsLiquidGlassSetting: true)
                .dsElevation(style == .liquidGlassMenu ? .menu : .floatingHUD)
        }
    }
}
