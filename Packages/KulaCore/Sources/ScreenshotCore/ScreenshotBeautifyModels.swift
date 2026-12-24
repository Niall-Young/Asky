import CoreGraphics

public typealias ScreenshotRGBColor = SampledRGB

public extension ScreenshotRGBColor {
    init(hex: Int) {
        self.init(red: UInt8(truncatingIfNeeded: hex >> 16), green: UInt8(truncatingIfNeeded: hex >> 8),
                  blue: UInt8(truncatingIfNeeded: hex))
    }

    var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
}

public enum ScreenshotGradientPreset: String, CaseIterable, Codable, Sendable {
    case aurora, sunset, ocean, mint, blossom, clay, midnight, amber
    case lilac, glacier, berry, citrus, lagoon, dusk, graphite
    case cobalt, coral, emerald, flamingo, indigo, meadow, obsidian, peach, sage, twilight

    public var colors: [ScreenshotRGBColor] {
        let stops: [Int] = switch self {
        case .aurora: [0x5558ce, 0x99eff0, 0xc1a5ff, 0x6ae4bb]
        case .sunset: [0x933e86, 0xffb38f, 0xf76478, 0xffdf97]
        case .ocean: [0x101947, 0x277fbe, 0x2954a9, 0x48e4d6]
        case .mint: [0x60b5a4, 0xc3f6ca, 0xa0e1d8, 0xfffbc2]
        case .blossom: [0xe990ba, 0xffe7e0, 0xffb7cf, 0xe3bdff]
        case .clay: [0xa39288, 0xf2e4d9, 0xdfc8bd, 0xf7eccf]
        case .midnight: [0x080c1f, 0x37365e, 0x202653, 0x49429a]
        case .amber: [0xb04c24, 0xffcf63, 0xf39539, 0xffebb3]
        case .lilac: [0x8067bb, 0xeedaff, 0xc5aef2, 0xffc4d4]
        case .glacier: [0x7098ca, 0xe2f6ff, 0xabc6ff, 0xc6fff7]
        case .berry: [0x532155, 0xe9789d, 0xb44383, 0xffaf91]
        case .citrus: [0x97bc50, 0xffec83, 0xcfe481, 0xffb94e]
        case .lagoon: [0x074453, 0x54d7bf, 0x147e94, 0x93edbc]
        case .dusk: [0x493674, 0xffac98, 0x9663bf, 0xf292be]
        case .graphite: [0x171921, 0x737988, 0x404451, 0x989faf]
        case .cobalt: [0x102894, 0x83ddff, 0x3666ef, 0x7065fb]
        case .coral: [0xc63b52, 0xffdfac, 0xff8960, 0xff9fbc]
        case .emerald: [0x053b36, 0x9aebcb, 0x059677, 0x55b997]
        case .flamingo: [0x96387c, 0xffd8bd, 0xf468ae, 0xfe8091]
        case .indigo: [0x18134c, 0xa597ff, 0x5359cd, 0x6598fc]
        case .meadow: [0x38734c, 0xf8f7a9, 0x98cc65, 0x79daca]
        case .obsidian: [0x090912, 0x515165, 0x212335, 0x403749]
        case .peach: [0xeb8660, 0xfff2d8, 0xffbd99, 0xf5a4ab]
        case .sage: [0x60776f, 0xeceacb, 0xa3be9e, 0xb9d7cf]
        case .twilight: [0x32265d, 0xf9bb88, 0x9058a3, 0x5b80bf]
        }
        return stops.map(ScreenshotRGBColor.init(hex:))
    }
}

public enum ScreenshotArtisticWallpaper: String, CaseIterable, Codable, Sendable {
    case silkViolet, silkSunset, prismFrost, auroraMist, oceanWave
    case sandDunes, cosmicNight, roseQuartz, emeraldFlow, studioMono
}

public enum ScreenshotBackdropStyle: Hashable, Codable, Sendable {
    case none
    case gradient(ScreenshotGradientPreset)
    case solid(ScreenshotRGBColor)
    case grid(dark: Bool)
    case bundledWallpaper(id: String)
    case desktopWallpaper(blurred: Bool)
    case systemWallpaper(path: String)
    case artisticWallpaper(ScreenshotArtisticWallpaper)
    case customImage(id: String)

