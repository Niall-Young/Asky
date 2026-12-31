import AppKit
import CoreText
import ScreenshotCore
import SwiftUI
import ToolService

/// Both readouts use the canvas's unflipped, display-local coordinates.
@MainActor
final class ScreenshotLoupe {
    private typealias Text = ScreenshotOverlayTextRenderer
    private static let numbers = Text.Style(.caption)
    private static let hint = Text.Style(.caption).line(L10n.text("复制色值"))
    private static let key = Text.Style(.kbd).line("C")
    private static let radius = DSRadius.xxl
    private static let badgeRadius = DSRadius.md
    private static let cell: CGFloat = 10
    private static let footer = 2 * DSTypography.Token.caption.lineHeight + 2 * DSSpacing.sm + DSSpacing.xs
    private static let shadowInset: CGFloat = 12
    private let columns: Int
    private let grid: CGPath
    private let format: ScreenColorFormat
    private let size: CGSize
    private let background: CGImage?
    private let frame: CapturedDisplayFrame
    private let frost: ScreenshotFrost?
    private var footerTone: ScreenshotFrost.Tone?
    private var badgeTone: ScreenshotFrost.Tone?
    private var badgeShadow: (size: CGSize, image: CGImage?)?

    init(format: ScreenColorFormat, frame: CapturedDisplayFrame) {
        self.frame = frame
        frost = ScreenshotFrost(frame: frame)
        let displaySize = frame.screenFrame.size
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
        let width = max(190, Self.numbers.line(example).size.width + 52,
                        coordinates.size.width + Self.hint.size.width + 2 * DSSpacing.md + DSSizing.keycap + DSSpacing.accessoryGap + DSSpacing.md)
        columns = Int(ceil(width / Self.cell)) | 1
        size = CGSize(width: CGFloat(columns) * Self.cell, height: 11 * Self.cell + Self.footer)
        background = Self.makeBackground(size, radius: Self.radius)
        let lines = CGMutablePath()
        for x in 1..<columns {
            lines.addRect(CGRect(x: CGFloat(x) * Self.cell, y: 0, width: DSBorderWidth.hairline, height: 11 * Self.cell))
        }
        for y in 1..<11 {
            lines.addRect(CGRect(x: 0, y: CGFloat(y) * Self.cell, width: CGFloat(columns) * Self.cell, height: DSBorderWidth.hairline))
        }
        grid = lines
    }

    func box(at point: CGPoint, within bounds: CGRect) -> CGRect {
        let origin = ScreenshotCropGeometry.loupeOrigin(for: point, loupeSize: size, within: bounds)
        return CGRect(x: origin.x.rounded(), y: origin.y.rounded(), width: size.width, height: size.height)
    }

    /// Within one frozen window only the magnifier and a displaced badge can move.
    /// Include the cached shadows in the dirty rectangles, even when the loupe flips sides.
    func invalidateMovement(in view: NSView, from old: CGPoint, to new: CGPoint, cutout: CGRect?) {
        let before = box(at: old, within: view.bounds)
        let after = box(at: new, within: view.bounds)
        func invalidate(_ box: CGRect) {
            view.setNeedsDisplay(box.insetBy(dx: -Self.shadowInset, dy: -Self.shadowInset))
        }
        invalidate(before)
        invalidate(after)
        guard let cutout, let size = badgeShadow?.size else { return }
        let safe = view.bounds.insetBy(dx: 10, dy: 10)
        let previous = Self.badgeRect(size: size, rect: cutout, safe: safe, avoiding: before)
        let next = Self.badgeRect(size: size, rect: cutout, safe: safe, avoiding: after)
        if previous != next {
            invalidate(previous)
            invalidate(next)
        }
    }

    private static func path(_ rect: CGRect, radius: CGFloat) -> CGPath {
        DSRadius.shape(radius).path(in: rect).cgPath
    }

