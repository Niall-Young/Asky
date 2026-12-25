import AppKit
import CoreGraphics
import CoreText

/// Pure CoreText rendering helpers for custom AppKit `draw(_:)` and offscreen `CGContext` code.
/// Bypasses AppKit's `NSString.draw(at:/in:/with:attributes:)` and `__NSStringDrawingEngine`
/// so `TAttributes::ApplyFont` never throws `NSInvalidArgumentException` on macOS 26/27.
enum SafeCoreTextDrawing {
    static func drawLine(
        _ text: String,
        in ctx: CGContext,
        atBaseline origin: CGPoint,
        font: NSFont,
        color: CGColor,
        flipped: Bool
    ) {
        guard !text.isEmpty else { return }
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font as CTFont,
            kCTForegroundColorAttributeName: color,
        ]
        guard let attributed = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
            return
        }
        let line = CTLineCreateWithAttributedString(attributed)
        ctx.saveGState()
        ctx.textMatrix = flipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity
        ctx.textPosition = origin
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    static func drawWrappedText(
        _ text: String,
        in ctx: CGContext,
        rect: CGRect,
        font: NSFont,
        color: CGColor,
        paragraphStyle: NSParagraphStyle,
        flipped: Bool
    ) {
        guard !text.isEmpty, rect.width > 0, rect.height > 0 else { return }
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font as CTFont,
            kCTForegroundColorAttributeName: color,
            kCTParagraphStyleAttributeName: paragraphStyle,
        ]
        guard let attributed = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else {
            return
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        ctx.saveGState()
        if flipped {
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
        } else {
            ctx.translateBy(x: rect.minX, y: rect.minY)
        }
        ctx.textMatrix = .identity
        let path = CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }
}
