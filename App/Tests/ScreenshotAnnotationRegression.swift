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

    static func main() async throws {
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
        checkBeautifyTransition()
        try await checkBeautifyPreferences()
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

    private static func checkBeautifyPreferences() async throws {
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let viewport = CGRect(x: 0, y: 0, width: 64, height: 48)
        let original = ScreenshotArtwork(image: context.makeImage()!, viewport: viewport, document: .init())
        var changes: [ScreenshotBeautifySettings] = []
        let style = ScreenshotBeautifySettings(backdrop: .artisticWallpaper(.sandDunes), padding: 32,
                                                cornerRadius: 12, shadowIntensity: 0.4, aspectRatio: .ratio4x5,
                                                wallpaperBlur: 8, shadowBlur: 48, position: .bottomLeft)
        let session = ScreenshotBeautifySession(source: original, showBeautify: false,
                                                defaultBeautifySettings: style) { changes.append($0) }
        precondition(session.settings == style && !session.settings.isActive)
        session.settings.isEnabled = true
        precondition(changes.isEmpty && session.settings.isActive)
        session.settings.padding = 95
        session.settings.cornerRadius = 4
        session.settings.shadowIntensity = 0.2
        session.settings.shadowBlur = 24
        session.settings.aspectRatio = .ratio16x9
        session.settings.position = .topRight
        session.settings.wallpaperBlur = 13
        session.settings.backdrop = .artisticWallpaper(.roseQuartz)
        precondition(changes.count == 8 && changes.allSatisfy { !$0.isEnabled })
        var prefs = SettingsPreferences()
        prefs.screenshotBeautifySettings = session.settings
        let saved = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(prefs))
        precondition(saved.screenshotBeautifySettings == changes.last)
        let next = ScreenshotBeautifySession(source: original, showBeautify: true,
                                             defaultBeautifySettings: saved.screenshotBeautifySettings)
        precondition(next.settings == session.settings)
        let pin = original.forBeautify(settings: style)
        let edit = ScreenshotBeautifySession(source: pin, showBeautify: false,
                                             defaultBeautifySettings: saved.screenshotBeautifySettings) { changes.append($0) }
        precondition(edit.settings == pin.beautify && changes.count == 8)
        edit.reset()
        precondition(edit.settings.isEnabled && changes.last == ScreenshotBeautifySettings())
        for missing in [ScreenshotBackdropStyle.customImage(id: UUID().uuidString),
                        .systemWallpaper(path: "/System/Library/Desktop Pictures/missing-\(UUID()).heic")] {
            var old = pin
            old.beautify.backdrop = missing
            let restored = ScreenshotBeautifySession(source: old, showBeautify: true) { changes.append($0) }
            precondition(restored.settings.backdrop == .gradient(.aurora) && changes.count == 9)
        }

        let store = session.store
        let outside = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).png")
        try ScreenshotImageEncoder.encode(original.image, format: .png).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        for path in [outside.path, "/System/Library/Desktop Pictures/../../.." + outside.path,
                     "/Library/Desktop Pictures Copy/Bad.png", "/System/Library/Desktop Pictures/.thumbnails/Bad.jpg"] {
            precondition(!store.isAvailableSystemWallpaper(path: path))
            let rejected = await store.image(for: .systemWallpaper(path: path), screen: nil)
            precondition(rejected == nil)
        }
        await store.refreshSystemWallpapers()
        let wallpapers = store.systemWallpapers
        precondition(Set(wallpapers.map(\.path)).count == wallpapers.count)
        precondition(Set(wallpapers.map { $0.title.lowercased() }).count == wallpapers.count)
        precondition(wallpapers.allSatisfy { store.isAvailableSystemWallpaper(path: $0.path)
            && !$0.title.localizedCaseInsensitiveContains("thumbnail") && !$0.path.hasSuffix(".mov") })
        let desktop = URL(fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: desktop, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension.lowercased() == "heic" && store.isAvailableSystemWallpaper(path: file.path) {
            precondition(wallpapers.contains { $0.path == file.resolvingSymlinksInPath().path })
        }
        let horizon = desktop.appending(path: ".wallpapers/Sonoma Horizon/Sonoma Horizon.heic")
        if FileManager.default.fileExists(atPath: horizon.path) {
            precondition(wallpapers.contains { $0.path == horizon.path && $0.title == "Sonoma Horizon" })
        }
        if let first = wallpapers.first {
            let style = ScreenshotBackdropStyle.systemWallpaper(path: first.path)
            let thumbnail = await store.image(for: style, screen: nil, thumbnail: true)
            let cached = await store.image(for: style, screen: nil, thumbnail: true)
            precondition(thumbnail != nil && thumbnail === cached)
            if let thumbnail { precondition(max(thumbnail.width, thumbnail.height) <= 240) }
            let full = await store.image(for: style, screen: nil)
            precondition(full != nil)
            if let full { precondition(max(full.width, full.height) <= 8192) }
        }
        print("PASS beautify preference migration, reset, pin styles, missing files and \(wallpapers.count) system wallpapers")
    }

    private static func checkBeautifyTransition() {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let centered = CGRect(x: 520, y: 350, width: 400, height: 200)
        let center = BeautifyStageTransitionMetrics(originScreenRect: centered, screenFrame: primary, imageFrame: centered)
        precondition(center.offset == .zero && center.scale == 1)

        // The second display is to the left and above. The sidebar and asymmetric padding
        // shift the image center to (500, 360) in the editor's top-leading coordinates.
        let secondary = CGRect(x: -1600, y: 300, width: 1600, height: 1000)
        let imageFrame = CGRect(x: 100, y: 160, width: 800, height: 400)
        let topLeft = CGRect(x: -1600, y: 1100, width: 400, height: 200)
        let bottomRight = CGRect(x: -400, y: 300, width: 400, height: 200)
        for (origin, expected) in [(topLeft, CGSize(width: -300, height: -260)),
                                   (bottomRight, CGSize(width: 900, height: 540))] {
            let metrics = BeautifyStageTransitionMetrics(originScreenRect: origin, screenFrame: secondary, imageFrame: imageFrame)
            precondition(metrics.offset == expected && metrics.scale == 0.5)
        }
        for (origin, image) in [(nil, imageFrame), (CGRect.zero, imageFrame), (topLeft, CGRect.zero)] as [(CGRect?, CGRect)] {
            let metrics = BeautifyStageTransitionMetrics(originScreenRect: origin, screenFrame: secondary, imageFrame: image)
            precondition(metrics.offset == .zero && metrics.scale == 1)
        }

        let context = CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let viewport = CGRect(x: 132.5, y: 225, width: 400, height: 200)
        let frozen = ScreenshotArtwork(image: context.makeImage()!, viewport: viewport, document: .init())
        let overlay = ScreenshotAnnotationCanvasView(artwork: frozen, inOverlay: true)
        let clean = context.makeImage()!
        let entry = overlay.artwork.forBeautify(settings: .init(), cleanImage: clean)
        precondition(entry.image === clean && entry.viewport == viewport && entry.document.annotations.isEmpty)
        precondition(entry.beautify.isEnabled)
        let editor = ScreenshotAnnotationCanvasView(artwork: entry, inOverlay: false)
        let arrow = ScreenshotAnnotation(tool: .arrow, start: CGPoint(x: 140, y: 260), end: CGPoint(x: 225, y: 360))
        editor.session.document.put(arrow)
        editor.session.document.translate(id: arrow.id, delta: CGSize(width: 40, height: 20))
        var result = editor.artwork
        result.beautify = .init(isEnabled: true, padding: 82, aspectRatio: .ratio1x1, position: .bottomRight)
        overlay.session.document = result.document
        overlay.session.changed()
        let kept = result.selectionSettings
        precondition(!kept.isEnabled && overlay.artwork.image === frozen.image)
        let reopened = overlay.artwork.forBeautify(settings: kept)
        precondition(reopened.viewport == viewport && reopened.document == editor.session.document)
        precondition(reopened.beautify == result.beautify)
        overlay.session.undo()
        precondition(overlay.session.document.selected == arrow)
        let originalPin = ScreenshotPinPlacement(naturalSize: viewport.size, initialScreenRect: topLeft, visibleFrame: secondary)
        precondition(originalPin.frame == topLeft && originalPin.zoom == 1)
        let smallPin = ScreenshotPinPlacement(naturalSize: viewport.size, initialScreenRect: nil, visibleFrame: secondary)
        precondition(smallPin.frame.size == viewport.size && smallPin.zoom == 1)
        let panorama = ScreenshotPinPlacement(naturalSize: CGSize(width: 3200, height: 50),
                                              initialScreenRect: nil, visibleFrame: secondary)
        precondition(panorama.frame.size == CGSize(width: 1472, height: 23) && secondary.contains(panorama.frame))
        print("PASS screenshot beautify transition geometry, clean capture viewport, annotations, history, settings and pin sizing")
    }
}
