import Accelerate
import AppKit
import SwiftUI

/// One immutable, display-local blur shared by the two readouts on a selection canvas.
@MainActor
struct ScreenshotFrost {
    enum Tone {
        case light, dark

        static func inverted(over brightness: CGFloat, previous: Tone?) -> Tone {
            if brightness < 0.42 { return .light }
            if brightness > 0.56 { return .dark }
            return previous ?? (brightness >= 0.49 ? .dark : .light)
        }

        // The frozen desktop determines polarity independently of the system appearance.
        @MainActor var palette: Palette { self == .dark ? Self.night : Self.day }
        @MainActor private static let day = Palette(.aqua)
        @MainActor private static let night = Palette(.darkAqua)

        struct Palette {
            let primary, secondary, border, rim, keycap, wash: CGColor

            @MainActor init(_ name: NSAppearance.Name) {
                let appearance = NSAppearance(named: name) ?? .currentDrawing()
                func resolve(_ color: Color) -> CGColor {
                    var result = CGColor.clear
                    appearance.performAsCurrentDrawingAppearance { result = NSColor(color).cgColor }
                    return result
                }
                primary = resolve(DSColor.Text.primary)
                secondary = resolve(DSColor.Text.secondary)
                border = resolve(DSColor.Border.strong)
                rim = resolve(DSColor.Border.glassRim)
                keycap = resolve(DSColor.Border.keycap)
                wash = resolve(DSColor.Surface.controlFill)
            }
        }
    }

    private let bounds: CGRect
    private let image: CGImage
    private let pixels: CFData
    private let opaque: Bool

    init?(frame: CapturedDisplayFrame) {
        bounds = CGRect(origin: .zero, size: frame.screenFrame.size)
        // Blur in points, independent of Retina scale. Each texel covers about 5 pt.
        let width = max(1, Int(ceil(bounds.width / 5)))
        let height = max(1, Int(ceil(bounds.height / 5)))
        // Match the native capture layout to avoid a full-size channel conversion on first draw.
        let bgra = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space, bitmapInfo: bgra),
              let data = bitmap.data else { return nil }
        bitmap.interpolationQuality = .low
        bitmap.draw(frame.image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var source = vImage_Buffer(data: data, height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: bitmap.bytesPerRow)
        guard var scratch = try? vImage_Buffer(width: width, height: height, bitsPerPixel: 32) else { return nil }
        defer { scratch.free() }
        // Three edge-extended box filters approximate a Gaussian with sigma ~12 pt.
        let extend = vImage_Flags(kvImageEdgeExtend)
        guard vImageBoxConvolve_ARGB8888(&source, &scratch, nil, 0, 0, 5, 5, nil, extend) == kvImageNoError,
              vImageBoxConvolve_ARGB8888(&scratch, &source, nil, 0, 0, 5, 5, nil, extend) == kvImageNoError,
              vImageBoxConvolve_ARGB8888(&source, &scratch, nil, 0, 0, 5, 5, nil, extend) == kvImageNoError
        else { return nil }

        // BGRA, input channels in rows. Restore chroma lost to the blur without tinting grays.
        let saturation: [Int16] = [
            1418, -32, -32, 0,
            -322, 1128, -322, 0,
            -96, -96, 1354, 0,
            0, 0, 0, 1000
        ]
        guard vImageMatrixMultiply_ARGB8888(&scratch, &source, saturation, 1000, nil, nil, 0) == kvImageNoError,
              let image = bitmap.makeImage(), let pixels = image.dataProvider?.data else { return nil }
        self.image = image
        self.pixels = pixels
        opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    // Measure the frozen desktop under the readout before applying the moving scrim.
    // A selection crossing a stationary readout must not flip its polarity.
    func brightness(in rect: CGRect) -> CGFloat {
        guard let bytes = CFDataGetBytePtr(pixels) else { return 1 }
        let stride = image.bytesPerRow
        let sx = CGFloat(image.width) / bounds.width
        let sy = CGFloat(image.height) / bounds.height
        var sum = 0
        for row in 0..<4 {
            let y = rect.minY + (CGFloat(row) + 0.5) * rect.height / 4
            let v = min(image.height - 1, max(0, Int((bounds.maxY - y) * sy)))
            for column in 0..<10 {
                let x = rect.minX + (CGFloat(column) + 0.5) * rect.width / 10
                let u = min(image.width - 1, max(0, Int(x * sx)))
                let p = bytes + v * stride + u * 4
                sum += 213 * Int(p[2]) + 715 * Int(p[1]) + 72 * Int(p[0])
            }
        }
        return CGFloat(sum) / (40 * 255 * 1000)
    }

    /// Composite the moving scrim and wash on a tiny patch before scaling it up.
    /// The extra texel on each side keeps bilinear sampling aligned while moving.
    func draw(_ ctx: CGContext, in rect: CGRect, cutout: CGRect, tone: Tone) {
        let wash = SolidWindowPalette.frostedWindowWashNSColor(isDark: tone == .dark)
        let scale = CGAffineTransform(scaleX: CGFloat(image.width) / bounds.width,
                                      y: CGFloat(image.height) / bounds.height)
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let pixels = rect.applying(scale).insetBy(dx: -1, dy: -1).integral.intersection(extent)
        guard !opaque, !pixels.isEmpty, let space = image.colorSpace,
              let patch = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                                    bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                    bitmapInfo: image.bitmapInfo.rawValue) else {
            ctx.setFillColor(wash.withAlphaComponent(1).cgColor)
            ctx.fill(rect)
            return
        }
        let selection = cutout.isNull ? CGRect.null : cutout.applying(scale)
        patch.translateBy(x: -pixels.minX, y: -pixels.minY)
        patch.interpolationQuality = .none
        patch.draw(image, in: extent)
        let shade = DSColor.Overlay.screenshotScrim(in: .currentDrawing())
        let padded = pixels.insetBy(dx: -5, dy: -5)
        if !padded.intersects(selection) {
            patch.setFillColor(shade)
            patch.fill(pixels)
        } else if !selection.contains(padded.intersection(extent)) {
            // Cast only the blurred shadow of the surrounding scrim into the patch.
            let offset = padded.width
            patch.setShadow(offset: CGSize(width: offset, height: 0), blur: 4, color: shade)
            patch.setFillColor(DSColor.Overlay.screenshotBacking)
            patch.addRect(padded.offsetBy(dx: -offset, dy: 0))
            patch.addRect(padded.intersection(selection).offsetBy(dx: -offset, dy: 0))
            patch.fillPath(using: .evenOdd)
            patch.setShadow(offset: .zero, blur: 0, color: nil)
        }
        patch.setFillColor(wash.withAlphaComponent(tone == .dark ? 0.68 : 0.64).cgColor)
        patch.fill(pixels)
        guard let result = patch.makeImage() else { return }
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.interpolationQuality = .low
        ctx.draw(result, in: pixels.applying(scale.inverted()))
        ctx.restoreGState()
    }
}
