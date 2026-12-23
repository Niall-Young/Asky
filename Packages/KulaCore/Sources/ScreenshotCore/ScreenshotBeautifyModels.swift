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
        }
        return stops.map(ScreenshotRGBColor.init(hex:))
    }
}

public enum ScreenshotBackdropStyle: Hashable, Codable, Sendable {
    case none
    case adaptive
    case gradient(ScreenshotGradientPreset)
    case solid(ScreenshotRGBColor)
    case grid(dark: Bool)
    case bundledWallpaper(id: String)
    case desktopWallpaper(blurred: Bool)
    case customImage(id: String)

    public var supportsGrain: Bool {
        switch self {
        case .none, .solid, .grid: false
        default: true
        }
    }

    public var usesImage: Bool {
        switch self {
        case .bundledWallpaper, .desktopWallpaper, .customImage: true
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
    public var inset: Double
    public var aspectRatio: ScreenshotCanvasAspectRatio
    public var wallpaperBlur: Double
    public var noiseAmount: Double
    public var outerCornerRadius: Double
    public var shadowBlur: Double
    public var position: ScreenshotBeautifyPosition

    public init(isEnabled: Bool = false, backdrop: ScreenshotBackdropStyle = .gradient(.aurora),
                padding: Double = 64, cornerRadius: Double = 14, shadowIntensity: Double = 0.55,
                inset: Double = 0, aspectRatio: ScreenshotCanvasAspectRatio = .auto,
                wallpaperBlur: Double = 0, noiseAmount: Double = 0.025,
                outerCornerRadius: Double = 0, shadowBlur: Double = 34, position: ScreenshotBeautifyPosition = .center) {
        self.isEnabled = isEnabled
        self.backdrop = backdrop
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadowIntensity = shadowIntensity
        self.inset = inset
        self.aspectRatio = aspectRatio
        self.wallpaperBlur = wallpaperBlur
        self.noiseAmount = noiseAmount
        self.outerCornerRadius = outerCornerRadius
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
        inset = try values.decode(Double.self, forKey: .inset)
        aspectRatio = try values.decode(ScreenshotCanvasAspectRatio.self, forKey: .aspectRatio)
        wallpaperBlur = try values.decode(Double.self, forKey: .wallpaperBlur)
        noiseAmount = try values.decode(Double.self, forKey: .noiseAmount)
        outerCornerRadius = try values.decodeIfPresent(Double.self, forKey: .outerCornerRadius) ?? outerCornerRadius
        shadowBlur = try values.decodeIfPresent(Double.self, forKey: .shadowBlur) ?? shadowBlur
        position = try values.decodeIfPresent(ScreenshotBeautifyPosition.self, forKey: .position) ?? position
    }

    public var isActive: Bool { isEnabled && backdrop != .none }
}

/// Integer pixels keep the source sharp. A fixed ratio expands the shorter axis without cropping.
public struct ScreenshotBeautifyLayout: Sendable {
    public let canvas: CGRect
    public let content: CGRect
    public let frame: CGRect
    public let radius: CGFloat
    public let cornerRadii: ScreenshotCornerRadii
    public let outerRadius: CGFloat

    public init(image: CGImage, settings: ScreenshotBeautifySettings) {
        let active = settings.isActive
        let pos = active ? settings.position : .center
        let baseInset = active ? Int(min(32, max(0, settings.inset)).rounded()) : 0
        let basePadding = active ? Int(min(160, max(0, settings.padding)).rounded()) : 0
        let leftInset = pos.touchesLeft ? 0 : baseInset
        let rightInset = pos.touchesRight ? 0 : baseInset
        let topInset = pos.touchesTop ? 0 : baseInset
        let bottomInset = pos.touchesBottom ? 0 : baseInset
        let frameW = image.width + leftInset + rightInset
        let frameH = image.height + topInset + bottomInset
        var w = frameW + (pos.touchesLeft ? 0 : basePadding) + (pos.touchesRight ? 0 : basePadding)
        var h = frameH + (pos.touchesTop ? 0 : basePadding) + (pos.touchesBottom ? 0 : basePadding)
        if active, let (x, y) = settings.aspectRatio.units {
            let multiple = max((w + x - 1) / x, (h + y - 1) / y)
            w = x * multiple
            h = y * multiple
        }
        canvas = CGRect(x: 0, y: 0, width: w, height: h)
        let frameX = pos.touchesLeft ? 0 : pos.touchesRight ? w - frameW : (w - frameW) / 2
        let frameY = pos.touchesBottom ? 0 : pos.touchesTop ? h - frameH : (h - frameH) / 2
        frame = CGRect(x: frameX, y: frameY, width: frameW, height: frameH)
        content = CGRect(x: frameX + leftInset, y: frameY + bottomInset, width: image.width, height: image.height)
        radius = active ? min(48, max(0, settings.cornerRadius), min(frame.width, frame.height) / 2) : 0
        cornerRadii = ScreenshotCornerRadii(
            topLeft: pos.touchesTop || pos.touchesLeft ? 0 : radius,
            topRight: pos.touchesTop || pos.touchesRight ? 0 : radius,
            bottomLeft: pos.touchesBottom || pos.touchesLeft ? 0 : radius,
            bottomRight: pos.touchesBottom || pos.touchesRight ? 0 : radius
        )
        outerRadius = active ? min(48, max(0, settings.outerCornerRadius), min(canvas.width, canvas.height) / 2) : 0
    }
}
