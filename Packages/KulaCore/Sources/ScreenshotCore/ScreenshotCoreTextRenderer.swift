import CoreGraphics
import CoreText
import Foundation

/// Pure CoreText single-line text measurement and drawing helper for screenshot overlays.
///
/// Uses `CFAttributedString` with only `kCTFontAttributeName` and `kCTForegroundColorAttributeName`
/// (`CGColor`) to draw directly into a `CGContext`, bypassing AppKit's `__NSStringDrawingEngine` /
/// `NSCoreTypesetter` attribute-dictionary bridging that can throw `NSInvalidArgumentException`
/// inside `TAttributes::ApplyFont` on macOS 26/27.
public enum ScreenshotCoreTextRenderer {
    public static func makeAttributedLine(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
        ]
        let attributed = CFAttributedStringCreate(
            kCFAllocatorDefault,
            text as CFString,
            attributes as CFDictionary
        )
        return CTLineCreateWithAttributedString(attributed!)
    }

    public static func measureLine(_ text: String, font: CTFont) -> CGSize {
        guard !text.isEmpty else { return .zero }
        let line = makeAttributedLine(text, font: font, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        return CGSize(width: ceil(width), height: ceil(ascent + descent))
    }

    public static func drawLine(
        _ text: String,
        font: CTFont,
        color: CGColor,
        at origin: CGPoint,
        in ctx: CGContext
    ) {
        guard !text.isEmpty else { return }
        let line = makeAttributedLine(text, font: font, color: color)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: origin.x, y: origin.y + descent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    public static func drawLine(
        _ text: String,
        font: CTFont,
        color: CGColor,
        in rect: CGRect,
        ctx: CGContext
    ) {
        guard !text.isEmpty, rect.width > 0, rect.height > 0 else { return }
        let line = makeAttributedLine(text, font: font, color: color)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let lineHeight = ascent + descent
        let baselineY = rect.minY + (rect.height - lineHeight) * 0.5 + descent

        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: rect.minX, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
