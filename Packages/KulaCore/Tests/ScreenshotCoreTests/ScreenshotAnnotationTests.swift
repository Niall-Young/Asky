import CoreGraphics
import ScreenshotCore
import Testing

@Suite("Screenshot annotations")
struct ScreenshotAnnotationTests {
    private let viewport = CGRect(x: 30, y: 10, width: 120, height: 100)
    private let a = CGPoint(x: 50, y: 30)
    private let b = CGPoint(x: 105, y: 65)

    @Test func historyRestoresSelectionStyleAndSequentialNumbers() throws {
        var doc = ScreenshotAnnotationDocument()
        let first = ScreenshotAnnotation(tool: .stepNumber, start: a)
        let second = ScreenshotAnnotation(tool: .stepNumber, start: b)
        doc.put(first)
        doc.put(second)
        #expect(doc.annotations.map(\.number) == [1, 2])
        doc.delete(id: first.id)
        #expect(doc.selected?.number == 1)
        var style = second.style
        style.color = .blue
        doc.updateStyle(id: second.id, style: style)
        doc.undo()
        #expect(doc.selected?.style.color == .red)
        doc.undo()
        #expect(doc.selected?.number == 2)
        doc.undo()
        #expect(doc.selectedID == first.id)
        doc.undo()
        #expect(!doc.canUndo && doc.annotations.isEmpty)
        for _ in 0..<4 { doc.redo() }
        #expect(doc.selected?.style == style)
        #expect(!doc.canRedo)
        doc.undo()
        doc.put(ScreenshotAnnotation(tool: .stepNumber, start: a))
        #expect(!doc.canRedo)
        #expect(doc.annotations.map(\.number) == [1, 2])
    }

    @Test func hitMoveResizeAndConstrainArrow() throws {
        var doc = ScreenshotAnnotationDocument()
        let box = ScreenshotAnnotation(tool: .rectangle, start: a, end: b)
        doc.put(box)
        doc.translate(id: box.id, delta: CGSize(width: 10, height: 0))
        #expect(doc.hitTest(at: a) == nil)
        doc.adjust(id: box.id, handle: 2, to: b, constrained: true)
        #expect(doc.selected?.bounds.size == CGSize(width: 45, height: 45))
        let arrow = ScreenshotAnnotation(tool: .arrow, start: a, end: b)
        doc.put(arrow)
        #expect(arrow.handles == [a, b])
        #expect(doc.hitTest(at: CGPoint(x: 77.5, y: 47.5)) == arrow.id)
        doc.adjust(id: arrow.id, handle: 1, to: CGPoint(x: 90, y: 31), constrained: true)
        #expect(doc.selected?.end.y == a.y)
        doc.undo()
        #expect(doc.selected?.end == b)
        #expect(doc.hitTest(at: CGPoint(x: 110, y: 95)) == nil)
    }

    @Test(arguments: [ScreenshotAnnotationTool.rectangle, .roundedRectangle, .ellipse, .spotlight])
    func hollowFramesOnlyHitTheirStroke(tool: ScreenshotAnnotationTool) {
        var doc = ScreenshotAnnotationDocument()
        var frame = ScreenshotAnnotation(tool: tool, start: a, end: b)
        frame.style.lineWidth = 6
        doc.put(frame)
        let midY = frame.bounds.midY
        let center = CGPoint(x: frame.bounds.midX, y: midY)
        #expect(doc.hitTest(at: center) == nil)
        #expect(doc.hitTest(at: CGPoint(x: a.x, y: midY), tolerance: 0) == frame.id)
        #expect(doc.hitTest(at: CGPoint(x: a.x - 4, y: midY), tolerance: 2) == frame.id)
        #expect(doc.hitTest(at: CGPoint(x: a.x + 6, y: midY), tolerance: 2) == nil)
        if tool == .ellipse || tool == .roundedRectangle {
            #expect(doc.hitTest(at: a, tolerance: 0) == nil)
        }
        frame.style.filled = true
        doc.put(frame)
        #expect(doc.hitTest(at: center) == frame.id)
    }

    @Test func hollowFrameLetsClicksReachTextUnderneath() {
        var doc = ScreenshotAnnotationDocument()
        var label = ScreenshotAnnotation(tool: .text, start: CGPoint(x: 65, y: 48))
        label.text = "A"
        doc.put(label)
        doc.put(ScreenshotAnnotation(tool: .rectangle, start: a, end: b))
        #expect(doc.hitTest(at: CGPoint(x: 75, y: 48)) == label.id)
    }

