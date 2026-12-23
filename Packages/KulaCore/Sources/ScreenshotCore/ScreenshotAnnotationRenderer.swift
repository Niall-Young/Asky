import CoreGraphics
import CoreImage
import CoreText
import Foundation

/// One renderer per immutable source. The interactive view and bitmap export use the
/// same drawing commands. Only the CGContext's logical-to-device transform changes.
public final class ScreenshotAnnotationRenderer {
    public let image: CGImage
    public let viewport: CGRect
    private lazy var filters = CIContext(options: [.cacheIntermediates: false])
    private struct Patch {
        let area: CGRect
        let kind: ScreenshotAnnotationStyle.Privacy
        let strength: CGFloat
        let image: CGImage
    }
    private var patches: [UUID: Patch] = [:]

    public init(image: CGImage, viewport: CGRect) {
        self.image = image
        self.viewport = viewport
    }

    private var sx: CGFloat { CGFloat(image.width) / viewport.width }
    private var sy: CGFloat { CGFloat(image.height) / viewport.height }

    public func render(_ document: ScreenshotAnnotationDocument) -> CGImage? {
        guard !document.annotations.isEmpty else { return image }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard viewport.width > 0, viewport.height > 0, let space,
              let ctx = CGContext(data: nil, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: sx, y: sy)
        ctx.translateBy(x: -viewport.minX, y: -viewport.minY)
        draw(document.annotations, in: ctx)
        return ctx.makeImage()
    }

    public func draw(_ annotations: [ScreenshotAnnotation], in ctx: CGContext) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: viewport)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: viewport)
        let masks = annotations.filter { $0.tool == .mosaic }
        patches = patches.filter { key, _ in masks.contains { $0.id == key } }
        let lights = annotations.filter { $0.tool == .spotlight }
        if !lights.isEmpty {
            ctx.saveGState()
            // Intersect complements so overlapping spotlights form one bright region.
            for item in lights {
                ctx.addRect(viewport)
                ctx.addRect(item.bounds)
                ctx.clip(using: .evenOdd)
            }
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.54))
            ctx.fill(viewport)
            ctx.restoreGState()
        }
        for item in annotations where item.tool != .mosaic {
            draw(item, masks: masks, in: ctx)
        }
        // A later lens or vector must never restore pixels underneath a privacy mask.
        for mask in masks { drawPrivacy(mask, in: ctx) }
    }

    private func draw(_ item: ScreenshotAnnotation, masks: [ScreenshotAnnotation], in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let style = item.style
        let color = style.color.cgColor
        let rect = item.bounds
        ctx.setLineWidth(item.strokeWidth)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch item.tool {
        case .select, .mosaic: return
        case .rectangle, .roundedRectangle, .ellipse:
            if item.tool == .ellipse {
                ctx.addEllipse(in: rect)
            } else if item.tool == .roundedRectangle {
                let radius = min(14, min(rect.width, rect.height) / 4)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            } else {
                ctx.addRect(rect)
            }
            ctx.drawPath(using: style.filled ? .fillStroke : .stroke)
        case .line, .pen, .highlighter:
            if item.tool == .highlighter { ctx.setAlpha(0.38) }
            ctx.addPath(item.path)
            ctx.strokePath()
        case .arrow:
            let head = item.arrowHead
            ctx.saveGState()
            ctx.addRect(viewport)
            ctx.addPath(head)
            ctx.clip(using: .evenOdd)
            ctx.addPath(item.path)
            ctx.strokePath()
            ctx.restoreGState()
            ctx.addPath(head)
            ctx.drawPath(using: style.arrow == .hollow ? .stroke : .fillStroke)
            if item.hasText { drawLabel(item, in: ctx) }
        case .text:
            drawLabel(item, in: ctx)
        case .stepNumber:
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(ScreenshotAnnotationColor.white.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: rect)
            drawLabel(item, in: ctx)
        case .spotlight:
            ctx.stroke(rect)
        case .magnifier:
            guard rect.width > 0 else { return }
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 7,
                          color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
            ctx.setFillColor(ScreenshotAnnotationColor.white.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addEllipse(in: rect)
            ctx.clip()
            ctx.translateBy(x: -rect.midX, y: -rect.midY)
            ctx.scaleBy(x: 2, y: 2)
            ctx.draw(image, in: viewport)
            for mask in masks { drawPrivacy(mask, in: ctx) }
            ctx.restoreGState()
            ctx.setLineWidth(2)
            ctx.setStrokeColor(ScreenshotAnnotationColor.white.cgColor)
            ctx.strokeEllipse(in: rect)
        }
    }

    private func drawLabel(_ item: ScreenshotAnnotation, in ctx: CGContext) {
        let isNumber = item.tool == .stepNumber
        guard isNumber || !item.text.isEmpty else { return }
        let rect = isNumber ? item.bounds : item.textRect
        if !isNumber && item.style.textBackground {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.fillPath()
        }
        if isNumber || item.style.textBackground { ctx.setFillColor(item.style.color.contrast) }
        let line = item.line
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: rect.midX - width / 2, y: rect.midY - (ascent - descent) / 2)
        CTLineDraw(line, ctx)
    }

    private func drawPrivacy(_ item: ScreenshotAnnotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let clip = item.isStroke
            ? item.path.copy(strokingWithWidth: item.strokeWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
            : CGPath(rect: item.bounds, transform: nil)
        let region = clip.boundingBoxOfPath.intersection(viewport)
        guard !region.isEmpty else { return }
        ctx.addPath(clip)
        ctx.clip()
        let area = CGRect(x: (region.minX - viewport.minX) * sx, y: (region.minY - viewport.minY) * sy,
                          width: region.width * sx, height: region.height * sy).integral
        guard let patch = filteredPatch(item, area: area) else {
            ctx.setFillColor(ScreenshotAnnotationColor.black.cgColor)
            ctx.fill(region)
            return
        }
        ctx.setBlendMode(.copy)
        ctx.draw(patch, in: CGRect(x: viewport.minX + area.minX / sx, y: viewport.minY + area.minY / sy,
                                   width: area.width / sx, height: area.height / sy))
    }

    private func filteredPatch(_ item: ScreenshotAnnotation, area: CGRect) -> CGImage? {
        let kind = item.style.privacy
        let strength = max(2, item.style.strength * sx)
        if let patch = patches[item.id], patch.kind == kind, patch.strength == strength, patch.area == area {
            return patch.image
        }
        let source = CIImage(cgImage: image).clampedToExtent()
        let output: CIImage
        switch kind {
        case .pixelate:
            output = source.applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: strength, kCIInputCenterKey: CIVector(x: strength / 2, y: strength / 2),
            ])
        case .blur:
            output = source.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: strength])
        }
        guard let result = filters.createCGImage(output.cropped(to: area), from: area) else { return nil }
        // Limit retained textures when the document contains many large redactions.
        if patches.count >= 8 { patches.removeAll() }
        patches[item.id] = Patch(area: area, kind: kind, strength: strength, image: result)
        return result
    }
}