    public init(from decoder: Decoder) throws {
        // Keep Swift's synthesized enum representation, including the retired adaptive backdrop.
        enum StyleKey: String, CodingKey {
            case none, adaptive, gradient, solid, grid, bundledWallpaper, desktopWallpaper, systemWallpaper, artisticWallpaper, customImage
        }
        enum PayloadKey: String, CodingKey {
            case value = "_0", dark, id, blurred, path
        }

        let container = try decoder.container(keyedBy: StyleKey.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Expected one screenshot backdrop style"))
        }
        let payload = try container.nestedContainer(keyedBy: PayloadKey.self, forKey: key)
        switch key {
        case .none: self = .none
        case .adaptive: self = .gradient(.aurora)
        case .gradient: self = .gradient(try payload.decode(ScreenshotGradientPreset.self, forKey: .value))
        case .solid: self = .solid(try payload.decode(ScreenshotRGBColor.self, forKey: .value))
        case .grid: self = .grid(dark: try payload.decode(Bool.self, forKey: .dark))
        case .bundledWallpaper: self = .bundledWallpaper(id: try payload.decode(String.self, forKey: .id))
        case .desktopWallpaper: self = .desktopWallpaper(blurred: try payload.decode(Bool.self, forKey: .blurred))
        case .systemWallpaper: self = .systemWallpaper(path: try payload.decode(String.self, forKey: .path))
        case .artisticWallpaper: self = .artisticWallpaper(try payload.decode(ScreenshotArtisticWallpaper.self, forKey: .value))
        case .customImage: self = .customImage(id: try payload.decode(String.self, forKey: .id))
        }
    }

    public var supportsBlur: Bool {
        if case .artisticWallpaper = self { return true }
        return usesImage
    }

    public var usesImage: Bool {
        switch self {
        case .bundledWallpaper, .desktopWallpaper, .systemWallpaper, .customImage: true
        default: false
        }
    }
}

public enum ScreenshotCanvasAspectRatio: String, CaseIterable, Codable, Sendable {
    case auto, ratio16x9 = "16:9", ratio4x3 = "4:3", ratio1x1 = "1:1"
    case ratio3x2 = "3:2", ratio4x5 = "4:5", ratio9x16 = "9:16"

    var units: (Int, Int)? {
        switch self {
        case .auto: nil
        case .ratio16x9: (16, 9)
        case .ratio4x3: (4, 3)
        case .ratio1x1: (1, 1)
        case .ratio3x2: (3, 2)
        case .ratio4x5: (4, 5)
        case .ratio9x16: (9, 16)
        }
    }
}

public enum ScreenshotBeautifyPosition: String, CaseIterable, Codable, Sendable {
    case topLeft, topCenter, topRight
    case middleLeft, center, middleRight
    case bottomLeft, bottomCenter, bottomRight

    public var touchesTop: Bool { self == .topLeft || self == .topCenter || self == .topRight }
    public var touchesBottom: Bool { self == .bottomLeft || self == .bottomCenter || self == .bottomRight }
    public var touchesLeft: Bool { self == .topLeft || self == .middleLeft || self == .bottomLeft }
    public var touchesRight: Bool { self == .topRight || self == .middleRight || self == .bottomRight }
}

public struct ScreenshotCornerRadii: Equatable, Sendable {
    public let topLeft: CGFloat
    public let topRight: CGFloat
    public let bottomLeft: CGFloat
    public let bottomRight: CGFloat

    public static let zero = Self(topLeft: 0, topRight: 0, bottomLeft: 0, bottomRight: 0)

    public init(topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomLeft = bottomLeft
        self.bottomRight = bottomRight
    }
}

public struct ScreenshotBeautifySettings: Equatable, Codable, Sendable {
    public var isEnabled: Bool
    public var backdrop: ScreenshotBackdropStyle
    public var padding: Double
    public var cornerRadius: Double
    public var shadowIntensity: Double
    public var aspectRatio: ScreenshotCanvasAspectRatio
    public var wallpaperBlur: Double
    public var shadowBlur: Double
    public var position: ScreenshotBeautifyPosition

