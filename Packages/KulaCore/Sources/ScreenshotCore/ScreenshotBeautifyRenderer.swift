import CoreGraphics
import CoreImage
import Foundation

public enum ScreenshotBeautifyRenderer {
    private static let filters = CIContext(options: [.cacheIntermediates: false])
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func bitmap(_ width: Int, _ height: Int, space: CGColorSpace) -> CGContext? {
        guard width > 0, height > 0, width <= 80_000_000 / height else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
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
        drawBackdrop(settings, wallpaper: wallpaper, in: ctx, rect: rect, scale: factor)
        let path = framePath(layout.frame, radii: layout.cornerRadii)
        let strength = min(1, max(0, settings.shadowIntensity))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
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

    private static func drawBackdrop(_ settings: ScreenshotBeautifySettings, wallpaper: CGImage?,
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
}
