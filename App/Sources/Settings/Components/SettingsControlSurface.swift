import SwiftUI
import Theme

extension EnvironmentValues {
    // Shared controls also appear in Launcher, chat and onboarding. Opt in at the Settings host.
    @Entry var settingsControlSurface: SettingsControlSurface? = nil
    @Entry var settingsRowsDimmed = false
}

enum SettingsControlSurface {
    case page, dialog, card

    func background(_ scheme: ColorScheme) -> Color {
        switch self {
        case .page: SolidWindowPalette.settingsWindowBackground(scheme)
        case .dialog: SolidWindowPalette.settingsDialogBackground(scheme)
        case .card: SolidWindowPalette.cardBackground(scheme)
        }
    }

    enum Role { case input, iconButton, inline }
    enum State { case idle, hovered, focused, error, disabled }

    struct Paint {
        let fill: Color
        let border: Color
        let width: CGFloat
    }

    // Each pair is the final opacity of the fill and its inner stroke, applied to opaque text ink.
    private func opacities(_ role: Role, _ state: State, dark: Bool) -> (fill: Double, border: Double) {
        let card = self == .card
        switch (role, state) {
        case (.inline, _): return dark ? (0.03, 0.50) : (0.015, 0.44)
        case (.input, .disabled):
            return dark ? (0.02, card ? 0.10 : 0.11) : (0.01, card ? 0.08 : 0.09)
        case (.input, .hovered):
            if card { return dark ? (0.05, 0.23) : (0.03, 0.18) }
            return dark ? (0.055, 0.24) : (0.035, 0.20)
        case (.input, _):
            if card { return dark ? (0.03, 0.16) : (0.015, 0.12) }
            return dark ? (0.035, 0.17) : (0.02, 0.14)
        case (.iconButton, .disabled):
            if card { return dark ? (0.02, 0.09) : (0.01, 0.07) }
            return dark ? (0.025, 0.10) : (0.015, 0.08)
        case (.iconButton, .hovered):
            if card { return dark ? (0.08, 0.20) : (0.05, 0.16) }
            return dark ? (0.08, 0.21) : (0.06, 0.17)
        case (.iconButton, _):
            if card { return dark ? (0.04, 0.13) : (0.02, 0.10) }
            return dark ? (0.05, 0.14) : (0.03, 0.11)
        }
    }

    func paint(_ role: Role, state: State, scheme: ColorScheme, scale: CGFloat,
               contrast: ColorSchemeContrast, reduceTransparency: Bool) -> Paint {
        let active = state == .focused || state == .error
        if role == .inline && !active { return Paint(fill: .clear, border: .clear, width: 0) }

        let dark = scheme == .dark
        let alpha = opacities(role, state, dark: dark)
        let ink = ThemeColor.kText.color(for: scheme, opaque: true)
        var width: CGFloat = active || scale < 2 ? 1 : 0.75
        var border = active ? (dark ? 0.50 : 0.44) : alpha.border
        if contrast == .increased {
            width = active ? 1.5 : 1
            switch state {
            case .disabled: border = 0.30
            case .idle: border = 0.45
            case .hovered: border = 0.55
            case .focused, .error: border = 0.70
            }
        }
        let opaque = reduceTransparency || contrast == .increased
        let fill = opaque ? SolidWindowPalette.opaqueComposite(ink, alpha: alpha.fill, over: background(scheme)) : ink.opacity(alpha.fill)
        let stroke = opaque ? SolidWindowPalette.opaqueComposite(ink, alpha: border, over: fill) : ink.opacity(border)
        return Paint(fill: fill, border: state == .error ? ThemeColor.kTextNegative.color(for: scheme) : stroke,
                     width: width)
    }
}

struct SettingsControlBezel: View {
    let surface: SettingsControlSurface
    let role: SettingsControlSurface.Role
    let radius: CGFloat
    let hovered: Bool
    var focused = false
    var error = false
    var loading = false
    var fill: Color?

    @Environment(\.isEnabled) private var enabled
    @Environment(\.settingsRowsDimmed) private var dimmed
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: SettingsControlSurface.State {
        if loading || dimmed { return .idle }
        if !enabled { return .disabled }
        if error { return .error }
        if focused { return .focused }
        return hovered ? .hovered : .idle
    }

    var body: some View {
        let paint = surface.paint(role, state: state, scheme: scheme, scale: scale,
                                  contrast: contrast, reduceTransparency: reduceTransparency)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(paint.width == 0 ? Color.clear : fill ?? paint.fill)
            .overlay { shape.strokeBorder(paint.border, lineWidth: paint.width) }
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: state)
    }
}

/// Shared by SwiftUI actions and the keyboard-equivalent NSButtons in editors.
enum SettingsActionPhase {
    case idle, hovered, pressed

    init(pressed: Bool, hovered: Bool) {
        self = pressed ? .pressed : hovered ? .hovered : .idle
    }

    func fill(_ scheme: ColorScheme, surface: SettingsControlSurface, opaque: Bool) -> Color {
        let dark = scheme == .dark
        let ink = dark ? Color.white : .black
        let alpha: Double = switch self {
        case .idle: dark ? 0.10 : 0.075
        case .hovered: dark ? 0.145 : 0.115
        case .pressed: dark ? 0.185 : 0.155
        }
        return opaque ? SolidWindowPalette.opaqueComposite(ink, alpha: alpha, over: surface.background(scheme))
                      : ink.opacity(alpha)
    }

    static func foreground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.90) : Color.primary.opacity(0.88)
    }
}
