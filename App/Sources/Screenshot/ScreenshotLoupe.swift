import AppKit
import CoreText
import ScreenshotCore
import ToolService

/// Both readouts use the canvas's unflipped, display-local coordinates.
@MainActor
struct ScreenshotLoupe {
    private typealias Text = ScreenshotOverlayTextRenderer
    private static let value = Text.Style(size: 13, weight: .semibold, alpha: 1)
    private static let numbers = Text.Style(size: 11.5, weight: .medium, alpha: 0.82)
    private static let dimensions = Text.Style(size: 12, weight: .semibold, alpha: 1)
    private static let hint = Text.Style(size: 11, weight: .regular, alpha: 0.8).line(L10n.text("复制色值"))
    private static let key = Text.Style(size: 11, weight: .semibold, alpha: 1).line("C")
    private static let cell: CGFloat = 10
    private static let footer: CGFloat = 62
    private static let shadowInset: CGFloat = 12
    private let columns: Int
    private let grid: CGPath
    private let format: ScreenColorFormat
    private let size: CGSize
    private let background: CGImage?

    init(format: ScreenColorFormat, displaySize: CGSize) {
        self.format = format
        // Reserve a stable width for the longest notation, even while the digits change.
        let example: String = switch format {
        case .hex: "#FFFFFF"
        case .rgb: "rgb(255, 255, 255)"
        case .rgba: "rgba(255, 255, 255, 1)"
        case .hsl: "hsl(359.99, 99.99%, 99.99%)"
        case .hsla: "hsla(359.99, 99.99%, 99.99%, 1)"
        }
        let coordinates = Self.coordinates(x: displaySize.width, y: displaySize.height)
        let width = max(190, Self.value.line(example).size.width + 52,
                        coordinates.size.width + Self.hint.size.width + 2 * 13 + 25 + 14)
        columns = Int(ceil(width / Self.cell)) | 1
        size = CGSize(width: CGFloat(columns) * Self.cell, height: 11 * Self.cell + Self.footer)
        background = Self.makeBackground(size)
        let lines = CGMutablePath()
        for x in 1..<columns {
            lines.addRect(CGRect(x: CGFloat(x) * Self.cell, y: 0, width: 0.5, height: 11 * Self.cell))
        }
        for y in 1..<11 {
            lines.addRect(CGRect(x: 0, y: CGFloat(y) * Self.cell, width: CGFloat(columns) * Self.cell, height: 0.5))
        }
        grid = lines
    }

    func box(at point: CGPoint, within bounds: CGRect) -> CGRect {
        let origin = ScreenshotCropGeometry.loupeOrigin(for: point, loupeSize: size, within: bounds)
        return CGRect(x: origin.x.rounded(), y: origin.y.rounded(), width: size.width, height: size.height)
    }

    private static func path(_ rect: CGRect, radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    // The shadow blur dominates drawing time. Rasterize just the invariant backing once per
    // canvas at 2x. The magnified pixels, crosshair, rim and type stay at native resolution.
    private static func makeBackground(_ size: CGSize) -> CGImage? {
        let rect = CGRect(x: shadowInset, y: shadowInset, width: size.width, height: size.height)
        guard let ctx = CGContext(data: nil, width: Int(size.width + 2 * shadowInset) * 2,
                                  height: Int(size.height + 2 * shadowInset) * 2,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: 2, y: 2)
        backing(ctx, path: path(rect, radius: 14))
        return ctx.makeImage()
    }

    private static func backing(_ ctx: CGContext, path: CGPath) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: CGColor(gray: 0, alpha: 0.32))
        ctx.setFillColor(CGColor(srgbRed: 0.105, green: 0.11, blue: 0.13, alpha: 0.94))
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func rim(_ ctx: CGContext, box: CGRect, radius: CGFloat) {
        for (inset, gray, alpha): (CGFloat, CGFloat, CGFloat) in [(-0.25, 0, 0.64), (0.25, 1, 0.35)] {
            ctx.addPath(path(box.insetBy(dx: inset, dy: inset), radius: radius - inset))
            ctx.setStrokeColor(CGColor(gray: gray, alpha: alpha))
            ctx.setLineWidth(0.5)
            ctx.strokePath()
        }
    }

