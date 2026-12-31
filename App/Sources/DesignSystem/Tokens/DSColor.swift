import SwiftUI

/// Resolve through the host's appearance, including two schemes inside one window.
enum DSColor {
    private static func srgb(_ rgb: UInt32, alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }

    private static func pair(_ light: UInt32, _ dark: UInt32, _ day: CGFloat = 1, _ night: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let dim = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return srgb(dim ? dark : light, alpha: dim ? night : day)
        })
    }

    private static func neutral(_ day: CGFloat, _ night: CGFloat) -> Color {
        pair(0, 0xffffff, day, night)
    }

    private static func ink(_ strength: CGFloat) -> Color {
        pair(0x0e0f11, 0xffffff, strength, strength)
    }

    enum Text {
        static let launcherLabel = pair(0x515153, 0xc0c0c1)
        static let primary = ink(0.90), secondary = ink(0.70), tertiary = ink(0.60)
        static let quaternary = ink(0.50), disabled = ink(0.30)
        static let placeholder = neutral(0.42, 0.40)
        static let alertDestructive = pair(0xa32024, 0xff9d99)
        static let inverse = pair(0xffffff, 0x0e0f11)
        static let accent = pair(0x6144cf, 0xb4a4ff), success = pair(0x157347, 0x4bd18b)
        static let warning = pair(0x935506, 0xe8ad52), danger = pair(0xb53a38, 0xf18c87)
    }

    enum Icon {
        static let primary = ink(0.80), secondary = ink(0.60), tertiary = ink(0.50), disabled = ink(0.30)
        static let accent = Text.accent, success = Text.success, warning = Text.warning, danger = Text.danger
    }

    enum Border {
        static let keycap = neutral(0.19, 0.23), glassRim = pair(0xffffff, 0xffffff, 0.62, 0.22)
        // Resolve the 1 pt Launcher rim independently of the glass and scroll compositing layers.
        static let launcherField = pair(0xc7c7c7, 0x58585a)
        static let none = Color.clear, divider = pair(0xe6e6e8, 0x38383a)
        static let subtle = neutral(0.06, 0.08), `default` = neutral(0.14, 0.18), strong = neutral(0.25, 0.30)
        static let focus = Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(SolidWindowPalette.focusBorder(dark ? .dark : .light))
        })
        static let accent = Text.accent, danger = Text.danger
    }
    typealias Stroke = Border

    enum Background {
        static let canvas = pair(0xffffff, 0x171719), grouped = pair(0xf3f3f6, 0x1b1b1e)
        static let elevated = pair(0xffffff, 0x303034), sunken = pair(0xededf0, 0x121214)
    }

    enum Surface {
        static let card = pair(0xf8f8fa, 0x242427), cardElevated = Background.elevated
        static let controlFill = neutral(0.075, 0.10), inputFill = neutral(0.025, 0.04)
        static let settingsField = neutral(0.032, 0.07), settingsFieldHover = neutral(0.05, 0.09)
        static let desktopSky = pair(0xc4d8f5, 0x44435e)
        static let desktopRidge = pair(0x778eb8, 0x25273b)
        static let desktopLake = pair(0x434e77, 0x141525)
        // Neutral is black in light mode and white in dark mode. Reverse the alpha ramp to keep the top darker.
        static let bannerAction = LinearGradient(colors: [neutral(0.13, 0.085), neutral(0.055, 0.175)],
                                                 startPoint: .top, endPoint: .bottom)
        static let bannerHighlight = pair(0xffffff, 0xffffff, 0.68, 0.14)
        static let dialogAction = neutral(0.05, 0.10)
        static let alertDetail = neutral(0.05, 0.075)
        static let alertDestructive = pair(0xd72930, 0xc23b40, 0.11, 0.22)
        static let alertDestructiveHover = pair(0xd72930, 0xc23b40, 0.16, 0.29)
        static let alertPrimary = ink(0.90), alertPrimaryHover = ink(0.80)
        static let action = controlFill, tag = tagNeutral
        static let input = pair(0xffffff, 0x2a2a2e), pickerSelection = neutral(0.075, 0.11)
        static let segment = pair(0xffffff, 0x515156)
        // A translucent lift follows the glass luminance instead of placing an opaque tile on it.
        static let glassInspectorWash = pair(0xffffff, 0x171719, 0.16, 0.16)
        static let glassTrack = neutral(0.06, 0.04)
        static let glassSegment = pair(0xffffff, 0xffffff, 0.56, 0.085)
        static let tagNeutral = neutral(0.055, 0.08)
        static let tagSuccess = pair(0x157347, 0x4bd18b, 0.11, 0.16)
        static let tagWarning = pair(0xad690b, 0xe8ad52, 0.11, 0.16)
        static let tagDanger = pair(0xb84542, 0xdc726e, 0.11, 0.16)
        static let tagAccent = pair(0x6a4fe0, 0xa896ff, 0.11, 0.16)
        static let track = neutral(0.20, 0.28), thumb = Color.white
        @MainActor static func brand(_ scheme: ColorScheme) -> Color { BrandTheme.shared.color.color(for: scheme) }
        @MainActor static func onBrand(_ scheme: ColorScheme) -> Color { BrandTheme.shared.color.foreground(for: scheme) }
    }

    enum Interaction {
        static let hover = neutral(0.04, 0.06), pressed = neutral(0.08, 0.10)
        static let selected = Surface.pickerSelection
        // Resolve explicitly for TextKit, including mixed appearances in one window.
        static func textSelection(_ scheme: ColorScheme) -> NSColor {
            scheme == .dark ? srgb(0xa896ff, alpha: 0.26) : srgb(0x6a4fe0, alpha: 0.18)
        }
        static let controlHoverFill = neutral(0.115, 0.145), controlPressedFill = neutral(0.155, 0.185)
        static let actionHover = controlHoverFill, actionPressed = controlPressedFill
        static let focusRing = Border.focus, disabledOpacity = 0.5
    }

    #if DEBUG
    @MainActor static func sidebarGlow(_ scheme: ColorScheme) -> some View {
        EllipticalGradient(colors: [Surface.brand(scheme).opacity(scheme == .dark ? 0.18 : 0.13), .clear],
                           center: .bottom, startRadiusFraction: 0, endRadiusFraction: 1)
            .frame(height: 112)
    }
    #endif

    enum Overlay {
        static func screenshotScrim(in appearance: NSAppearance) -> CGColor {
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return CGColor(gray: 0, alpha: dark ? 0.52 : 0.36)
        }
        static let screenshotScrimColor = Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(cgColor: screenshotScrim(in: appearance))!
        })
        // Neutral chrome over arbitrary captured pixels must retain contrast in either appearance.
        static let screenshotShade = Color.black
        static var annotationGuide: CGColor { NSColor.systemBlue.withAlphaComponent(0.65).cgColor }
        static let screenshotGrid = CGColor(gray: 0.46, alpha: 0.27)
        static let screenshotTarget = CGColor(gray: 0, alpha: 0.85)
        static let screenshotHandleBorder = CGColor(gray: 0, alpha: 0.45)
        static let screenshotBacking = CGColor(gray: 0.10, alpha: 1)
        static let screenshotEdge = CGColor(gray: 1, alpha: 1)
        static let screenshotKeyline = CGColor(gray: 0, alpha: 0.60)

        static let scrim = pair(0, 0, 0.16, 0.32), popover = pair(0xffffff, 0x252528, 0.88, 0.85)
        static let floatingHUD = pair(0xfcfcfc, 0x141414, 0.56, 0.48), edgeFade = neutral(0.10, 0.15)
        static let shadow = pair(0, 0, 0.10, 0.32)
        #if DEBUG
        static let ruler = pair(0xff008c, 0xff43bf)
        #endif
    }
}

extension DSColor {
    enum Launcher {
        static let selected = ink(0.10), hover = ink(0.04)
        static let divider = ink(0.08), answer = ink(0.08)
        static let alias = pair(0x0e0f11, 0xffffff, 0.08, 0.10)
        static let selectedAlias = pair(0x0e0f11, 0xffffff, 0.12, 0.14)

        static func row(selected: Bool, hovered: Bool, enabled: Bool) -> Color {
            guard enabled else { return .clear }
            return selected ? self.selected : hovered ? hover : .clear
        }
    }
}