    public init(isEnabled: Bool = false, backdrop: ScreenshotBackdropStyle = .gradient(.aurora),
                padding: Double = 64, cornerRadius: Double = 14, shadowIntensity: Double = 0.55,
                aspectRatio: ScreenshotCanvasAspectRatio = .auto, wallpaperBlur: Double = 0,
                shadowBlur: Double = 34, position: ScreenshotBeautifyPosition = .center) {
        self.isEnabled = isEnabled
        self.backdrop = backdrop
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadowIntensity = shadowIntensity
        self.aspectRatio = aspectRatio
        self.wallpaperBlur = wallpaperBlur
        self.shadowBlur = shadowBlur
        self.position = position
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        backdrop = try values.decode(ScreenshotBackdropStyle.self, forKey: .backdrop)
        padding = try values.decode(Double.self, forKey: .padding)
        cornerRadius = try values.decode(Double.self, forKey: .cornerRadius)
        shadowIntensity = try values.decode(Double.self, forKey: .shadowIntensity)
        aspectRatio = try values.decode(ScreenshotCanvasAspectRatio.self, forKey: .aspectRatio)
        wallpaperBlur = try values.decode(Double.self, forKey: .wallpaperBlur)
        shadowBlur = try values.decodeIfPresent(Double.self, forKey: .shadowBlur) ?? shadowBlur
        position = try values.decodeIfPresent(ScreenshotBeautifyPosition.self, forKey: .position) ?? position
    }

    public var isActive: Bool { isEnabled && backdrop != .none }
}

/// Integer pixels keep the source sharp. A fixed ratio expands the shorter axis without cropping.
public struct ScreenshotBeautifyLayout: Sendable {
    public let renderScale: CGFloat
    public let canvas: CGRect
    public let frame: CGRect
    public var content: CGRect { frame }
    public let radius: CGFloat
    public let cornerRadii: ScreenshotCornerRadii

    public init(image: CGImage, settings: ScreenshotBeautifySettings) {
        let active = settings.isActive
        let pos = active ? settings.position : .center
        let basePadding = active ? Int(min(160, max(0, settings.padding)).rounded()) : 0
        var w = image.width + (pos.touchesLeft ? 0 : basePadding) + (pos.touchesRight ? 0 : basePadding)
        var h = image.height + (pos.touchesTop ? 0 : basePadding) + (pos.touchesBottom ? 0 : basePadding)
        let ratio = active ? settings.aspectRatio.units : nil
        if let (x, y) = ratio {
            let multiple = max((w + x - 1) / x, (h + y - 1) / y)
            w = x * multiple
            h = y * multiple
        }
        // Round down, keeping fixed ratios exact and the entire source inside the canvas.
        let limit = min(1, 16_000 / CGFloat(max(w, h)), sqrt(64_000_000 / CGFloat(w) / CGFloat(h)))
        if active && limit < 1 {
            let original = CGSize(width: w, height: h)
            if let (x, y) = ratio {
                let multiple = max(1, Int(CGFloat(w / x) * limit))
                w = x * multiple
                h = y * multiple
            } else {
                w = max(1, Int(CGFloat(w) * limit))
                h = max(1, Int(CGFloat(h) * limit))
            }
            renderScale = min(CGFloat(w) / original.width, CGFloat(h) / original.height)
        } else {
            renderScale = 1
        }
        canvas = CGRect(x: 0, y: 0, width: w, height: h)
        let fw = min(w, max(1, Int((CGFloat(image.width) * renderScale).rounded())))
        let fh = min(h, max(1, Int((CGFloat(image.height) * renderScale).rounded())))
        let frameX = pos.touchesLeft ? 0 : pos.touchesRight ? w - fw : (w - fw) / 2
        let frameY = pos.touchesBottom ? 0 : pos.touchesTop ? h - fh : (h - fh) / 2
        frame = CGRect(x: frameX, y: frameY, width: fw, height: fh)
        radius = active ? min(min(48, max(0, settings.cornerRadius)) * renderScale, min(frame.width, frame.height) / 2) : 0
        cornerRadii = ScreenshotCornerRadii(
            topLeft: pos.touchesTop || pos.touchesLeft ? 0 : radius,
            topRight: pos.touchesTop || pos.touchesRight ? 0 : radius,
            bottomLeft: pos.touchesBottom || pos.touchesLeft ? 0 : radius,
            bottomRight: pos.touchesBottom || pos.touchesRight ? 0 : radius
        )
    }
}