    // The shadow blur dominates drawing time. Rasterize just the invariant backing once per
    // canvas at 2x. The magnified pixels, crosshair, rim and type stay at native resolution.
    private static func makeBackground(_ size: CGSize, radius: CGFloat) -> CGImage? {
        let rect = CGRect(x: shadowInset, y: shadowInset, width: size.width, height: size.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: Int(size.width + 2 * shadowInset) * 2,
                                  height: Int(size.height + 2 * shadowInset) * 2,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: 2, y: 2)
        backing(ctx, path: path(rect, radius: radius))
        return ctx.makeImage()
    }

    private static func backing(_ ctx: CGContext, path: CGPath) {
        ctx.saveGState()
        DSElevation.screenshotReadout(in: ctx)
        ctx.setFillColor(DSColor.Overlay.screenshotBacking)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func glass(_ ctx: CGContext, in rect: CGRect, cutout: CGRect,
                       previous: inout ScreenshotFrost.Tone?) -> ScreenshotFrost.Tone {
        guard let frost else { return .dark }
        let tone = ScreenshotFrost.Tone.inverted(over: frost.brightness(in: rect), previous: previous)
        previous = tone
        frost.draw(ctx, in: rect, cutout: cutout, tone: tone)
        return tone
    }

    private static func rim(_ ctx: CGContext, box: CGRect, radius: CGFloat, tone: ScreenshotFrost.Tone) {
        let half = DSBorderWidth.hairline / 2
        for (inset, color) in [(-half, tone.palette.border), (half, tone.palette.rim)] {
            ctx.addPath(path(box.insetBy(dx: inset, dy: inset), radius: radius - inset))
            ctx.setStrokeColor(color)
            ctx.setLineWidth(DSBorderWidth.hairline)
            ctx.strokePath()
        }
    }

    func draw(_ ctx: CGContext, box: CGRect, pointer: CGPoint, sample: SampledRGB, cutout: CGRect) {
        let image = frame.image
        guard let pixel = ScreenshotCropGeometry.pixelPoint(
            for: pointer, screenFrame: CGRect(origin: .zero, size: frame.screenFrame.size),
            imagePixelSize: CGSize(width: image.width, height: image.height)
        ) else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        let outline = Self.path(box, radius: Self.radius)
        if let background {
            ctx.draw(background, in: box.insetBy(dx: -Self.shadowInset, dy: -Self.shadowInset))
        } else {
            Self.backing(ctx, path: outline)
        }
        ctx.saveGState()
        ctx.addPath(outline)
        ctx.clip()
        let preview = CGRect(x: box.minX, y: box.minY + Self.footer, width: box.width, height: box.height - Self.footer)
        let footer = CGRect(x: box.minX, y: box.minY, width: box.width, height: Self.footer)
        let tone = glass(ctx, in: footer, cutout: cutout, previous: &footerTone)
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
        ctx.setFillColor(DSColor.Overlay.screenshotGrid)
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
        for (width, color) in [(2 * DSBorderWidth.regular, DSColor.Overlay.screenshotTarget),
                               (DSBorderWidth.regular, DSColor.Overlay.screenshotEdge)] {
            ctx.addPath(target)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            ctx.strokePath()
        }
        ctx.restoreGState()
        ctx.setFillColor(tone.palette.border)
        ctx.fill(CGRect(x: footer.minX, y: footer.maxY - DSBorderWidth.hairline, width: footer.width, height: DSBorderWidth.hairline))
        drawReadout(ctx, box: box, pointer: pointer, sample: sample, tone: tone)
        Self.rim(ctx, box: box, radius: Self.radius, tone: tone)
    }

    private static func coordinates(x: CGFloat, y: CGFloat) -> Text.MeasuredLine {
        numbers.line("X \(Int(x))   Y \(Int(y))")
    }

    private func drawReadout(_ ctx: CGContext, box: CGRect, pointer: CGPoint,
                             sample: SampledRGB, tone: ScreenshotFrost.Tone) {
        let left = box.minX + DSSpacing.md
        let right = box.maxX - DSSpacing.md
        let lineCenter = DSSpacing.sm + DSTypography.Token.caption.lineHeight / 2
        let swatch = CGRect(x: left, y: box.minY + Self.footer - lineCenter - DSSizing.cellIconSize / 2,
                            width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
        ctx.addPath(Self.path(swatch, radius: DSRadius.xs))
        ctx.setFillColor(CGColor(srgbRed: CGFloat(sample.red) / 255, green: CGFloat(sample.green) / 255,
                                 blue: CGFloat(sample.blue) / 255, alpha: 1))
        ctx.setStrokeColor(tone.palette.border)
        ctx.setLineWidth(DSBorderWidth.hairline)
        ctx.drawPath(using: .fillStroke)
        let color = ScreenColor(red: sample.red, green: sample.green, blue: sample.blue)
        Self.numbers.line(color.formatted(format)).draw(ctx, x: swatch.maxX + 8, midY: swatch.midY, color: tone.palette.primary)
        let midY = box.minY + lineCenter
        Self.coordinates(x: pointer.x, y: frame.screenFrame.height - pointer.y)
            .draw(ctx, x: left, midY: midY, color: tone.palette.secondary)
        let hintX = right - Self.hint.size.width
        let keycap = CGRect(x: hintX - DSSizing.keycap - DSSpacing.accessoryGap, y: midY - DSSizing.keycap / 2,
                            width: DSSizing.keycap, height: DSSizing.keycap)
        ctx.addPath(Self.path(keycap, radius: DSRadius.keycap))
        ctx.setFillColor(tone.palette.wash)
        ctx.setStrokeColor(tone.palette.keycap)
        ctx.drawPath(using: .fillStroke)
        Self.key.draw(ctx, x: keycap.midX - Self.key.size.width / 2, midY: midY, color: tone.palette.primary)
        Self.hint.draw(ctx, x: hintX, midY: midY, color: tone.palette.secondary)
    }

    func drawBadge(_ ctx: CGContext, dimensions: String, label: String,
                   rect: CGRect, bounds: CGRect, avoiding loupe: CGRect?) {
        let value = Self.numbers.line(dimensions)
        let safe = bounds.insetBy(dx: 10, dy: 10)
        let maxLabel = min(220, safe.width - value.size.width - 42)
        let context = Self.numbers.line(label, limit: maxLabel)
        let gap: CGFloat = context.size.width > 0 ? 18 : 0
        let size = CGSize(width: value.size.width + context.size.width + gap + 24, height: value.size.height + 2 * DSSpacing.xs)
        let box = Self.badgeRect(size: size, rect: rect, safe: safe, avoiding: loupe)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if badgeShadow?.size != size {
            badgeShadow = (size, Self.makeBackground(size, radius: Self.badgeRadius))
        }
        let outline = Self.path(box, radius: Self.badgeRadius)
        if let shadow = badgeShadow?.image {
            ctx.draw(shadow, in: box.insetBy(dx: -Self.shadowInset, dy: -Self.shadowInset))
        } else {
            Self.backing(ctx, path: outline)
        }
        ctx.saveGState()
        ctx.addPath(outline)
        ctx.clip()
        let tone = glass(ctx, in: box, cutout: rect, previous: &badgeTone)
        ctx.restoreGState()
        Self.rim(ctx, box: box, radius: Self.badgeRadius, tone: tone)
        let x = box.maxX - 12 - value.size.width
        if gap > 0 {
            context.draw(ctx, x: box.minX + 12, midY: box.midY, color: tone.palette.secondary)
            ctx.setFillColor(tone.palette.border)
            ctx.fill(CGRect(x: x - 9, y: box.midY - 6, width: DSBorderWidth.hairline, height: 12))
        }
        value.draw(ctx, x: x, midY: box.midY, color: tone.palette.primary)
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
