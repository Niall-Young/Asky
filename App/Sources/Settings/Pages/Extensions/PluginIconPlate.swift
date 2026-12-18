import SwiftUI
import ToolService

struct PluginIconPlate: View {
    let plugin: SystemPlugin?
    let customIcon: CGImage?

    private static let side: CGFloat = 28
    // The bundled puzzle has a faint drop shadow outside the tile. Exclude it when measuring.
    private static let fallback = NSImage(named: "Plugin").flatMap { visibleArtwork($0, minimumAlpha: 128) }

    private var artwork: Image {
        switch plugin {
        case .snippets: Image("PluginSnippets")
        case .colorPicker: Image("PluginColorPicker")
        case .chrome: Image("PluginChrome")
        case .windows: Image("PluginWindowManagement")
        case .systemActions: Image("PluginSystemActions")
        case nil:
            if let image = customIcon ?? Self.fallback {
                Image(decorative: image, scale: 1)
            } else {
                Image("Plugin")
            }
        }
    }

    var body: some View {
        artwork
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: Self.side, height: Self.side)
            .accessibilityHidden(true)
    }

    /// Measure once at load time. Bound the alpha scan and keep translucent plugin artwork intact.
    static func visibleArtwork(_ image: NSImage, minimumAlpha: UInt8 = 1) -> CGImage? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return visibleArtwork(source, minimumAlpha: minimumAlpha)
    }

    nonisolated static func visibleArtwork(_ source: CGImage, minimumAlpha: UInt8 = 1) -> CGImage? {
        let width = min(512, source.width), height = min(512, source.height)
        guard let mask = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width, space: nil,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)),
              let alpha = mask.data?.assumingMemoryBound(to: UInt8.self) else { return source }
        defer { withExtendedLifetime(mask) {} }
        mask.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        var left = width, top = height, right = -1, bottom = -1
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] >= minimumAlpha {
                left = min(left, x)
                top = min(top, y)
                right = max(right, x)
                bottom = y
            }
        }
        guard right >= left else { return nil }
        let bounds = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        let scale = CGAffineTransform(scaleX: CGFloat(source.width) / CGFloat(width),
                                      y: CGFloat(source.height) / CGFloat(height))
        return source.cropping(to: bounds.applying(scale).integral)
    }
}