    func draw(_ ctx: CGContext, box: CGRect, pointer: CGPoint, frame: CapturedDisplayFrame, sample: SampledRGB) {
        let image = frame.image
        guard let pixel = ScreenshotCropGeometry.pixelPoint(
            for: pointer, screenFrame: CGRect(origin: .zero, size: frame.screenFrame.size),
            imagePixelSize: CGSize(width: image.width, height: image.height)
        ) else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        let outline = Self.path(box, radius: 14)
        if let background {
            ctx.draw(background, in: box.insetBy(dx: -Self.shadowInset, dy: -Self.shadowInset))
        } else {
            Self.backing(ctx, path: outline)
        }
        ctx.saveGState()
        ctx.addPath(outline)
        ctx.clip()
        let preview = CGRect(x: box.minX, y: box.minY + Self.footer, width: box.width, height: box.height - Self.footer)
        ctx.translateBy(x: preview.minX, y: preview.minY)
        // Clip the source, never shift its center at a display edge. CGImage rows start at the top.
        let source = CGRect(x: pixel.x - columns / 2, y: pixel.y - 5, width: columns, height: 11)
        let crop = source.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if let patch = image.cropping(to: crop) {
            ctx.interpolationQuality = .none
            ctx.draw(patch, in: CGRect(x: (crop.minX - source.minX) * Self.cell,
                                       y: (source.maxY - crop.maxY) * Self.cell,
                                       width: crop.width * Self.cell, height: crop.height * Self.cell))
        }
        ctx.saveGState()
        ctx.addRect(CGRect(origin: .zero, size: preview.size))
        ctx.addRect(CGRect(x: preview.width / 2 - 5, y: preview.height / 2 - 5, width: 10, height: 10))
        ctx.clip(using: .evenOdd)
        ctx.addPath(grid)
        ctx.setFillColor(CGColor(gray: 0.46, alpha: 0.27))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.translateBy(x: preview.width / 2, y: preview.height / 2)
        let target = CGMutablePath()
        target.addRect(CGRect(x: -6, y: -6, width: 12, height: 12))
        for sign: CGFloat in [-1, 1] {
            target.move(to: CGPoint(x: sign * 10, y: 0))
            target.addLine(to: CGPoint(x: sign * 20, y: 0))
            target.move(to: CGPoint(x: 0, y: sign * 10))
            target.addLine(to: CGPoint(x: 0, y: sign * 20))
        }
        ctx.setLineCap(.round)
        for (width, gray): (CGFloat, CGFloat) in [(2, 0), (1, 1)] {
            ctx.addPath(target)
            ctx.setStrokeColor(CGColor(gray: gray, alpha: gray == 0 ? 0.85 : 1))
            ctx.setLineWidth(width)
            ctx.strokePath()
        }
        ctx.restoreGState()
        drawReadout(ctx, box: box, pointer: pointer, height: frame.screenFrame.height, sample: sample)
        Self.rim(ctx, box: box, radius: 14)
    }

    private static func coordinates(x: CGFloat, y: CGFloat) -> Text.MeasuredLine {
        numbers.line("X \(Int(x))   Y \(Int(y))")
    }

    private func drawReadout(_ ctx: CGContext, box: CGRect, pointer: CGPoint, height: CGFloat, sample: SampledRGB) {
        let left = box.minX + 13
        let right = box.maxX - 13
        let swatch = CGRect(x: left, y: box.minY + 34, width: 17, height: 17)
        ctx.addPath(Self.path(swatch, radius: 5))
        ctx.setFillColor(CGColor(srgbRed: CGFloat(sample.red) / 255, green: CGFloat(sample.green) / 255,
                                 blue: CGFloat(sample.blue) / 255, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.44))
        ctx.setLineWidth(0.5)
        ctx.drawPath(using: .fillStroke)
        let color = ScreenColor(red: sample.red, green: sample.green, blue: sample.blue)
        Self.value.line(color.formatted(format)).draw(ctx, x: swatch.maxX + 8, midY: swatch.midY)
        let midY = box.minY + 18
        Self.coordinates(x: pointer.x, y: height - pointer.y).draw(ctx, x: left, midY: midY)
        let hintX = right - Self.hint.size.width
        let keycap = CGRect(x: hintX - 25, y: midY - 8, width: 19, height: 16)
        ctx.addPath(Self.path(keycap, radius: 4))
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.12))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.32))
        ctx.drawPath(using: .fillStroke)
        Self.key.draw(ctx, x: keycap.midX - Self.key.size.width / 2, midY: midY)
        Self.hint.draw(ctx, x: hintX, midY: midY)
    }

    static func drawBadge(_ ctx: CGContext, dimensions: String, label: String,
                          rect: CGRect, bounds: CGRect, avoiding loupe: CGRect?) {
        let value = Self.dimensions.line(dimensions)
        let safe = bounds.insetBy(dx: 10, dy: 10)
        let maxLabel = min(220, safe.width - value.size.width - 42)
        let context = numbers.line(label, limit: maxLabel)
        let gap: CGFloat = context.size.width > 0 ? 18 : 0
        let size = CGSize(width: value.size.width + context.size.width + gap + 24, height: 27)
        let box = badgeRect(size: size, rect: rect, safe: safe, avoiding: loupe)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        backing(ctx, path: path(box, radius: 13.5))
        rim(ctx, box: box, radius: 13.5)
        let x = box.maxX - 12 - value.size.width
        if gap > 0 {
            context.draw(ctx, x: box.minX + 12, midY: box.midY)
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.25))
            ctx.fill(CGRect(x: x - 9, y: box.midY - 6, width: 0.5, height: 12))
        }
        value.draw(ctx, x: x, midY: box.midY)
    }

    static func badgeRect(size: CGSize, rect: CGRect, safe: CGRect, avoiding loupe: CGRect?) -> CGRect {
        let top = rect.maxY + 9
        let preferred = top + size.height <= safe.maxY ? top : rect.maxY - size.height - 9
        let obstacle = loupe?.insetBy(dx: -8, dy: -8) ?? .null
        for y in [preferred, rect.minY - size.height - 9, safe.maxY - size.height, safe.minY] {
            for x in [rect.minX, rect.maxX - size.width, safe.minX, safe.maxX - size.width] {
                let box = CGRect(x: min(max(x.rounded(), safe.minX), safe.maxX - size.width),
                                 y: min(max(y.rounded(), safe.minY), safe.maxY - size.height),
                                 width: size.width, height: size.height)
                if !box.intersects(obstacle) { return box }
            }
        }
        return CGRect(origin: safe.origin, size: size)
    }
}