    private func source(scale: Int) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: 120 * scale, height: 100 * scale,
                                         bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 100))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for x in stride(from: 0, to: 120, by: 4) {
            ctx.fill(CGRect(x: x, y: 0, width: 2, height: 100))
        }
        return try #require(ctx.makeImage())
    }

    @Test(arguments: [1, 2])
    func taperedArrowMatchesHitTestingAndExport(scale: Int) throws {
        var doc = ScreenshotAnnotationDocument()
        var arrow = ScreenshotAnnotation(tool: .arrow, start: CGPoint(x: 40, y: 60), end: CGPoint(x: 140, y: 60))
        arrow.style.lineWidth = 5
        doc.put(arrow)
        let base = try source(scale: scale)
        let rendered = try #require(ScreenshotAnnotationRenderer(image: base, viewport: viewport).render(doc))
        // Sample below the centerline at the tail, shaft, and outer wing of the head.
        for (x, y, filled) in [(20, 52, false), (72, 52, true), (86, 59, true), (109, 56, false)] {
            let point = CGPoint(x: viewport.minX + CGFloat(x), y: viewport.maxY - CGFloat(y))
            #expect((doc.hitTest(at: point, tolerance: 0) == arrow.id) == filled)
            let pixel = try #require(ScreenshotImageEncoder.samplePixel(in: rendered, x: x * scale, y: y * scale))
            #expect((pixel.red == 255 && pixel.green == 53) == filled)
        }
        arrow.end = CGPoint(x: 37, y: 60)
        #expect(arrow.bounds.minX == 37 && arrow.bounds.maxX == 40)
        arrow.end = arrow.start
        #expect(arrow.bounds.width == 0 && arrow.bounds.height == 0)
    }

    @Test(arguments: [1, 2])
    func nativePixelsAndAllTools(scale: Int) throws {
        let base = try source(scale: scale)
        let renderer = ScreenshotAnnotationRenderer(image: base, viewport: viewport)
        #expect(renderer.render(ScreenshotAnnotationDocument()) === base)
        for tool in ScreenshotAnnotationTool.allCases {
            var item = ScreenshotAnnotation(tool: tool, start: a, end: b)
            item.text = "Asky 文字"
            var doc = ScreenshotAnnotationDocument()
            doc.put(item)
            let result = try #require(renderer.render(doc))
            #expect(result.width == base.width && result.height == base.height)
        }
        var doc = ScreenshotAnnotationDocument()
        var box = ScreenshotAnnotation(tool: .rectangle, start: a, end: b)
        box.style.filled = true
        doc.put(box)
        let image = try #require(renderer.render(doc))
        let inside = ScreenshotImageEncoder.samplePixel(in: image, x: 30 * scale, y: 70 * scale)
        #expect(inside?.red == 255 && inside?.green == 53)
        #expect(ScreenshotImageEncoder.samplePixel(in: image, x: 30 * scale, y: 30 * scale)?.green == 255)
    }

    @Test(arguments: [1, 2])
    func effectsAreLocalAndAligned(scale: Int) throws {
        let base = try source(scale: scale)
        let renderer = ScreenshotAnnotationRenderer(image: base, viewport: viewport)
        func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> UInt8 {
            try #require(ScreenshotImageEncoder.samplePixel(in: image, x: x * scale, y: (100 - y) * scale)).red
        }
        func render(_ item: ScreenshotAnnotation) throws -> CGImage {
            var doc = ScreenshotAnnotationDocument()
            doc.put(item)
            return try #require(renderer.render(doc))
        }
        var mask = ScreenshotAnnotation(tool: .mosaic, start: a, end: b)
        for brush in [true, false] {
            mask.style.brush = brush
            mask.style.privacy = .pixelate
            let mosaic = try render(mask)
            #expect(try pixel(mosaic, 38, 32) == pixel(mosaic, 40, 32))
            #expect(try pixel(mosaic, 38, 75) == pixel(base, 38, 75))
            mask.style.privacy = .blur
            let blur = try render(mask)
            let dark = try pixel(blur, 40, 32)
            #expect(dark > 0 && dark < 255)
            #expect(try pixel(blur, 38, 75) == pixel(base, 38, 75))
        }
        let light = try render(.init(tool: .spotlight, start: a, end: b))
        #expect(try pixel(light, 38, 32) == 255)
        #expect(try pixel(light, 38, 75) < 200)
        let lens = try render(.init(tool: .magnifier, start: CGPoint(x: 70, y: 50), end: b))
        #expect(try pixel(lens, 42, 40) != pixel(base, 42, 40))
    }
}
