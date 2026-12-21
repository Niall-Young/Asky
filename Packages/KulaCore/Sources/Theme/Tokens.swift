import Foundation

/// Design data snapshot from Figma (docs/design-system.md appendix, colors checked 2026-10-10).
/// Source names are preserved verbatim; native code maps them to normalized names.
public struct RGBA: Sendable, Hashable {
    public var red: Double, green: Double, blue: Double, alpha: Double
    public init(hex: UInt32, alpha: Double) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
        self.alpha = alpha
    }
}

public enum Appearance: String, Sendable, CaseIterable {
    case light, dark
}

public enum Palette {
    static let blackHex: UInt32 = 0x0E0F11
    static let whiteHex: UInt32 = 0xFFFFFF
    static let steps = [100, 90, 80, 70, 60, 50, 40, 30, 20, 14, 12, 10, 8, 6, 4, 2, 0]

    public static let values: [String: RGBA] = {
        var v: [String: RGBA] = [:]
        for s in steps {
            v["black\(s)"] = RGBA(hex: blackHex, alpha: Double(s) / 100)
            v["white\(s)"] = RGBA(hex: whiteHex, alpha: Double(s) / 100)
        }
        v["red"] = RGBA(hex: 0xFF0730, alpha: 1)
        v["warningLight"] = RGBA(hex: 0xAD690B, alpha: 1)
        v["warningDark"] = RGBA(hex: 0xE8AD52, alpha: 1)
        v["warningSubtleLight"] = RGBA(hex: 0xAD690B, alpha: 0.10)
        v["warningSubtleDark"] = RGBA(hex: 0xE8AD52, alpha: 0.14)
        v["negativeLight"] = RGBA(hex: 0xB84542, alpha: 1)
        v["negativeDark"] = RGBA(hex: 0xDC726E, alpha: 1)
        v["negativeFillDark"] = RGBA(hex: 0xB54B48, alpha: 1)
        v["positiveLight"] = RGBA(hex: 0x157347, alpha: 1)
        v["positiveDark"] = RGBA(hex: 0x4BD18B, alpha: 1)
        v["positiveSubtleLight"] = RGBA(hex: 0x1A9E5C, alpha: 0.12)
        v["positiveSubtleDark"] = RGBA(hex: 0x4BD18B, alpha: 0.15)
        v["green"] = RGBA(hex: 0x28EEA5, alpha: 1)
        v["linkLight"] = RGBA(hex: 0x146BD9, alpha: 1)
        v["linkDark"] = RGBA(hex: 0x73B8FF, alpha: 1)
        v["accentPurpleLight"] = RGBA(hex: 0x6A4FE0, alpha: 1)
        v["accentPurpleDark"] = RGBA(hex: 0xA896FF, alpha: 1)
        v["accentTealLight"] = RGBA(hex: 0x0E7C7B, alpha: 1)
        v["accentTealDark"] = RGBA(hex: 0x56D4CC, alpha: 1)
        return v
    }()
}

