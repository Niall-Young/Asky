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
            .pen: "screenshot-pencil", .highlighter: "mark-pen", .text: "text-area",
            .stepNumber: "numbers-09-sort-ascending", .mosaic: "mosaic",
            .spotlight: "focus", .magnifier: "image-upscale",
        ]
        for (tool, name) in symbols {
            precondition(tool.symbol == name && MingCute.image(name).isValid)
        }
        precondition(LauncherFunctionIcon.Kind.screenshotOCR.symbol == "scan-text")
        for name in [LauncherFunctionIcon.Kind.screenshotOCR.symbol, "corner-up-left", "corner-up-right"] {
            precondition(MingCute.image(name).isValid)
        }
        checkInspectorHeight()
        checkBeautifyPreview()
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
            for inset in [0.0, 8.0] {
                let settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .solid(red), padding: 24,
                    cornerRadius: 16, shadowIntensity: 0, inset: inset, aspectRatio: .ratio1x1, position: position)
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
                if inset == 0 {
                    for (px, py) in [(x, y), (right, y), (x, bottom), (right, bottom)] {
                        let pixel = ScreenshotImageEncoder.samplePixel(in: preview, x: px, y: py)
                        precondition(pixel == ScreenshotImageEncoder.samplePixel(in: export, x: px, y: py),
                                     "Mismatched preview corner at \(position), \(px), \(py)")
                    }
                }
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
                         "Unexpected inspector height for \(session.tool)")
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
        let toolbar = ScreenshotAnnotationToolbar(session: session, isEditor: !inOverlay,
                                                 onOCR: {}, onPin: {}, onAskAI: {}, onSave: {}, onCancel: {}, onCopy: {})
        let width = NSHostingView(rootView: toolbar).fittingSize.width
        precondition(width > 0 && width <= 800 - 24, "Toolbar must fit an 800 pt editor")

        func edit(clicks: Int) -> NSTextView {
            let point = canvas.convert(CGPoint(x: 60, y: 60), to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
            canvas.mouseDown(with: event)
            guard canvas.isEditingText, let editor = panel.firstResponder as? NSTextView else {
                preconditionFailure("Click must leave the text editor ready for input")
            }
            return editor
        }

        session.activate(.text)
        let editor = edit(clicks: 1)
        let selection = NSRange(location: NSNotFound, length: 0)
        editor.insertText("截图 Asky", replacementRange: selection)
        editor.insertNewline(nil)
        precondition(!canvas.isEditingText && session.document.selected?.text == "截图 Asky")
        session.activate(.select)
        let replacement = edit(clicks: 2)
        precondition(replacement.selectedRange().length == ("截图 Asky" as NSString).length)
        replacement.insertText("修改", replacementRange: selection)
        precondition(canvas.output() != nil && session.document.selected?.text == "修改")
        session.activate(.magnifier)
        precondition(!session.showsInspector && session.document.canUndo)
        session.undo()
        precondition(session.document.selected?.text == "截图 Asky")
        session.undo()
        session.activate(.select)
        precondition(!session.showsInspector && session.document.annotations.isEmpty && session.document.canRedo)
        session.redo()
        precondition(session.document.selected?.text == "截图 Asky")
        precondition(!panel.isVisible)
    }
}
