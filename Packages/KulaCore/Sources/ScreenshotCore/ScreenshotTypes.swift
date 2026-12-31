import CoreGraphics
import Foundation

/// Supported native macOS image export formats (zero external dependencies).
public enum ScreenshotExportFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case png
    case jpeg
    case heic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .heic: "heic"
        }
    }

    public var mimeType: String {
        switch self {
        case .png: "image/png"
        case .jpeg: "image/jpeg"
        case .heic: "image/heic"
        }
    }

    public var utTypeIdentifier: String {
        switch self {
        case .png: "public.png"
        case .jpeg: "public.jpeg"
        case .heic: "public.heic"
        }
    }
}

public enum ScreenshotPreviewPosition: String, CaseIterable, Codable, Identifiable, Sendable {
    case off
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    public var id: String { rawValue }
    public var isEnabled: Bool { self != .off }
}

/// Default action executed when confirming a screenshot capture.
public enum ScreenshotDefaultAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case copyOnly
    case saveOnly
    case copyAndSave

    public var id: String { rawValue }
}

/// Launcher & global-hotkey commands owned by the Screenshot feature.
public enum ScreenshotCommand: String, CaseIterable, Codable, Identifiable, Sendable {
    case area = "screenshotArea"
    case fullScreen = "screenshotFullScreen"
    case scroll = "screenshotScroll"
    case ocr = "screenshotOCR"
    case pin = "screenshotPin"
    case pinFromClipboard = "screenshotPinFromClipboard"
    case askAI = "screenshotAskAI"

    public var id: String { rawValue }

    public static let allCommandIDs: [String] = allCases.map(\.rawValue)

    public var defaultTitleKey: String {
        switch self {
        case .area: "截图"
        case .fullScreen: "全屏截图"
        case .scroll: "滚动截长图"
        case .ocr: "截图取字"
        case .pin: "贴图"
        case .pinFromClipboard: "从剪贴板贴图"
        case .askAI: "截图问 AI"
        }
    }

    public var entry: (String, String) { (rawValue, defaultTitleKey) }
}

/// Resolves which external application PID should be captured for one-click window capture,
/// strictly skipping Asky's own windows/overlays and non-content utility layers.
public enum ScreenshotTargetWindowResolver {
    public static let minimumWindowWidth: CGFloat = 80
    public static let minimumWindowHeight: CGFloat = 40
    public static let minimumWindowAlpha: Double = 0.01

    /// Filters z-ordered window candidates down to visible normal-layer external app windows.
    public static func validExternalCandidates(
        from candidates: [ScreenshotWindowCandidate],
        excludingPIDs: Set<Int32>
    ) -> [ScreenshotWindowCandidate] {
        candidates.filter { candidate in
            !excludingPIDs.contains(candidate.ownerPID)
                && candidate.layer == 0
                && candidate.alpha > minimumWindowAlpha
                && candidate.frame.width >= minimumWindowWidth
                && candidate.frame.height >= minimumWindowHeight
        }
    }

    /// Picks the best target external PID from z-ordered window candidates.
    ///
    /// Priority:
    /// 1. `frontmostPID` (if non-nil, not excluded, and owns a valid visible window)
    /// 2. `preferredExternalPID` (e.g. app that was active behind Launcher, if not excluded and owns a valid window)
    /// 3. Topmost z-ordered valid external window candidate's `ownerPID`
    public static func resolveTargetPID(
        ownPID: Int32,
        frontmostPID: Int32?,
        preferredExternalPID: Int32?,
        candidates: [ScreenshotWindowCandidate]
    ) -> Int32? {
        let valid = validExternalCandidates(from: candidates, excludingPIDs: [ownPID])
        guard !valid.isEmpty else { return nil }
        if let frontmostPID, frontmostPID != ownPID,
           valid.contains(where: { $0.ownerPID == frontmostPID }) {
            return frontmostPID
        }
        if let preferredExternalPID, preferredExternalPID != ownPID,
           valid.contains(where: { $0.ownerPID == preferredExternalPID }) {
            return preferredExternalPID
        }
        return valid.first?.ownerPID
    }
}

/// Window metadata normalized to AppKit global screen coordinates (origin at bottom-left of primary display).
public struct ScreenshotWindowCandidate: Equatable, Hashable, Sendable {
    public let windowID: UInt32
    public let ownerPID: Int32
    public let ownerName: String
    public let title: String
    public let frame: CGRect
    public let layer: Int
    public let alpha: Double

    public init(
        windowID: UInt32,
        ownerPID: Int32,
        ownerName: String,
        title: String,
        frame: CGRect,
        layer: Int = 0,
        alpha: Double = 1.0
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.title = title
        self.frame = frame
        self.layer = layer
        self.alpha = alpha
    }
}

/// Sampled RGB color in 0...255 space from a captured frame.
public struct SampledRGB: Equatable, Hashable, Codable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", red, green, blue)
    }

    public var rgbString: String {
        "rgb(\(red), \(green), \(blue))"
    }

    public var hslString: String {
        let r = Double(red) / 255.0
        let g = Double(green) / 255.0
        let b = Double(blue) / 255.0
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        let l = (maxC + minC) / 2.0
        let s: Double
        if delta == 0 {
            s = 0
        } else {
            s = delta / (1.0 - abs(2.0 * l - 1.0))
        }
        var h: Double = 0
        if delta > 0 {
            if maxC == r {
                h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == g {
                h = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                h = 60.0 * (((r - g) / delta) + 4.0)
            }
            if h < 0 { h += 360.0 }
        }
        return "hsl(\(Int(h.rounded())), \(Int((s * 100.0).rounded()))%, \(Int((l * 100.0).rounded()))%)"
    }

    public var swiftString: String {
        String(
            format: "Color(red: %.3f, green: %.3f, blue: %.3f)",
            Double(red) / 255.0,
            Double(green) / 255.0,
            Double(blue) / 255.0
        )
    }
}

/// Deterministic, collision-free filename generation for exported screenshots.
public enum ScreenshotFilenameBuilder {
    public static func makeFilename(
        prefix: String = "Asky",
        label: String? = nil,
        date: Date = Date(),
        format: ScreenshotExportFormat = .png
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        let stamp = formatter.string(from: date)
        let cleanPrefix = sanitize(prefix).isEmpty ? "Asky" : sanitize(prefix)
        let cleanLabel = label.map(sanitize) ?? ""
        let stem = cleanLabel.isEmpty ? "\(cleanPrefix)_\(stamp)" : "\(cleanPrefix)_\(cleanLabel)_\(stamp)"
        return "\(stem).\(format.fileExtension)"
    }

    public static func uniqueURL(
        in directory: URL,
        filename: String,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        let candidate = directory.appendingPathComponent(filename)
        if !exists(candidate) { return candidate }
        let ext = candidate.pathExtension
        let stem = candidate.deletingPathExtension().lastPathComponent
        var index = 2
        while true {
            let nextName = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            let nextURL = directory.appendingPathComponent(nextName)
            if !exists(nextURL) { return nextURL }
            index += 1
        }
    }

    public static func sanitize(_ raw: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/:\\?%*|\"<>\n\r\t")
        let cleaned = raw
            .components(separatedBy: disallowed)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: "-")
        return String(cleaned.prefix(48))
    }
}
