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
    private lazy var ciSource = CIImage(cgImage: image).clampedToExtent()
    private static let patchCapacity = 48
    private var accessOrder: UInt64 = 0
    private(set) var patchRenderCount = 0

    private struct Patch {
        var lastAccess: UInt64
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
        guard viewport.width > 0, viewport.height > 0, viewport.width.isFinite, viewport.height.isFinite else { return nil }
        guard !document.annotations.isEmpty else { return image }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard let space,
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
        if patches.count >= Self.patchCapacity {
            let liveIDs = Set(masks.map(\.id))
            patches = patches.filter { liveIDs.contains($0.key) }
        }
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
        ctx.setLineWidth(item.strokeWidth)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch item.tool {
        case .mosaic: return
        case .rectangle, .roundedRectangle, .ellipse:
            ctx.addPath(item.shapePath)
            ctx.drawPath(using: style.filled ? .fillStroke : .stroke)
        case .line, .pen, .highlighter:
            if item.tool == .highlighter { ctx.setAlpha(0.38) }
            ctx.addPath(item.path)
            ctx.strokePath()
        case .arrow:
            ctx.addPath(item.arrowPath)
            ctx.fillPath()
        case .text:
            drawText(item, in: ctx)
        case .stepNumber:
            let rect = item.bounds
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(ScreenshotAnnotationColor.white.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: rect)
            drawNumber(item, in: rect, context: ctx)
        case .spotlight:
            ctx.stroke(item.bounds)
        case .magnifier:
            let rect = item.bounds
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

    private func drawText(_ item: ScreenshotAnnotation, in ctx: CGContext) {
        guard !item.text.isEmpty else { return }
        let (rect, framesetter) = item.textLayout
        if item.style.textBackground {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.fillPath()
            ctx.setFillColor(item.style.color.contrast)
        }
        let inner = rect.insetBy(dx: ScreenshotAnnotation.textPaddingX, dy: ScreenshotAnnotation.textPaddingY)
        guard !inner.isEmpty else { return }
        ctx.textMatrix = .identity
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(), CGPath(rect: inner, transform: nil), nil)
        CTFrameDraw(frame, ctx)
    }

    private func drawNumber(_ item: ScreenshotAnnotation, in rect: CGRect, context ctx: CGContext) {
        ctx.setFillColor(item.style.color.contrast)
        let line = item.numberLine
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
        accessOrder &+= 1
        if let patch = patches[item.id], patch.kind == kind, patch.strength == strength, patch.area == area {
            patches[item.id]?.lastAccess = accessOrder
            return patch.image
        }
        let source = ciSource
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
        if patches[item.id] == nil, patches.count >= Self.patchCapacity,
           let oldest = patches.min(by: { $0.value.lastAccess < $1.value.lastAccess }) {
            patches.removeValue(forKey: oldest.key)
        }
        patchRenderCount += 1
        patches[item.id] = Patch(lastAccess: accessOrder, area: area, kind: kind, strength: strength, image: result)
        return result
    }
}
