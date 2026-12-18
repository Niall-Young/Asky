import AppKit

public enum ScreenColorFormat: String, Codable, CaseIterable, Sendable {
    case hex = "HEX", rgb = "RGB", rgba = "RGBA", hsl = "HSL", hsla = "HSLA"
}

/// Quantize once so switching the output format never changes the sampled sRGB color.
public struct ScreenColor: Codable, Hashable, Sendable {
    public let red, green, blue, alpha: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha)
    }

    @MainActor
    public init?(_ color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
        guard channels.allSatisfy(\.isFinite) else { return nil }
        let bytes = channels.map { UInt8((min(1, max(0, $0)) * 255).rounded()) }
        (red, green, blue, alpha) = (bytes[0], bytes[1], bytes[2], bytes[3])
    }

    public func formatted(_ format: ScreenColorFormat) -> String {
        switch format {
        case .hex: String(format: "#%02X%02X%02X", red, green, blue)
        case .rgb: "rgb(\(red), \(green), \(blue))"
        case .rgba: "rgba(\(red), \(green), \(blue), \(opacity))"
        case .hsl: "hsl(\(hsl))"
        case .hsla: "hsla(\(hsl), \(opacity))"
        }
    }

    private var opacity: String { Self.decimal(Double(alpha) / 255, scale: 1000) }

    private static func decimal(_ value: Double, scale: Double = 100) -> String {
        let rounded = (value * scale).rounded() / scale
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    private var hsl: String {
        let r = Double(red), g = Double(green), b = Double(blue)
        let high = max(r, g, b), low = min(r, g, b)
        let delta = high - low
        let lightness = (high + low) / 510
        var hue = 0.0, saturation = 0.0
        if delta > 0 {
            saturation = delta / (255 - abs(high + low - 255))
            if high == r { hue = (g - b) / delta }
            else if high == g { hue = (b - r) / delta + 2 }
            else { hue = (r - g) / delta + 4 }
            if hue < 0 { hue += 6 }
        }
        return "\(Self.decimal(hue * 60)), \(Self.decimal(saturation * 100))%, \(Self.decimal(lightness * 100))%"
    }
}
