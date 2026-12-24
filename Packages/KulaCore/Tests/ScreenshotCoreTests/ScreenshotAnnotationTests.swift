import CoreGraphics
@testable import ScreenshotCore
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

    @Test func pointTextWrapsWithoutMovingFirstLine() {
        var item = ScreenshotAnnotation(tool: .text, start: b)
        item.text = "Hello"
        let line = item.bounds
        #expect(line.midY == b.y)
        #expect(line.height == item.singleLineHeight)
        item.textMaxWidth = 200
        #expect(item.bounds == line)
        item.text = "Hello\n"
        let two = item.bounds
        #expect(two.width == line.width)
        #expect(two.maxY == line.maxY)
        let advance = two.height - line.height
        #expect(advance >= item.style.fontSize)
        item.text = "Hello\n\nA"
        #expect(abs(item.bounds.height - two.height - advance) <= 1)
        #expect(item.bounds.width == line.width)
        #expect(item.bounds.maxY == line.maxY)
        item.text = "Hello Hello Hello"
        item.textMaxWidth = line.width
        #expect(item.bounds.width == line.width)
        #expect(item.bounds.height > two.height)
        #expect(item.bounds.maxY == line.maxY)
        #expect(item.handles.count == 4)
        item.adjust(handle: 1, to: CGPoint(x: b.x + 2, y: line.maxY - 1))
        #expect(item.start != item.end && item.textMaxWidth == nil)
        #expect(item.bounds.width == item.minTextBoxWidth)
        #expect(abs(item.start.y - item.end.y) == item.singleLineHeight)
    }

    @Test func textBoxAnchorsTopAndReflowsOnResize() {
        var item = ScreenshotAnnotation(tool: .text, start: CGPoint(x: 250, y: 50), end: CGPoint(x: 30, y: 100))
        item.text = "Hello Hello Hello"
        let wide = CGRect(x: 30, y: 50, width: 220, height: 50)
        #expect(item.bounds == wide)
        #expect(item.handles == [CGPoint(x: 30, y: 50), CGPoint(x: 250, y: 50),
                                 CGPoint(x: 250, y: 100), CGPoint(x: 30, y: 100)])
        item.adjust(handle: 1, to: CGPoint(x: 110, y: 50))
        #expect(item.bounds.width == 80 && item.bounds.height > wide.height)
        #expect(item.bounds.maxY == wide.maxY && item.bounds.minX == wide.minX)
        let wrapped = item.bounds
        item.text += "\n"
        #expect(item.bounds.height > wrapped.height && item.bounds.maxY == wide.maxY)
        item.text = "Hi"
        #expect(item.bounds.height == wide.height)
    }

    @Test(arguments: [1, 2])
    func wrappedAndBlankLinesInExport(scale: Int) throws {
        let renderer = ScreenshotAnnotationRenderer(image: try source(scale: scale), viewport: viewport)
        var item = ScreenshotAnnotation(tool: .text, start: CGPoint(x: 34, y: 108), end: CGPoint(x: 94, y: 90))
        item.style.fontSize = 16
        func inkRows(_ text: String) throws -> [Range<Int>] {
            item.text = text
            var doc = ScreenshotAnnotationDocument()
            doc.put(item)
            let image = try #require(renderer.render(doc))
            var runs: [Range<Int>] = []
            for y in 0..<image.height {
                let ink = (0..<image.width).contains { x in
                    guard let pixel = ScreenshotImageEncoder.samplePixel(in: image, x: x, y: y) else { return false }
                    return Int(pixel.red) - Int(pixel.green) > 80
                }
                if ink {
                    if let last = runs.last, last.upperBound == y {
                        runs[runs.count - 1] = last.lowerBound..<(y + 1)
                    } else { runs.append(y..<(y + 1)) }
                }
            }
            return runs
        }
        let wrapped = try inkRows("ABC ABC")
        let manual = try inkRows("ABC\nABC")
        let blank = try inkRows("ABC\n\nABC\n")
        try #require(wrapped.count == 2 && manual.count == 2 && blank.count == 2)
        #expect(wrapped == manual)
        #expect(blank.first == manual.first)
        #expect(blank[1].lowerBound - manual[1].lowerBound >= 16 * scale)
    }

    @Test(arguments: [CGFloat(0), 14, 36, 100])
    func roundedHandlesStayOnArcsAndInvertResize(radius: CGFloat) {
        var item = ScreenshotAnnotation(tool: .roundedRectangle, start: a, end: CGPoint(x: 210, y: 110))
        #expect(item.style.cornerRadius == 14)
        item.style.cornerRadius = radius
        let r = min(40, radius)
        #expect(item.effectiveCornerRadius == r)
        let inset = r * (1 - sqrt(2) / 2)
        let outer = ScreenshotAnnotation(tool: .rectangle, start: a, end: item.end)
        for (i, handle) in item.handles.enumerated() {
            let corner = outer.handles[i]
            #expect(abs(abs(handle.x - corner.x) - inset) < 0.000001)
            #expect(abs(abs(handle.y - corner.y) - inset) < 0.000001)
            var resized = item
            resized.adjust(handle: i, to: handle)
            #expect(resized.bounds == item.bounds)
            let target = CGPoint(x: handle.x + 7, y: handle.y - 8)
            resized.adjust(handle: i, to: target)
            #expect(resized.start == outer.handles[(i + 2) % 4])
            #expect(abs(resized.handles[i].x - target.x) < 0.000001)
            #expect(abs(resized.handles[i].y - target.y) < 0.000001)
            resized.adjust(handle: i, to: target, constrained: true)
            #expect(resized.bounds.width == resized.bounds.height)
        }
        let d = max(12, r)
        #expect(item.cornerRadiusHandle() == CGPoint(x: a.x + d, y: 110 - d))
    }

    @Test func radiusProjectionClampsAndHidesOnSmallShapes() {
        var item = ScreenshotAnnotation(tool: .roundedRectangle, start: a, end: CGPoint(x: 130, y: 90))
        item.adjustCornerRadius(to: CGPoint(x: 70, y: 80))
        #expect(item.style.cornerRadius == 15)
        item.adjustCornerRadius(to: CGPoint(x: 150, y: 5))
        #expect(item.style.cornerRadius == 30)
        item.adjustCornerRadius(to: CGPoint(x: 10, y: 95))
        #expect(item.style.cornerRadius == 0)
        #expect(item.cornerRadiusHandle(minInset: 14) == CGPoint(x: 64, y: 76))
        item.end.y = 58
        #expect(item.cornerRadiusHandle() == nil)
        let box = ScreenshotAnnotation(tool: .rectangle, start: a, end: b)
        #expect(box.effectiveCornerRadius == 0 && box.cornerRadiusHandle() == nil)
    }

    @Test func privacyPatchesSurviveRepeatedFramesAndEvictOnlyTheOldest() throws {
        let image = try source(scale: 1)
        let renderer = ScreenshotAnnotationRenderer(image: image, viewport: viewport)
        var document = ScreenshotAnnotationDocument()
        for index in 0..<48 {
            var mask = ScreenshotAnnotation(tool: .mosaic, start: a, end: b)
            mask.style.privacy = index.isMultiple(of: 2) ? .pixelate : .blur
            document.put(mask)
        }
        _ = try #require(renderer.render(document))
        #expect(renderer.patchRenderCount == 48)
        _ = try #require(renderer.render(document))
        #expect(renderer.patchRenderCount == 48)
        let first = document.annotations[0]
        let second = document.annotations[1]
        let extra = ScreenshotAnnotation(tool: .mosaic, start: a, end: b)
        let ctx = try #require(CGContext(data: nil, width: 120, height: 100, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        renderer.draw([first, extra] + Array(document.annotations.dropFirst(2)) + [second], in: ctx)
        #expect(renderer.patchRenderCount == 50)
        renderer.draw([second, extra], in: ctx)
        #expect(renderer.patchRenderCount == 50)
    }

    @Test func zeroViewportRejectsRenderingWithoutDividing() throws {
        let image = try source(scale: 1)
        for size in [CGSize.zero, CGSize(width: 1, height: 0), CGSize(width: 0, height: 1)] {
            let renderer = ScreenshotAnnotationRenderer(image: image, viewport: CGRect(origin: .zero, size: size))
            #expect(renderer.render(.init()) == nil)
        }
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
