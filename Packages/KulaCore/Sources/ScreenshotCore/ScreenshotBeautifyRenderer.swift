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
        // Clip before casting shadows so both the native alpha and the user's corner
        // radii shape the silhouette. Decoration-only previews retain their white placeholder.
        var caster = source
        if let source, strength > 0, layout.cornerRadii != .zero {
            guard let clipped = bitmap(Int(layout.frame.width), Int(layout.frame.height), space: space) else { return nil }
            clipped.translateBy(x: -layout.frame.minX, y: -layout.frame.minY)
            clipped.addPath(path)
            clipped.clip()
            clipped.interpolationQuality = layout.renderScale < 1 ? .high : .none
            clipped.draw(source, in: layout.content)
            guard let image = clipped.makeImage() else { return nil }
            caster = image
        }
        if strength > 0 {
            let blur = min(80, max(0, settings.shadowBlur))
            let ambient = min(24, max(2, blur * 14 / 34))
            let contact = min(6, max(1, blur * 3 / 34))
            // Move only the caster outside the bitmap. Drawing it once per shadow
            // would make translucent pixels more opaque with each pass.
            let shift = layout.frame.maxX
            for (offset, softness, opacity) in [(ambient, blur, 0.50), (contact, blur * 0.24, 0.29)] {
                ctx.saveGState()
                ctx.translateBy(x: -shift, y: 0)
                ctx.setShadow(offset: CGSize(width: shift * factor, height: -offset * factor * layout.renderScale),
                              blur: softness * factor * layout.renderScale,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: strength * opacity))
                if let caster {
                    ctx.draw(caster, in: layout.content)
                } else {
                    ctx.addPath(path)
                    ctx.fillPath()
                }
                ctx.restoreGState()
            }
        }
        if let caster {
            if strength == 0 {
                ctx.addPath(path)
                ctx.clip()
            }
            ctx.interpolationQuality = layout.renderScale < 1 ? .high : .none
            ctx.draw(caster, in: layout.content)
        } else {
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.addPath(path)
            ctx.fillPath()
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
        case .artisticWallpaper(let preset):
            drawArtisticWallpaper(preset, in: ctx, rect: rect)
            if settings.wallpaperBlur > 0, let image = ctx.makeImage() {
                drawBlurred(image, transform: .identity, radius: min(30, settings.wallpaperBlur) * scale,
                            in: ctx, rect: rect)
            }
        case .desktopWallpaper, .bundledWallpaper, .systemWallpaper, .customImage:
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
                if drawBlurred(wallpaper, transform: transform, radius: blur * scale, in: ctx, rect: rect) { break }
            }
            ctx.draw(wallpaper, in: destination)
        }
    }

    @discardableResult
    private static func drawBlurred(_ image: CGImage, transform: CGAffineTransform, radius: CGFloat,
                                    in ctx: CGContext, rect: CGRect) -> Bool {
        let soft = CIImage(cgImage: image).clampedToExtent().transformed(by: transform)
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
        guard let result = filters.createCGImage(soft, from: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        else { return false }
        ctx.draw(result, in: rect)
        return true
    }

    public static func drawArtisticWallpaper(_ preset: ScreenshotArtisticWallpaper, in ctx: CGContext, rect: CGRect) {
        guard !rect.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width, y: rect.height)
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

        func color(_ hex: Int, _ opacity: CGFloat) -> CGColor {
            ScreenshotRGBColor(hex: hex).cgColor.copy(alpha: opacity)!
        }
        func mesh(_ base: Int, _ sky: Int, _ right: Int, _ left: Int) {
            drawGradient([base, sky, right, left].map(ScreenshotRGBColor.init(hex:)), in: ctx, rect: unit)
        }
        func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ hex: Int, _ opacity: CGFloat) {
            let center = CGPoint(x: x, y: y)
            let stops = [color(hex, opacity), color(hex, opacity * 0.32), color(hex, 0)]
            guard let gradient = CGGradient(colorsSpace: sRGB, colors: stops as CFArray, locations: nil) else { return }
            ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: radius, options: [])
        }
        // Each fold has a luminous rim, a shaded face and a transparent trailing edge.
        func fold(_ start: CGFloat, _ first: CGFloat, _ second: CGFloat, _ end: CGFloat,
                  _ light: Int, _ shade: Int, _ alpha: CGFloat = 0.85) {
            let rim = CGMutablePath()
            rim.move(to: CGPoint(x: 0, y: start))
            rim.addCurve(to: CGPoint(x: 1, y: end), control1: CGPoint(x: 0.36, y: first),
                         control2: CGPoint(x: 0.66, y: second))
            let path = rim.mutableCopy() ?? CGMutablePath()
            path.addLine(to: CGPoint(x: 1, y: -0.1))
            path.addLine(to: CGPoint(x: 0, y: -0.1))
            path.closeSubpath()
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.addPath(path)
            ctx.clip()
            let stops = [color(light, alpha), color(shade, alpha), color(light, 0)]
            if let gradient = CGGradient(colorsSpace: sRGB, colors: stops as CFArray, locations: [0, 0.44, 1]) {
                let top = CGPoint(x: 0.5, y: (start + end) / 2 + 0.17)
                let bottom = CGPoint(x: 0.5 + (end - start) * 0.55, y: top.y - 0.63)
                ctx.drawLinearGradient(gradient, start: top, end: bottom, options: .drawsBeforeStartLocation)
            }
            ctx.addPath(rim)
            ctx.setLineWidth(0.003)
            ctx.setStrokeColor(color(light, alpha))
            ctx.strokePath()
        }

        switch preset {
        case .silkViolet:
            mesh(0x241253, 0xf2cdff, 0x6428cc, 0x7575ed)
            fold(0.96, 0.05, 1.12, 0.43, 0xfdeaff, 0x6e43dc)
            fold(0.78, -0.28, 1.13, 0.19, 0xf4baff, 0x3921a9)
            fold(0.52, -0.34, 0.88, 0.04, 0xb59cff, 0x230c6c)
            glow(0.12, 0.63, 0.38, 0xffdbfa, 0.58)
        case .silkSunset:
            mesh(0x751a55, 0xffedd0, 0xff7053, 0xff9080)
            fold(0.27, 1.38, 0.03, 1.1, 0xffedbd, 0xf74b64)
            fold(0.04, 1.17, -0.14, 0.97, 0xffac95, 0xb31958)
            fold(-0.1, 0.76, -0.09, 0.72, 0xffcb7c, 0x6a155f)
            glow(0.87, 0.79, 0.44, 0xffdd80, 0.88)
        case .prismFrost:
            mesh(0x6478c7, 0xefffff, 0x73dbf4, 0xb8b2ff)
            fold(0.9, 0.48, 0.25, -0.08, 0xf5ffff, 0x4289ce)
            fold(0.24, 0.5, 0.77, 1.04, 0xffffff, 0x7f9ae0, 0.7)
            fold(0.74, 0.64, 0.41, 0.27, 0xbcffff, 0x678cca, 0.62)
            glow(0.32, 0.63, 0.33, 0xffffff, 0.85)
        case .auroraMist:
            mesh(0x0b183b, 0x434ba4, 0x18598c, 0x157d87)
            fold(0.89, -0.12, 1.23, 0.68, 0x77ffdb, 0x112557)
            fold(0.8, -0.19, 1.08, 0.56, 0x83ffda, 0x0d2550, 0.6)
            glow(0.15, 0.58, 0.52, 0x4dffbe, 0.78)
            glow(0.8, 0.74, 0.54, 0xb596ff, 0.74)
            fold(0.28, 0.2, 0.07, 0.31, 0x436e98, 0x061638)
        case .oceanWave:
            mesh(0x002655, 0x57d9f0, 0x1873aa, 0x134190)
            fold(0.62, 0.07, 1.53, 0.73, 0x9efaff, 0x096ab9)
            fold(0.56, 0.01, 1.37, 0.54, 0x68ebff, 0x04398c)
            fold(0.45, -0.27, 1.22, 0.26, 0x64dcee, 0x022469)
            glow(0.94, 0.49, 0.42, 0x00d6c5, 0.56)
        case .sandDunes:
            mesh(0xac5432, 0xffe4b8, 0xe49361, 0xf5b88d)
            glow(0.23, 0.83, 0.42, 0xfff6c6, 1)
            fold(0.51, 0.98, 0.35, 0.52, 0xffebbf, 0xcd7549)
            fold(0.41, 0.24, 0.66, 0.7, 0xffcf94, 0xa3492d)
            fold(0.58, 0.46, 0.13, 0.17, 0xffdbac, 0xca653a)
            fold(0.04, 0.3, 0.12, 0.42, 0xfda767, 0x873029)
        case .cosmicNight:
            mesh(0x05071b, 0x26165a, 0x191440, 0x11214d)
            glow(0.87, 0.32, 0.6, 0x6a39c9, 0.84)
            glow(0.21, 0.68, 0.48, 0x216ee6, 0.55)
            for i in 1...135 {
                let x = CGFloat((i * 137) % 331) / 331
                let y = CGFloat((i * i * 47) % 347) / 347
                let diameter = CGFloat(1 + i % 4) * 0.00067
                ctx.setFillColor(color(0xf0eeff, 0.25 + CGFloat(i % 6) / 9))
                ctx.fillEllipse(in: CGRect(x: x, y: y, width: diameter, height: diameter))
            }
            fold(-0.19, 0.36, 0.46, 0.39, 0xb596ff, 0x08071f, 1)
            fold(-0.2, 0.33, 0.44, 0.38, 0x463c9c, 0x06041b, 1)
        case .roseQuartz:
            mesh(0xb6638d, 0xffebf2, 0xeeabac, 0xffcfc2)
            fold(1.06, 0.74, 0.42, -0.11, 0xfff4ef, 0xde7893)
            fold(0.08, 0.32, 0.41, 0.97, 0xfffeeb, 0xeb8eaf)
            fold(0.74, 0.12, 0.29, 0.05, 0xffe1ee, 0xba5a86)
            glow(0.72, 0.76, 0.44, 0xfff7e5, 0.92)
        case .emeraldFlow:
            mesh(0x002622, 0xa3efab, 0x09604c, 0x05867e)
            ctx.translateBy(x: 1, y: 0)
            ctx.rotate(by: .pi / 2)
            fold(0.12, 1.41, 0.14, 0.98, 0xb5ff97, 0x027866)
            fold(0.04, 1.16, -0.08, 0.82, 0x80ffc8, 0x005645)
            fold(-0.05, 0.97, -0.44, 0.72, 0x4bdeb1, 0x003638)
            glow(0.82, 0.35, 0.41, 0x91f574, 0.53)
        case .studioMono:
            mesh(0x121318, 0xe3e5e7, 0x555760, 0x979ba2)
            fold(1.12, 0.15, 0.18, 1.06, 0xf7f8fa, 0x15171b)
            fold(0.92, -0.08, 0.11, 0.83, 0xbcbec3, 0x090a0c)
            fold(0.61, -0.07, -0.01, 0.54, 0x989ca1, 0x060608)
            glow(0.94, 0.93, 0.58, 0xffffff, 0.44)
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
