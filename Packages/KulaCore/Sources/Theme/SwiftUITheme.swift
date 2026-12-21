import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

extension RGBA {
    public var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
    #if canImport(AppKit)
    public var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
    #endif
}

/// Theme bridge for SwiftUI: resolves semantic tokens against the current color scheme.
public struct ThemeColor: ShapeStyle {
    public let native: String
    public init(_ native: String) { self.native = native }

    public func resolve(in environment: EnvironmentValues) -> Color {
        color(for: environment.colorScheme)
    }

    public func rgba(for appearance: Appearance, opaque: Bool = false) -> RGBA? {
        guard var value = SemanticColors.color(native: native, appearance) else { return nil }
        if opaque { value.alpha = 1 }
        return value
    }

    /// Color-valued APIs such as native glass tint use the same semantic mapping as ShapeStyle.
    public func color(for colorScheme: ColorScheme, opaque: Bool = false) -> Color {
        let appearance: Appearance = colorScheme == .dark ? .dark : .light
        guard let value = rgba(for: appearance, opaque: opaque) else { return .primary }
        return value.color
    }

    #if canImport(AppKit)
    /// AppKit bridge resolved against an explicit `Theme.Appearance`.
    public func nsColor(appearance: Appearance, opaque: Bool = false) -> NSColor {
        rgba(for: appearance, opaque: opaque)?.nsColor ?? .labelColor
    }

    /// AppKit bridge resolved against a SwiftUI `ColorScheme`.
    public func nsColor(for colorScheme: ColorScheme, opaque: Bool = false) -> NSColor {
        nsColor(appearance: colorScheme == .dark ? .dark : .light, opaque: opaque)
    }

    /// AppKit bridge resolved against an `NSView.effectiveAppearance` during `draw(_:)`.
    public func nsColor(for nsAppearance: NSAppearance?, opaque: Bool = false) -> NSColor {
        let isDark = nsAppearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return nsColor(appearance: isDark ? .dark : .light, opaque: opaque)
    }
    #endif
}

extension ShapeStyle where Self == ThemeColor {
    public static var kText: ThemeColor { ThemeColor("text") }
    public static var kTextSubtle: ThemeColor { ThemeColor("textSubtle") }
    public static var kTextSubtlest: ThemeColor { ThemeColor("textSubtlest") }
    public static var kTextDisabled: ThemeColor { ThemeColor("textDisabled") }
    public static var kTextInverted: ThemeColor { ThemeColor("textInverted") }
    public static var kTextLink: ThemeColor { ThemeColor("textLink") }
    public static var kTextAccentPurple: ThemeColor { ThemeColor("textAccentPurple") }
    public static var kTextAccentTeal: ThemeColor { ThemeColor("textAccentTeal") }
    public static var kWarning: ThemeColor { ThemeColor("textWarning") }
    public static var kTextNegative: ThemeColor { ThemeColor("textNegative") }
    public static var kTextPositive: ThemeColor { ThemeColor("textPositive") }
    public static var kIcon: ThemeColor { ThemeColor("icon") }
    public static var kIconSubtle: ThemeColor { ThemeColor("iconSubtle") }
    public static var kIconDisabled: ThemeColor { ThemeColor("iconDisabled") }
    public static var kBorder: ThemeColor { ThemeColor("border") }
    public static var kBorderIntense: ThemeColor { ThemeColor("borderIntense") }
    public static var kBorderPrimary: ThemeColor { ThemeColor("borderPrimary") }
    public static var kBackground: ThemeColor { ThemeColor("background") }
    public static var kBackgroundDisabled: ThemeColor { ThemeColor("backgroundDisabled") }
    public static var kBackgroundHover: ThemeColor { ThemeColor("backgroundHover") }
    public static var kBackgroundSelected: ThemeColor { ThemeColor("backgroundSelected") }
    public static var kBackgroundNeutral: ThemeColor { ThemeColor("backgroundNeutral") }
    public static var kBackgroundNeutralHover: ThemeColor { ThemeColor("backgroundNeutralHover") }
    public static var kBackgroundTag: ThemeColor { ThemeColor("backgroundTag") }
    public static var kBackgroundTagSelected: ThemeColor { ThemeColor("backgroundTagSelected") }
    public static var kBackgroundPrimary: ThemeColor { ThemeColor("backgroundPrimary") }
    public static var kBackgroundNegative: ThemeColor { ThemeColor("backgroundNegative") }
    public static var kBackgroundWarningSubtle: ThemeColor { ThemeColor("backgroundWarningSubtle") }
    public static var kBackgroundPositiveSubtle: ThemeColor { ThemeColor("backgroundPositiveSubtle") }
    public static var kOverlay: ThemeColor { ThemeColor("overlay") }
    public static var kInteractionHover: ThemeColor { ThemeColor("interactionHover") }
}

extension TextStyle {
    public var font: Font {
        Font.system(size: size, weight: weight >= 500 ? .medium : .regular)
    }
}

public struct ThemedText: ViewModifier {
    let style: TextStyle
    public func body(content: Content) -> some View {
        // lineSpacing adds to the font's natural line height; approximate the design target without clipping.
        content
            .font(style.font)
            .lineSpacing(max(0, style.lineHeight - style.size * 1.2))
    }
}

extension View {
    public func textStyle(_ style: TextStyle) -> some View { modifier(ThemedText(style: style)) }

    /// Global filename truncation rule: when a filename or path exceeds its maximum line count,
    /// truncate in the middle so both leading context and trailing suffix/extension stay visible
    /// (e.g. `这是一...文件.md`).
    public func fileNameLineLimit(_ lineLimit: Int = 1) -> some View {
        self
            .lineLimit(lineLimit)
            .truncationMode(.middle)
    }
}