/// Semantic colors: values are "Palette/x" or "Colors/y" aliases per mode.
public enum SemanticColors {
    public static let sourceTable: [String: (light: String, dark: String)] = [
        "text": ("Palette/black90", "Palette/white90"),
        "textSubtle": ("Palette/black70", "Palette/white70"),
        "textSubtlest": ("Palette/black50", "Palette/white50"),
        "textDisabled": ("Palette/black30", "Palette/white30"),
        "textInverted": ("Palette/white100", "Palette/black100"),
        "textPrimary": ("Palette/black90", "Palette/white90"),
        "textWarning": ("Palette/warningLight", "Palette/warningDark"),
        "textNegative": ("Palette/negativeLight", "Palette/negativeDark"),
        "textPositive": ("Palette/positiveLight", "Palette/positiveDark"),
        "textLink": ("Palette/linkLight", "Palette/linkDark"),
        "textAccentPurple": ("Palette/accentPurpleLight", "Palette/accentPurpleDark"),
        "textAccentTeal": ("Palette/accentTealLight", "Palette/accentTealDark"),
        "textSelected": ("Colors/textPrimary", "Colors/textPrimary"),
        "icon": ("Palette/black80", "Palette/white80"),
        "iconSubtle": ("Palette/black60", "Palette/white60"),
        "iconSubtlest": ("Palette/black50", "Palette/white50"),
        "iconDisabled": ("Palette/black30", "Palette/white30"),
        "iconInverted": ("Palette/white100", "Palette/black100"),
        "iconPrimary": ("Palette/black80", "Palette/white80"),
        "iconNegative": ("Palette/negativeLight", "Palette/negativeDark"),
        "iconPositive": ("Palette/green", "Palette/green"),
        "iconSelected": ("Colors/iconPrimary", "Colors/iconPrimary"),
        "border": ("Palette/black8", "Palette/white8"),
        "borderIntense": ("Palette/black10", "Palette/white10"),
        "borderPrimary": ("Palette/black20", "Palette/white20"),
        "borderNegative": ("Palette/negativeLight", "Palette/negativeDark"),
        "borderPositive": ("Palette/green", "Palette/green"),
        "borderSelected": ("Colors/borderPrimary", "Colors/borderPrimary"),
        "borderFocused": ("Colors/borderPrimary", "Colors/borderPrimary"),
        "background": ("Palette/white60", "Palette/black60"),
        "backgroundDisbled": ("Palette/black2", "Palette/white2"),
        "backgroundPrimary": ("Palette/black100", "Palette/white100"),
        "backgroundPrimaryHover": ("Palette/black80", "Palette/white80"),
        "backgroundPrimarySubtle": ("Palette/black6", "Palette/white6"),
        "backgroundNegative": ("Palette/negativeLight", "Palette/negativeFillDark"),
        "backgroundWarningSubtle": ("Palette/warningSubtleLight", "Palette/warningSubtleDark"),
        "backgroundPositive": ("Palette/green", "Palette/green"),
        "backgroundPositiveSubtle": ("Palette/positiveSubtleLight", "Palette/positiveSubtleDark"),
        "backgroundNeutral": ("Palette/black6", "Palette/white6"),
        "backgroundNeutralHover": ("Palette/black8", "Palette/white8"),
        "backgroundNeutralIntense": ("Palette/black20", "Palette/white20"),
        "backgroundTag": ("Palette/black8", "Palette/white10"),
        "backgroundTagSelected": ("Palette/black12", "Palette/white14"),
        "backgroundHover": ("Palette/black4", "Palette/white4"),
        "backgroundSelected": ("Palette/black10", "Palette/white10"),
        "backgroundSelectedIntense": ("Colors/backgroundPrimary", "Colors/backgroundPrimary"),
        "Overlay": ("Palette/black20", "Palette/black60"),
        "Input": ("Palette/black8", "Palette/white8"),
        "InteractionHover": ("Palette/black6", "Palette/white8"),
    ]

    /// Explicit native-name → source-name mapping (keeps source spelling such as `backgroundDisbled`).
    public static let nativeToSource: [String: String] = {
        var m: [String: String] = [:]
        for k in sourceTable.keys { m[k] = k }
        m["backgroundDisabled"] = "backgroundDisbled"
        m["overlay"] = "Overlay"
        m["input"] = "Input"
        m["interactionHover"] = "InteractionHover"
        m.removeValue(forKey: "backgroundDisbled")
        m.removeValue(forKey: "Overlay")
        m.removeValue(forKey: "Input")
        m.removeValue(forKey: "InteractionHover")
        return m
    }()

    /// Recursively resolves aliases for the given mode.
    public static func resolve(_ sourceName: String, _ appearance: Appearance, depth: Int = 0) -> RGBA? {
        guard depth < 8, let entry = sourceTable[sourceName] else { return nil }
        let ref = appearance == .light ? entry.light : entry.dark
        let parts = ref.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "Palette": return Palette.values[parts[1]]
        case "Colors": return resolve(parts[1], appearance, depth: depth + 1)
        default: return nil
        }
    }

    public static func color(native: String, _ appearance: Appearance) -> RGBA? {
        guard let src = nativeToSource[native] else { return nil }
        return resolve(src, appearance)
    }
}

public enum LineHeightMode: String, Sendable {
    case `default` = "Default"
    case paragraph = "Paragraph"
}

public struct TextStyle: Sendable, Hashable {
    public var size: Double
    public var weight: Int
    public var mode: LineHeightMode
    public var lineHeight: Double { TextStyle.lineHeights[Int(size)].map { mode == .default ? $0.0 : $0.1 } ?? size * 1.4 }

    static let lineHeights: [Int: (Double, Double)] = [
        12: (20, 24), 14: (22, 28), 16: (24, 32), 18: (26, 36), 20: (28, 40), 24: (32, 48),
    ]

    public init(size: Double, weight: Int, mode: LineHeightMode) {
        self.size = size
        self.weight = weight
        self.mode = mode
    }

    // Role mapping (design-system.md, prototype defaults).
    public static let resultPrimary = TextStyle(size: 14, weight: 400, mode: .default)
    public static let secondary = TextStyle(size: 12, weight: 400, mode: .default)
    public static let button = TextStyle(size: 14, weight: 500, mode: .default)
}

public enum WindowMetrics {
    public static let glassWindowWidth: Double = 750
    public static let launcherWidth = glassWindowWidth
    public static let agentWidth: Double = 560
    public static let agentInitialSize = (width: agentWidth, height: 680.0)
    public static let agentMinSize = agentInitialSize
}
