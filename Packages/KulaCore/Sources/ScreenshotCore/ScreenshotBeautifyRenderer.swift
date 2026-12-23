import CoreGraphics
import CoreImage
import Foundation

public enum ScreenshotBeautifyRenderer {
    private static let filters = CIContext(options: [.cacheIntermediates: false])
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func bitmap(_ width: Int, _ height: Int, space: CGColorSpace = sRGB) -> CGContext? {
        guard width > 0, height > 0, width <= 80_000_000 / height else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private struct Bucket {
        var count = 0
        var r = 0, g = 0, b = 0

        mutating func add(_ red: Int, _ green: Int, _ blue: Int) {
            count += 1
            r += red
            g += green
            b += blue
        }

        var score: Int { count * 128 + max(r, g, b) - min(r, g, b) }

        var color: ScreenshotRGBColor {
            guard count > 0 else { return .init(hex: 0x8491ac) }
            return .init(red: UInt8(r / count), green: UInt8(g / count), blue: UInt8(b / count))
        }
    }

    private static func sample(_ image: CGImage, edgesOnly: Bool) -> [Int: Bucket] {
        let size = 64
        guard let ctx = bitmap(size, size), let data = ctx.data else { return [:] }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        var bins = [Int: Bucket]()
        for y in 0..<size {
            let row = data.advanced(by: ctx.bytesPerRow * y).assumingMemoryBound(to: UInt8.self)
            for x in 0..<size {
                if edgesOnly && min(x, y) > 0 && max(x, y) < size - 1 { continue }
                let offset = x * 4
                let alpha = Int(row[offset + 3])
                guard alpha >= 128 else { continue }
                let r = Int(row[offset]) * 255 / alpha
                let g = Int(row[offset + 1]) * 255 / alpha
                let b = Int(row[offset + 2]) * 255 / alpha
                let key = edgesOnly ? 0 : (r >> 5) * 64 + (g >> 5) * 8 + (b >> 5)
                bins[key, default: Bucket()].add(r, g, b)
            }
        }
        return bins
    }

    public static func extractDominantColors(from image: CGImage) -> (primary: ScreenshotRGBColor, secondary: ScreenshotRGBColor) {
        let ranked = sample(image, edgesOnly: false).sorted {
            $0.value.score == $1.value.score ? $0.key < $1.key : $0.value.score > $1.value.score
        }
        let primary = ranked.first?.value.color ?? Bucket().color
        let secondary = ranked.dropFirst().first { entry in
            let c = entry.value.color
            return abs(Int(c.red) - Int(primary.red)) + abs(Int(c.green) - Int(primary.green))
                + abs(Int(c.blue) - Int(primary.blue)) > 60
        }
        return (primary, secondary?.value.color ?? primary)
    }

    public static func adaptiveColors(from image: CGImage) -> [ScreenshotRGBColor] {
        let (a, b) = extractDominantColors(from: image)
        func tone(_ color: ScreenshotRGBColor, _ tint: Int) -> ScreenshotRGBColor {
            let target = ScreenshotRGBColor(hex: tint)
            func blend(_ x: UInt8, _ y: UInt8) -> UInt8 { UInt8((Int(x) * 2 + Int(y) * 3) / 5) }
            return .init(red: blend(color.red, target.red), green: blend(color.green, target.green),
                         blue: blend(color.blue, target.blue))
        }
        return [tone(a, 0x484470), tone(b, 0xd8eff6), tone(a, 0xffc8e7), tone(b, 0x9df5e5)]
    }

    /// Without a selection viewport the document is expressed in original image pixels.
    public static func render(baseImage: CGImage, annotations: ScreenshotAnnotationDocument?,
                              settings: ScreenshotBeautifySettings, backdropImage: CGImage?,
                              viewport: CGRect? = nil) -> CGImage? {
        let source: CGImage
        if let annotations, !annotations.annotations.isEmpty {
            let bounds = viewport ?? CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
            let renderer = ScreenshotAnnotationRenderer(image: baseImage, viewport: bounds)
            guard let marked = renderer.render(annotations) else { return nil }
            source = marked
        } else {
            source = baseImage
        }
        guard settings.isActive else { return source }
        return compose(baseImage, source: source, settings: settings, wallpaper: backdropImage, limit: nil)
    }

    /// Preview only the decoration. The editable vector canvas sits above it at layout.content.
    public static func previewBackground(baseImage: CGImage, settings: ScreenshotBeautifySettings,
                                         backdropImage: CGImage?) -> CGImage? {
        guard settings.isActive else { return nil }
        return compose(baseImage, source: nil, settings: settings, wallpaper: backdropImage, limit: 1600)
    }

    private static func framePath(_ rect: CGRect, radii: ScreenshotCornerRadii) -> CGPath {
        let bottomLeft = CGPoint(x: rect.minX, y: rect.minY)
        let bottomRight = CGPoint(x: rect.maxX, y: rect.minY)
        let topRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let topLeft = CGPoint(x: rect.minX, y: rect.maxY)
        let path = CGMutablePath()
        func corner(_ vertex: CGPoint, toward next: CGPoint, radius: CGFloat) {
            if radius > 0 {
                path.addArc(tangent1End: vertex, tangent2End: next, radius: radius)
            } else {
                path.addLine(to: vertex)
            }
        }
        path.move(to: CGPoint(x: rect.minX + radii.bottomLeft, y: rect.minY))
        corner(bottomRight, toward: topRight, radius: radii.bottomRight)
        corner(topRight, toward: topLeft, radius: radii.topRight)
        corner(topLeft, toward: bottomLeft, radius: radii.topLeft)
        corner(bottomLeft, toward: bottomRight, radius: radii.bottomLeft)
        path.closeSubpath()
        return path
    }

    private static func compose(_ base: CGImage, source: CGImage?, settings: ScreenshotBeautifySettings,
                                wallpaper: CGImage?, limit: CGFloat?) -> CGImage? {
        let layout = ScreenshotBeautifyLayout(image: base, settings: settings)
        let rect = layout.canvas
        let factor = limit.map { min(1, $0 / max(rect.width, rect.height)) } ?? 1
        let width = max(1, Int((rect.width * factor).rounded()))
        let height = max(1, Int((rect.height * factor).rounded()))
        let space = base.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? sRGB
        guard let ctx = bitmap(width, height, space: space) else { return nil }
        ctx.scaleBy(x: CGFloat(width) / rect.width, y: CGFloat(height) / rect.height)
        if layout.outerRadius > 0 {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: layout.outerRadius,
                               cornerHeight: layout.outerRadius, transform: nil))
            ctx.clip()
        }
        drawBackdrop(settings, base: base, wallpaper: wallpaper, in: ctx, rect: rect, scale: factor)
        let path = framePath(layout.frame, radii: layout.cornerRadii)
        let strength = min(1, max(0, settings.shadowIntensity))
        let edge = layout.frame == layout.content ? ScreenshotRGBColor(hex: 0xffffff)
            : sample(base, edgesOnly: true)[0]?.color ?? .init(hex: 0xffffff)
        ctx.setFillColor(edge.cgColor)
        if strength > 0 {
            let blur = min(80, max(0, settings.shadowBlur))
            // Preserve the original 14 px and 3 px offsets at the default 34 px blur.
            let ambient = min(24, max(2, blur * 14 / 34))
            let contact = min(6, max(1, blur * 3 / 34))
            for (offset, softness, opacity) in [(ambient, blur, 0.50), (contact, blur * 0.24, 0.29)] {
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: -offset * factor), blur: softness * factor,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: strength * opacity))
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }
        ctx.addPath(path)
        ctx.clip()
        ctx.fill(layout.frame)
        if let source {
            ctx.interpolationQuality = .none
            ctx.draw(source, in: layout.content)
        }
        return ctx.makeImage()
    }

    private static func drawBackdrop(_ settings: ScreenshotBeautifySettings, base: CGImage, wallpaper: CGImage?,
                                     in ctx: CGContext, rect: CGRect, scale: CGFloat) {
        switch settings.backdrop {
        case .none: return
        case .solid(let color):
            ctx.setFillColor(color.cgColor)
            ctx.fill(rect)
            return
        case .grid(let dark):
            ctx.setFillColor(ScreenshotRGBColor(hex: dark ? 0x1c1e24 : 0xf4f5f8).cgColor)
            ctx.fill(rect)
            ctx.setFillColor(ScreenshotRGBColor(hex: dark ? 0x484b55 : 0xc5c9d3).cgColor)
            for y in stride(from: CGFloat(10), to: rect.height, by: 20) {
                for x in stride(from: CGFloat(10), to: rect.width, by: 20) {
                    ctx.fillEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                }
            }
            return
        case .adaptive: drawGradient(adaptiveColors(from: base), in: ctx, rect: rect)
        case .gradient(let preset): drawGradient(preset.colors, in: ctx, rect: rect)
        case .desktopWallpaper, .bundledWallpaper, .customImage:
            guard let wallpaper else {
                drawGradient(ScreenshotGradientPreset.aurora.colors, in: ctx, rect: rect)
                break
            }
            let blur = settings.backdrop == .desktopWallpaper(blurred: true) && settings.wallpaperBlur == 0
                ? 18 : min(30, max(0, settings.wallpaperBlur))
            let fit = max(rect.width / CGFloat(wallpaper.width), rect.height / CGFloat(wallpaper.height))
            let w = CGFloat(wallpaper.width) * fit, h = CGFloat(wallpaper.height) * fit
            let destination = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
            ctx.interpolationQuality = .high
            if blur > 0 {
                let transform = CGAffineTransform(a: fit * scale, b: 0, c: 0, d: fit * scale,
                                                  tx: destination.minX * scale, ty: destination.minY * scale)
                let soft = CIImage(cgImage: wallpaper).clampedToExtent().transformed(by: transform)
                    .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blur * scale])
                if let result = filters.createCGImage(soft, from: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height)) {
                    ctx.draw(result, in: rect)
                    break
                }
            }
            ctx.draw(wallpaper, in: destination)
        }
        if settings.noiseAmount > 0, let grain {
            ctx.saveGState()
            ctx.setAlpha(min(0.08, settings.noiseAmount))
            ctx.draw(grain, in: CGRect(x: 0, y: 0, width: 192, height: 192), byTiling: true)
            ctx.restoreGState()
        }
    }

    public static func drawGradient(_ colors: [ScreenshotRGBColor], in ctx: CGContext, rect: CGRect) {
        guard let first = colors.first, !rect.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width, y: rect.height)
        let anchors = [CGPoint(x: 0.92, y: 0.95), CGPoint(x: 0.85, y: 0.02), CGPoint(x: 0.04, y: 0.83)]
        ctx.setFillColor(first.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        for (color, point) in zip(colors.dropFirst(), anchors) {
            let stops = [color.cgColor, color.cgColor.copy(alpha: 0)!]
            if let gradient = CGGradient(colorsSpace: sRGB, colors: stops as CFArray, locations: nil) {
                ctx.drawRadialGradient(gradient, startCenter: point, startRadius: 0, endCenter: point,
                                       endRadius: 0.96, options: [])
            }
        }
    }

    // A stable tile keeps the texture identical across exports without allocating a second canvas.
    private static let grain: CGImage? = {
        guard let ctx = bitmap(192, 192), let data = ctx.data else { return nil }
        var state: UInt32 = 187
        for y in 0..<ctx.height {
            let row = data.advanced(by: y * ctx.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<ctx.width {
                state = state &* 1664525 &+ 1013904223
                let value = UInt8(state >> 24)
                let offset = x * 4
                row[offset] = value
                row[offset + 1] = value
                row[offset + 2] = value
                row[offset + 3] = 255
            }
        }
        return ctx.makeImage()
    }()
}
