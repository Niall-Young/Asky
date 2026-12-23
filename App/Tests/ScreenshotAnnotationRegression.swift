import AppKit
import ScreenshotCore
import SwiftUI

@main @MainActor
private enum ScreenshotAnnotationRegression {
    // Exercise AppKit's real field editor without showing or focusing a window.
    private final class HiddenPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override func makeKey() {}
        override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let symbols: [ScreenshotAnnotationTool: String] = [
            .pen: "screenshot-pencil", .highlighter: "mark-pen", .text: "text-2",
            .stepNumber: "numbers-09-sort-ascending", .mosaic: "mosaic",
            .spotlight: "focus", .magnifier: "image-upscale",
        ]
        for (tool, name) in symbols {
            precondition(tool.symbol == name && MingCute.image(name).isValid)
        }
        precondition(ScreenshotAnnotationTool.pen.shortcut == "B")
        precondition(ScreenshotAnnotationTool.allCases.allSatisfy { $0.shortcut != "P" })
        precondition(LauncherFunctionIcon.Kind.screenshotOCR.symbol == "scan-text")
        for name in [LauncherFunctionIcon.Kind.screenshotOCR.symbol, "corner-up-left", "corner-up-right"] {
            precondition(MingCute.image(name).isValid)
        }
        checkInspectorHeight()
        checkBeautifyPreview()
        checkSelection()
        for overlay in [true, false] { checkText(inOverlay: overlay) }
        print("PASS screenshot icons, inspector heights, text input, re-editing, export and history in overlay and editor")
    }

    private static func checkBeautifyPreview() {
        let blue = ScreenshotRGBColor(hex: 0x0000ff)
        let red = ScreenshotRGBColor(hex: 0xff0000)
        let context = CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 100))
        let image = context.makeImage()!
        for position in ScreenshotBeautifyPosition.allCases {
            let settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .solid(red), padding: 24,
                cornerRadius: 16, shadowIntensity: 0, aspectRatio: .ratio1x1, position: position)
            let layout = ScreenshotBeautifyLayout(image: image, settings: settings)
            // Stand in for the AppKit canvas with a solid SwiftUI layer so ImageRenderer
            // exercises the live preview's offsets and clip at half size without a window.
            let renderer = ImageRenderer(content: BeautifyPreview(layout: layout, scale: 0.5, background: nil) {
                Color(cgColor: blue.cgColor)
            }.background(Color(cgColor: red.cgColor)))
            renderer.scale = 2
            let preview = renderer.cgImage!
            let export = ScreenshotBeautifyRenderer.render(baseImage: image, annotations: nil,
                                                           settings: settings, backdropImage: nil)!
            precondition(preview.width == export.width && preview.height == export.height)
            let x = Int(layout.content.minX), y = Int(layout.canvas.height - layout.content.maxY)
            let right = x + image.width - 1, bottom = y + image.height - 1
            let midX = x + image.width / 2, midY = y + image.height / 2
            for (px, py) in [(x, midY), (right, midY), (midX, y), (midX, bottom)] {
                precondition(ScreenshotImageEncoder.samplePixel(in: preview, x: px, y: py) == blue)
            }
            for (px, py) in [(x, y), (right, y), (x, bottom), (right, bottom)] {
                let pixel = ScreenshotImageEncoder.samplePixel(in: preview, x: px, y: py)
                precondition(pixel == ScreenshotImageEncoder.samplePixel(in: export, x: px, y: py),
                             "Mismatched preview corner at \(position), \(px), \(py)")
            }
        }
        print("PASS screenshot beautify preview placement and exported corners at all nine positions")
    }

    private static func checkInspectorHeight() {
        let session = ScreenshotAnnotationSession(document: .init())
        func check() {
            let inspector = ScreenshotAnnotationInspector(session: session)
            let overlay = NSHostingView(rootView: inspector)
            let editor = NSHostingView(rootView: inspector
                .nativeGlassBackground(in: Capsule(), followsLiquidGlassSetting: true)
                .opacity(session.showsInspector ? 1 : 0))
            precondition(overlay.fittingSize.height == 42 && editor.fittingSize.height == 42,
                         "Unexpected inspector height for \(String(describing: session.tool))")
        }
        for tool in ScreenshotAnnotationTool.allCases {
            session.activate(tool)
            check()
            if tool == .mosaic {
                session.modify { $0.brush = true }
                check()
            }
        }
    }

    private static func mouseEvent(_ type: NSEvent.EventType, at location: CGPoint, count: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
    }

    private static func checkSelection() {
        let viewport = CGRect(x: 0, y: 0, width: 240, height: 160)
        let panel = HiddenPanel(contentRect: viewport, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
        let context = CGContext(data: nil, width: 480, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
        context.fill(viewport)
        let artwork = ScreenshotArtwork(image: context.makeImage()!, viewport: viewport, document: .init())
        let canvas = ScreenshotAnnotationCanvasView(artwork: artwork, inOverlay: true)
        panel.contentView!.addSubview(canvas)

        func render(_ item: ScreenshotAnnotation) -> CGImage {
            canvas.session.document = .init()
            canvas.session.document.put(item)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            canvas.draw(canvas.bounds)
            return context.makeImage()!
        }

        func pixel(_ image: CGImage, at point: CGPoint) -> SampledRGB {
            ScreenshotImageEncoder.samplePixel(in: image, x: Int(point.x * 2), y: image.height - 1 - Int(point.y * 2))!
        }

        func hasOutline(_ image: CGImage, around rect: CGRect) -> Bool {
            // Sample more than one dash period to avoid landing entirely in a gap.
            (-5...5).contains { offset in
                let point = CGPoint(x: rect.midX + CGFloat(offset), y: rect.maxY + 2)
                let color = pixel(image, at: point)
                return color.blue > 150 && color.red < 80
            }
        }

        let start = CGPoint(x: 60, y: 40)
        let end = CGPoint(x: 180, y: 120)
        let rectangle = ScreenshotAnnotation(tool: .rectangle, start: start, end: end)
        let image = render(rectangle)
        for corner in rectangle.handles {
            precondition(pixel(image, at: corner) == SampledRGB(red: 255, green: 255, blue: 255))
        }
        precondition(!hasOutline(image, around: rectangle.bounds), "Handles replace the dashed box")
        var text = ScreenshotAnnotation(tool: .text, start: start)
        text.text = "Asky"
        precondition(hasOutline(render(text), around: text.bounds), "Text still needs a selection outline")

        for tool in ScreenshotAnnotationTool.allCases where tool != .text && tool != .stepNumber {
            let item = ScreenshotAnnotation(tool: tool, start: start, end: end)
            canvas.session.document = .init()
            canvas.session.document.put(item)
            let index = item.handles.firstIndex(of: end)!
            let target = CGPoint(x: end.x + 12, y: end.y + 8)
            precondition(canvas.hitTest(end) === canvas)
            canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: end))
            canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: target))
            canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: target))
            var expected = item
            expected.adjust(handle: index, to: target)
            precondition(canvas.session.document.selected == expected, "Failed to resize \(tool)")
        }
        precondition(!panel.isVisible)
        print("PASS screenshot selection outlines, corner handles and resize gestures")
    }

    private static func checkText(inOverlay: Bool) {
        let panel = HiddenPanel(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let image = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let viewport = CGRect(x: 100, y: 100, width: 400, height: 300)
        let artwork = ScreenshotArtwork(image: image.makeImage()!, viewport: viewport, document: .init())
        let canvas = ScreenshotAnnotationCanvasView(artwork: artwork, inOverlay: inOverlay)
        canvas.frame = inOverlay ? viewport : CGRect(x: 0, y: 0, width: 200, height: 150)
        panel.contentView!.addSubview(canvas)
        let session = canvas.session
        let toolbar = ScreenshotAnnotationToolbar(session: session, onBeautify: {},
                                                 onOCR: {}, onPin: {}, onAskAI: {}, onSave: {}, onCancel: {}, onCopy: {})
        let width = NSHostingView(rootView: toolbar).fittingSize.width
        precondition(width > 0 && width <= 800 - 24, "Toolbar must fit an 800 pt editor")

        func click(_ point: CGPoint, count: Int = 1) {
            let location = canvas.convert(point, to: nil)
            canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: location, count: count))
            canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: location, count: count))
        }

        func activeEditor() -> NSTextView {
            guard canvas.isEditingText, let field = canvas.subviews.compactMap({ $0 as? NSTextField }).first,
                  let editor = field.currentEditor() as? NSTextView, panel.firstResponder === editor else {
                preconditionFailure("Click must leave the text editor ready for input")
            }
            precondition(!field.isBezeled && !field.isBordered && !field.drawsBackground)
            return editor
        }

        let textPoint = CGPoint(x: 72, y: 60)
        let emptyPoint = CGPoint(x: 30, y: 110)
        let selection = NSRange(location: NSNotFound, length: 0)
        precondition(session.tool == nil && session.document.selected == nil && !session.showsInspector)
        session.activate(.text)
        click(CGPoint(x: 60, y: 60))
        activeEditor().insertText("截图 Asky", replacementRange: selection)
        click(emptyPoint)
        precondition(!canvas.isEditingText && session.document.annotations.count == 1)
        let original = session.document.annotations[0]
        precondition(original.text == "截图 Asky" && session.document.selected == nil)

        precondition(session.tool == .text)
        click(textPoint)
        precondition(!canvas.isEditingText && session.document.selectedID == original.id)
        click(textPoint, count: 2)
        let replacement = activeEditor()
        precondition(replacement.selectedRange() == NSRange(location: 0, length: (original.text as NSString).length))
        replacement.insertText("修改", replacementRange: selection)
        replacement.insertNewline(nil)
        precondition(!canvas.isEditingText && session.document.selected?.text == "修改")
        precondition(session.document.selectedID == original.id && session.document.annotations.count == 1)
        precondition(canvas.output() != nil)

        precondition(session.tool == .text)
        click(emptyPoint)
        precondition(!canvas.isEditingText && session.document.selected == nil)
        click(emptyPoint)
        precondition(activeEditor().string.isEmpty)
        session.activate(.text)
        precondition(session.tool == nil && !canvas.isEditingText && !session.showsInspector)
        precondition(session.document.annotations.count == 1)
        click(textPoint)
        precondition(session.tool == nil && session.document.selectedID == original.id && session.showsInspector)

        session.activate(.magnifier)
        precondition(!session.showsInspector && session.document.canUndo)
        session.undo()
        precondition(session.document.selected == original)
        session.undo()
        session.activate(nil)
        precondition(!session.showsInspector && session.document.annotations.isEmpty && session.document.canRedo)
        session.redo()
        precondition(session.document.selected == original)

        let anchor = CGPoint(x: canvas.bounds.width - 48, y: 30)
        let longText = "这是一段超过默认宽度的文本 ABC 123"
        func checkWidth(_ value: String) {
            let editor = activeEditor()
            let field = canvas.subviews.compactMap { $0 as? NSTextField }.first!
            let measured = NSAttributedString(string: value, attributes: [.font: field.font!]).size().width
            precondition(editor.string == value)
            if value == longText + longText {
                precondition(measured > canvas.bounds.width)
                precondition(field.frame.width == canvas.bounds.width && field.frame.minX == 0)
                return
            }
            precondition(field.frame.width >= measured, "Field width \(field.frame.width) clips \(measured) pt of text")
            if value == longText {
                precondition(field.frame.width > (inOverlay ? 180 : 140) && field.frame.width < canvas.bounds.width)
                precondition(field.frame.maxX == canvas.bounds.maxX)
            } else {
                precondition(field.frame.width < 80 && field.frame.minX == anchor.x)
            }
            if let clip = editor.superview as? NSClipView {
                precondition(clip.bounds.minX == 0, "Fitting text must stay visible from its first glyph")
            }
        }

        session.activate(.text)
        click(anchor)
        checkWidth("")
        let editor = activeEditor()
        editor.setMarkedText(longText, selectedRange: NSRange(location: longText.utf16.count, length: 0),
                             replacementRange: selection)
        precondition(editor.hasMarkedText())
        checkWidth(longText)
        editor.insertText(longText, replacementRange: editor.markedRange())
        checkWidth(longText)
        editor.insertText(longText, replacementRange: selection)
        checkWidth(longText + longText)
        editor.selectAll(nil)
        editor.insertText("短", replacementRange: selection)
        checkWidth("短")
        editor.selectAll(nil)
        editor.insertText(longText, replacementRange: selection)
        checkWidth(longText)
        editor.insertNewline(nil)
        precondition(!canvas.isEditingText && session.document.selected?.text == longText)
        click(anchor, count: 2)
        checkWidth(longText)
        precondition(activeEditor().selectedRange() == NSRange(location: 0, length: longText.utf16.count))
        canvas.commitText()
        precondition(!panel.isVisible)
        print("PASS screenshot live text sizing, IME, overflow and re-editing at scale \(canvas.bounds.width / viewport.width)")
    }
}
