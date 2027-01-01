import AppKit
import LocalStore
import ScreenCaptureKit
import ScreenshotCore
import SwiftUI
import TextRecognition
import ToolService

@main @MainActor
private enum ScreenshotAnnotationRegression {
    // Exercise AppKit's real text view without showing or focusing a window.
    private final class HiddenPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override func makeKey() {}
        override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(!NSApp.isActive && Keychain().isIsolated)
        checkWindowSelection()
        checkSelectionContrast()
        checkReadoutStyle()
        checkWindowOutline()
        checkPinOpacity()
        let symbols: [ScreenshotAnnotationTool: String] = [
            .pen: "screenshot-pencil", .highlighter: "mark-pen", .text: "text-2",
            .stepNumber: "numbers-09-sort-ascending", .mosaic: "mosaic",
            .spotlight: "focus", .magnifier: "search-3",
        ]
        for (tool, name) in symbols {
            precondition(tool.symbol == name && MingCute.image(name).isValid)
        }
        precondition(ScreenshotAnnotationTool.magnifier.shortcut == "G")
        precondition(ScreenshotScrollState.symbol == "arrows-down")
        for (key, asset) in [("search-3", "MingCute-search_3"), ("arrows-down", "MingCute-arrows_down")] {
            let image = MingCute.image(key, size: ScreenshotBarMetrics.toolbar.icon)
            precondition(MingCute.assets[key] == asset && image.isTemplate && image.isValid)
            precondition(image.size == NSSize(width: 18, height: 18))
        }
        precondition(ScreenshotAnnotationTool.pen.shortcut == "B")
        precondition(ScreenshotAnnotationTool.allCases.allSatisfy { $0.shortcut != "P" })
        precondition(LauncherFunctionIcon.Kind.screenshotOCR.symbol == "scan-text")
        for name in [LauncherFunctionIcon.Kind.screenshotOCR.symbol, "corner-up-left", "corner-up-right"] {
            precondition(MingCute.image(name).isValid)
        }
        let offscreen = CommandLine.arguments.contains("--offscreen")
        if !offscreen { try await checkPinMenu() }
        checkPinBorderAndExternalHUD(offscreen: offscreen)
        try await checkOutputStore()
        checkFloatingSurfaceLegacyFallback()
        try await checkToolbarActions()
        checkToolbarCursor()
        checkInspectorHeight()
        checkBeautifyPreview()
        try await checkBeautifyControls()
        checkTransparentWindow()
        checkSelection()
        checkBeautifyTransition()
        checkPinEditing()
        try await checkOverlayConcurrencyAndCleanup()
        try await checkAskAICommandAndCaptureFlow()
        if !CommandLine.arguments.contains("--skip-clipboard") {
            try await checkScreenshotHUDSilence()
        }
        try await checkBeautifyPreferences()
        try await checkWallpaperPreview()
        checkOCR()
        for overlay in [true, false] { checkText(inOverlay: overlay) }
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        print("PASS isActive=false, Keychain.systemOperationCount=0")
        print("PASS screenshot icons, inspector heights, text input, re-editing, export and history in overlay and editor")
    }

    private static func checkWindowSelection() {
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 400)
        let screen = bounds.offsetBy(dx: -640, dy: 180)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        func candidate(_ id: UInt32, _ rect: CGRect, layer: Int = 0, alpha: Double = 1,
                       own: Bool = false) -> ScreenshotWindowCandidate {
            ScreenshotWindowCandidate(windowID: id, ownerPID: own ? ownPID : ownPID + 1,
                ownerName: own ? "Asky" : "Editor", title: "",
                frame: rect.offsetBy(dx: screen.minX, dy: screen.minY), layer: layer, alpha: alpha)
        }
        let target = CGRect(x: 120, y: 80, width: 340, height: 240)
        let front = candidate(4, target, own: true)
        let behind = candidate(5, CGRect(x: 60, y: 60, width: 700, height: 300))
        let image = CGContext(data: nil, width: 1280, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        image.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
        let snapshot = image.makeImage()!
        image.scaleBy(x: 2, y: 2)
        let panel = HiddenPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
        var results: [(CGRect?, ScreenshotWindowCandidate?)] = []
        let start = CGPoint(x: 121, y: 150)
        func checkSnap(_ expected: ScreenshotWindowCandidate,
                       over background: [ScreenshotWindowCandidate]) -> ScreenshotOverlayCanvasView {
            let windows = [candidate(6, bounds, layer: 1000), candidate(7, bounds, layer: 24),
                           candidate(8, bounds, layer: 20), candidate(2, bounds, alpha: 0),
                           candidate(3, CGRect(x: 115, y: 140, width: 20, height: 20)), expected] + background
            let frame = CapturedDisplayFrame(displayID: 7, screenFrame: screen, scaleFactor: 2, image: snapshot, windows: windows)
            let canvas = ScreenshotOverlayCanvasView(frame: bounds, displayFrame: frame, mode: .standard, colorFormat: .hex)
            panel.contentView = canvas
            results.removeAll()
            canvas.onSelectionChanged = { display, rect, window, dragging in
                precondition(display == frame.displayID)
                if !dragging { results.append((rect, window)) }
            }
            let count = ScreenshotCaptureEngine.windowEnumerationCount
            for offset in (0..<120).reversed() {
                let point = CGPoint(x: start.x + CGFloat(offset), y: start.y)
                canvas.mouseMoved(with: mouseEvent(.mouseMoved, at: point))
                precondition(canvas.hoveredWindow == expected && canvas.hoveredColor != nil)
            }
            precondition(ScreenshotCaptureEngine.windowEnumerationCount == count)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: image, flipped: false)
            canvas.draw(bounds)
            NSGraphicsContext.restoreGraphicsState()
            // Two white pixels and a dark guard, all outside the snapped window.
            let row = image.data!.assumingMemoryBound(to: UInt8.self) + 320 * image.bytesPerRow
            precondition(row[237 * 4] == 0 && row[237 * 4 + 3] > row[236 * 4 + 3])
            precondition(row[238 * 4] == 255 && row[239 * 4] == 255)
            precondition(row[240 * 4 + 3] == 0 && row[241 * 4 + 3] == 0)
            canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: start))
            canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 118, y: 150)))
            guard results.count == 1, let rect = results[0].0, let window = results[0].1 else {
                preconditionFailure("Expected a single window selection")
            }
            precondition(rect == expected.frame && window == expected)
            precondition(ScreenshotCropGeometry.canCaptureWindow(window, selection: rect))
            return canvas
        }

        // Launcher, focused onboarding, pinned chat and floating panels share the same PID and level.
        let floating = candidate(1, target, layer: 3, own: true)
        _ = checkSnap(floating, over: [behind])
        _ = checkSnap(candidate(9, target, layer: 3), over: [front])
        _ = checkSnap(candidate(10, target, layer: 101, own: true), over: [floating, front])
        let canvas = checkSnap(front, over: [behind])
        canvas.clearSelection()
        let edge = CGPoint(x: 600, y: 160)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: edge))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: edge))
        precondition(results[1].0 == screen.intersection(behind.frame) && results[1].1 == behind)
        canvas.clearSelection()
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: .zero))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: .zero))
        precondition(results[2].0 == nil && results[2].1 == nil)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: start))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 124, y: 153)))
        precondition(canvas.hoveredWindow == nil && canvas.hoveredColor != nil)
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 91, y: 200)))
        precondition(results[3].0 == CGRect(x: -549, y: 330, width: 30, height: 50) && results[3].1 == nil)
        canvas.clearSelection()
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: start))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: edge))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: start))
        precondition(results[4].0 == nil && results[4].1 == nil && !panel.isVisible)
        print("PASS own and external windows, floating and popup highlights, 120 moves per case without enumeration, click, display clipping, drag and reversal")
    }

    private static func checkReadoutStyle() {
        let style = ScreenshotOverlayTextRenderer.Style(.caption)
        let first = style.line("1111 × 1111")
        let last = style.line("8888 × 8888")
        precondition(first.size.height == 20 && first.size == last.size)
        let label = style.line("Asky – 这是一个很长的窗口名称.png", limit: 90)
        precondition(label.size.width > 0 && label.size.width <= 90 && label.size.height == 20)
        for tone in [ScreenshotFrost.Tone.light, .dark] {
            let ink = NSColor(cgColor: tone.palette.primary)!.usingColorSpace(.sRGB)!
            let secondary = NSColor(cgColor: tone.palette.secondary)!.usingColorSpace(.sRGB)!
            precondition(ink.alphaComponent > secondary.alphaComponent)
            precondition(tone == .dark ? ink.redComponent > 0.9 : ink.redComponent < 0.1)
        }
        print("PASS screenshot 12/20 pt monospaced digits, truncation and both readout polarities")
    }

    private static func checkSelectionContrast() {
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 400)
        let rect = CGRect(x: 120, y: 80, width: 340, height: 240)
        let window = ScreenshotWindowCandidate(windowID: 42, ownerPID: 1, ownerName: "Editor", title: "", frame: rect)
        let panel = HiddenPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
        let modes: [ScreenshotOverlayMode] = [.standard, .captureOnly, .ocrOnly, .pinOnly, .scrollOnly]
        for scale in [1, 2] {
            func bitmap() -> CGContext {
                let ctx = CGContext(data: nil, width: 640 * scale, height: 400 * scale, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                return ctx
            }
            // (y, desktop, window) includes matching and opposite tones away from the grips and loupe.
            let bands = [(120, 0, 0), (150, 32, 32), (180, 32, 255),
                         (220, 224, 0), (250, 224, 224), (280, 255, 255)]
            let source = bitmap()
            func fill(_ area: CGRect, gray: Int) {
                let value = CGFloat(gray) / 255
                source.setFillColor(CGColor(srgbRed: value, green: value, blue: value, alpha: 1))
                source.fill(area)
            }
            for (y, desktop, content) in bands {
                let band = CGRect(x: 0, y: y - 15, width: 640, height: 30)
                fill(band, gray: desktop)
                fill(band.intersection(rect), gray: content)
            }
            let frame = CapturedDisplayFrame(displayID: 7, screenFrame: bounds, scaleFactor: CGFloat(scale),
                                             image: source.makeImage()!, windows: [window])
            for (theme, opacity) in [(NSAppearance.Name.aqua, 0.36), (.darkAqua, 0.52)] {
                for mode in modes {
                    let canvas = ScreenshotOverlayCanvasView(frame: bounds, displayFrame: frame, mode: mode, colorFormat: .hex)
                    panel.contentView = canvas
                    canvas.appearance = NSAppearance(named: theme)
                    func verify() {
                        let layer = bitmap()
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(cgContext: layer, flipped: false)
                        canvas.effectiveAppearance.performAsCurrentDrawingAppearance { canvas.draw(bounds) }
                        NSGraphicsContext.restoreGraphicsState()
                        let result = bitmap()
                        result.draw(frame.image, in: bounds)
                        result.draw(layer.makeImage()!, in: bounds)
                        for (y, desktop, content) in bands {
                            let offset = (result.height - y * scale) * result.bytesPerRow + Int(rect.minX) * scale * 4
                            let edge = result.data!.assumingMemoryBound(to: UInt8.self) + offset
                            let outside = Int(edge[-4 * (scale + 2)])
                            precondition(abs(Double(outside) - Double(desktop) * (1 - opacity)) <= 1,
                                         "\(theme) \(mode) @\(scale)x: gray \(desktop), outside \(outside)")
                            precondition(edge[0] == content && edge[30 * scale * 4] == content,
                                         "Scrim inside selection at y=\(y)")
                            for x in 1...scale { precondition(edge[-4 * x] == 255) }
                            precondition(edge[-4 * (scale + 1)] < 80)
                        }
                    }
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    canvas.mouseMoved(with: mouseEvent(.mouseMoved, at: center))
                    verify()
                    canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: center))
                    canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: center))
                    verify()
                    canvas.clearSelection()
                    let end = CGPoint(x: rect.maxX, y: rect.maxY)
                    canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: rect.origin))
                    canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end))
                    verify()
                    canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: end))
                    verify()
                }
            }
        }
        print("PASS 1x/2x screenshot contrast, both appearances and all modes, hover, snap, drag and resize grips")
    }

    private static func checkWindowOutline() {
        let bounds = CGRect(x: 0, y: 0, width: 384, height: 236)
        let rect = CGRect(x: 82, y: 66, width: 220, height: 104)
        let target = HiddenPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        let window = ScreenshotWindowCandidate(windowID: CGWindowID(target.windowNumber),
            ownerPID: ProcessInfo.processInfo.processIdentifier, ownerName: "Asky", title: "", frame: rect)
        func bitmap() -> CGContext {
            let ctx = CGContext(data: nil, width: 768, height: 472, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.scaleBy(x: 2, y: 2)
            return ctx
        }
        let frame = CapturedDisplayFrame(displayID: 12, screenFrame: bounds, scaleFactor: 2,
                                         image: bitmap().makeImage()!, windows: [window])
        let panel = HiddenPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
        // This test checks geometry only. --window-shadow exercises the actual compositor.
        for radius in [LauncherLayout.shellCornerRadius, AgentLayout.radius] {
            WindowSurface.clipFrame(target.contentView!.superview!, radius: radius, circular: true)
            let canvas = ScreenshotOverlayCanvasView(frame: bounds, displayFrame: frame, mode: .standard, colorFormat: .hex)
            panel.contentView = canvas
            canvas.appearance = NSAppearance(named: .darkAqua)
            canvas.setPreviewStateForTesting(pointer: nil, selection: nil, hoveredWindow: window)
            for snapped in [false, true] {
                if snapped {
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: center))
                    canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: center))
                }
                let layer = bitmap()
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: layer, flipped: false)
                canvas.draw(bounds)
                NSGraphicsContext.restoreGraphicsState()
                let bytes = layer.data!.assumingMemoryBound(to: UInt8.self)
                func alpha(_ x: Int, _ y: Int) -> Int { Int(bytes[y * layer.bytesPerRow + x * 4 + 3]) }
                for d in 3...110 {
                    for (x, y) in [(163 - d, 210), (604 + d, 210), (528, 131 - d), (528, 340 + d)] {
                        precondition(abs(alpha(x, y) - 133) <= 1 && bytes[y * layer.bytesPerRow + x * 4] == 0)
                    }
                }
                precondition(alpha(164, 210) == 0 && alpha(603, 210) == 0)
                let inset = Int((2 * radius * (1 - sqrt(0.5))).rounded())
                for (x, dx) in [(164, 1), (603, -1)] {
                    for (y, dy) in [(132, 1), (339, -1)] {
                        precondition(abs(alpha(x, y) - 133) <= 1)
                        if snapped {
                            precondition(alpha(x + dx * inset, y + dy * inset) == 255)
                        } else {
                            precondition(abs(alpha(x + dx * (inset - 4), y + dy * (inset - 4)) - 133) <= 1)
                            precondition(alpha(x + dx * (inset + 2), y + dy * (inset + 2)) == 0)
                        }
                    }
                }
            }
        }
        let canvas = panel.contentView as! ScreenshotOverlayCanvasView
        // Start just inside the 9 pt hit area. A shifted handle would move the entire crop.
        var resized: CGRect?
        canvas.onSelectionChanged = { _, selection, _, _ in resized = selection }
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: rect.minX + 8, y: rect.midY)))
        let drag = CGPoint(x: rect.minX + 12, y: rect.midY)
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: drag))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: drag))
        precondition(resized?.minX == rect.minX + 4 && resized?.maxX == rect.maxX)
        let manual = bitmap()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: manual, flipped: false)
        canvas.draw(bounds)
        NSGraphicsContext.restoreGraphicsState()
        precondition(abs(Int(manual.data!.assumingMemoryBound(to: UInt8.self)[3]) - 133) <= 1)
        print("PASS 2x Settings and Agent outlines, uniform shadow scrim, arc handles and resize hit area")
    }

    private static func checkPinOpacity() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 200)
        let image = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func makePin(_ panel: ScreenshotPinPanel) -> ScreenshotPinWindowController {
            ScreenshotPinWindowController(id: UUID(), image: image.makeImage()!, artwork: nil, label: nil,
                initialScreenRect: rect, callbacks: ScreenshotPinCallbacks(onEdit: { _, _, _, _, _, _ in },
                    onCopy: { _ in }, onSave: { _, _ in }, onAskAI: { _, _ in }),
                makePanel: { _ in panel }, onClose: { _ in }, onCloseAll: {})
        }
        let panel = ScreenshotPinPanel(contentRect: rect)
        let other = ScreenshotPinPanel(contentRect: rect)
        let pin = makePin(panel), second = makePin(other)
        defer { pin.dismiss(); second.dismiss() }
        let canvas = panel.contentView!
        let menu = canvas.menu(for: NSEvent())!.item(withTitle: L10n.text("透明度"))!.submenu!
        func scroll(_ delta: Int32, _ units: CGScrollEventUnit, flags: CGEventFlags = .maskAlternate,
                    x: CGFloat = 80, phase: CGScrollPhase? = nil, momentum: CGMomentumScrollPhase? = nil) {
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1,
                             wheel1: delta, wheel2: 0, wheel3: 0)!
            if let phase { cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
            if let momentum { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue)) }
            cg.flags = flags
            cg.location = CGPoint(x: x, y: NSScreen.screens[0].frame.maxY - 80)
            let event = NSEvent(cgEvent: cg)!
            precondition(event.locationInWindow == CGPoint(x: x, y: 80))
            precondition(event.hasPreciseScrollingDeltas == (units == .pixel))
            if units == .pixel { precondition(event.scrollingDeltaY == CGFloat(delta)) }
            precondition(event.phase.isEmpty == (phase == nil))
            precondition(event.momentumPhase.isEmpty == (momentum == nil))
            canvas.scrollWheel(with: event)
        }
        func check(_ alpha: CGFloat, _ checked: String) {
            precondition(abs(panel.alphaValue - alpha) < 0.0001 && abs(pin.opacity - alpha) < 0.0001)
            precondition(menu.items.filter { $0.state == .on }.map(\.title) == [checked])
            precondition(second.opacity == 1 && other.alphaValue == 1 && !panel.isVisible && !other.isVisible)
        }
        scroll(0, .pixel, phase: .began)
        for _ in 0..<10 {
            scroll(-12, .pixel, phase: .changed)
            precondition(pin.zoomPercent == 100)
        }
        scroll(35, .pixel, flags: [], phase: .changed)
        scroll(0, .pixel, flags: [], phase: .ended)
        precondition(pin.zoomPercent == 100 && abs(pin.opacity - 0.7) < 0.0001)
        for _ in 0..<30 {
            scroll(35, .pixel, flags: [], momentum: .continuous)
            precondition(pin.zoomPercent == 100 && abs(pin.opacity - 0.7) < 0.0001)
        }
        scroll(0, .pixel, flags: [], momentum: .end)
        scroll(121, .pixel, phase: .changed)
        scroll(35, .pixel, flags: [], phase: .changed)
        scroll(0, .pixel, flags: [], phase: .cancelled)
        for flags: CGEventFlags in [.maskCommand, .maskControl, .maskShift] {
            scroll(12, .pixel, flags: flags)
        }
        scroll(12, .pixel, flags: [], x: -1)
        precondition(pin.zoomPercent == 100 && pin.opacity == 1)
        for frame in 1...20 {
            scroll(12, .pixel, flags: [], phase: frame == 1 ? .began : .changed)
            if frame == 10 { precondition((130...140).contains(pin.zoomPercent)) }
        }
        let lifted = panel.frame.size
        let percent = pin.zoomPercent
        precondition((160...210).contains(percent))
        scroll(0, .pixel, flags: [], phase: .ended)
        for frame in 0..<20 {
            scroll(30, .pixel, flags: [], momentum: frame == 0 ? .begin : .continuous)
            precondition(pin.zoomPercent == percent && panel.frame.size == lifted)
        }
        scroll(0, .pixel, flags: [], momentum: .end)
        for _ in 0..<20 { scroll(-12, .pixel, flags: []) }
        precondition(pin.zoomPercent == 100)
        scroll(800, .pixel, flags: [])
        precondition(pin.zoomPercent == 108)
        scroll(-800, .pixel, flags: [])
        precondition(pin.zoomPercent == 100)
        print("PASS pin 240 pt to \(percent)%, frozen momentum, Option to 70% without zoom, modifiers and spikes")
        scroll(1, .line, flags: [])
        let zoomed = panel.frame.size
        precondition(pin.zoomPercent == 106 && zoomed.width > rect.width)
        scroll(-1, .line, x: -1)
        scroll(-40, .pixel, x: zoomed.width + 1)
        scroll(-1, .line, flags: [.maskAlternate, .maskShift])
        check(1, "100%")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "60%"))
        check(0.6, "60%")
        scroll(-1, .line)
        check(0.55, L10n.format("不透明度: %d%%", 55))
        scroll(1, .line)
        scroll(32, .pixel)
        check(0.68, L10n.format("不透明度: %d%%", 68))
        let reopened = canvas.menu(for: NSEvent())!.item(withTitle: L10n.text("透明度"))!.submenu!
        precondition(reopened.items.first?.state == .on && reopened.items.first?.title.contains("68%") == true)
        reopened.performActionForItem(at: reopened.indexOfItem(withTitle: "100%"))
        precondition(pin.opacity == 1 && panel.alphaValue == 1 && reopened.item(withTitle: "100%")?.state == .on)
        scroll(-76, .pixel)
        precondition(abs(pin.opacity - 0.81) < 0.0001 && reopened.item(withTitle: "80%")?.state == .on)
        scroll(-800, .pixel)
        precondition(pin.opacity == 0.2 && abs(panel.alphaValue - 0.2) < 0.0001 && reopened.item(withTitle: "20%")?.state == .on)
        scroll(800, .pixel)
        precondition(pin.opacity == 1 && panel.alphaValue == 1 && panel.frame.size == zoomed)
        canvas.mouseEntered(with: NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!)
        canvas.layoutSubtreeIfNeeded()
        moreAnchor(in: canvas)!.openMenu()
        let overlay = SettingsMoreMenuPresenter.shared.activeOverlay!
        precondition(overlay.window?.isVisible == false && !panel.isVisible)
        let model = overlay.model
        let opacity = model.entries.first { $0.title == L10n.text("透明度") }!
        model.onInvoke(opacity.id)
        scroll(-128, .pixel)
        precondition(model.entries.first { $0.id == opacity.id }?.value == "68%")
        precondition(model.submenuEntries.allSatisfy { $0.trailingIcon == nil })
        scroll(-32, .pixel)
        precondition(model.submenuEntries.first { $0.title == "60%" }?.trailingIcon == "checkmark")
        model.onInvoke(model.submenuEntries.first { $0.title == "100%" }!.id)
        precondition(panel.alphaValue == 1 && reopened.item(withTitle: "100%")?.state == .on)
        print("PASS pin zoom, bounds, modifiers, two pins, wheel and trackpad opacity, live menu and limits")
    }

    private static func checkPinEditing() {
        final class OffscreenPin: ScreenshotPinPanel {
            var orders: [Bool] = []
            override var canBecomeKey: Bool { false }
            override func orderFrontRegardless() { orders.append(true) }
            override func orderOut(_ sender: Any?) { orders.append(false) }
            override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
        }

        let context = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let rect = CGRect(x: 40, y: 60, width: 200, height: 100)
        let artwork = ScreenshotArtwork(image: image, viewport: rect, document: .init())
        for mode in [ScreenshotEditorPanelMode.none, .beautify, .ocr] {
            let panel = OffscreenPin(contentRect: rect)
            var finish: (@MainActor (ScreenshotEditorWindow.CloseReason) -> Void)?
            var closed: [UUID] = []
            let id = UUID()
            let callbacks = ScreenshotPinCallbacks(onEdit: { input, _, source, requested, originRect, completion in
                precondition(input === image && source?.image === image && requested == mode)
                precondition(originRect == rect)
                precondition(panel.orders.last == false, "Hide the pin before opening the editor")
                finish = completion
            }, onCopy: { _ in }, onSave: { _, _ in }, onAskAI: { _, _ in })
            let pin = ScreenshotPinWindowController(
                id: id, image: image, artwork: artwork, label: nil, initialScreenRect: rect,
                callbacks: callbacks, makePanel: { _ in panel }, onClose: { closed.append($0) }, onCloseAll: {}
            )
            pin.show()
            panel.alphaValue = 0.6
            let frame = panel.frame
            pin.edit(mode)
            pin.edit(mode)
            precondition(panel.orders == [true, false] && closed.isEmpty)
            finish?(.dismiss)
            precondition(panel.orders == [true, false, true] && closed.isEmpty)
            precondition(panel.frame == frame && abs(panel.alphaValue - 0.6) < 0.001)
            pin.edit(mode)
            if mode == .ocr {
                pin.dismiss()
                finish?(.dismiss)
            } else {
                finish?(.pin)
            }
            precondition(closed == [id] && panel.orders.filter { $0 }.count == 2)
        }

        // Beautified pin maps originScreenRect to its inner screenshot frame.
        let beautySettings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .gradient(.aurora), padding: 72,
                                                        cornerRadius: 18, aspectRatio: .ratio1x1, position: .center)
        let beautifiedArtwork = ScreenshotArtwork(image: image, viewport: rect, document: .init(), beautify: beautySettings)
        let beautyLayout = ScreenshotBeautifyLayout(image: image, settings: beautySettings)
        let beautyFrame = CGRect(x: 100, y: 120, width: 320, height: 320)
        var capturedOrigin: CGRect?
        let beautyPanel = OffscreenPin(contentRect: beautyFrame)
        let beautyPin = ScreenshotPinWindowController(
            id: UUID(), image: image, artwork: beautifiedArtwork, label: nil, initialScreenRect: beautyFrame,
            callbacks: ScreenshotPinCallbacks(onEdit: { _, _, _, _, originRect, completion in
                capturedOrigin = originRect
                completion(.dismiss)
            }, onCopy: { _ in }, onSave: { _, _ in }, onAskAI: { _, _ in }),
            makePanel: { _ in beautyPanel }, onClose: { _ in }, onCloseAll: {}
        )
        beautyPin.show()
        beautyPin.edit(.ocr)
        let expectedInner = CGRect(
            x: beautyFrame.minX + beautyLayout.frame.minX * (beautyFrame.width / beautyLayout.canvas.width),
            y: beautyFrame.minY + beautyLayout.frame.minY * (beautyFrame.height / beautyLayout.canvas.height),
            width: beautyLayout.frame.width * (beautyFrame.width / beautyLayout.canvas.width),
            height: beautyLayout.frame.height * (beautyFrame.height / beautyLayout.canvas.height)
        )
        precondition(capturedOrigin != nil && abs(capturedOrigin!.minX - expectedInner.minX) < 0.01 &&
                     abs(capturedOrigin!.minY - expectedInner.minY) < 0.01 &&
                     abs(capturedOrigin!.width - expectedInner.width) < 0.01 &&
                     abs(capturedOrigin!.height - expectedInner.height) < 0.01)

        // Turning off Beautify or OCR returns to the pin/selection unless the user entered annotation mode or edited.
        var pinBeautify = ScreenshotEditorReturnState(source: .pin(wasBeautified: false), entryPanel: .beautify, initialPanel: .beautify)
        precondition(pinBeautify.actionForToggleBeautify(currentPanel: .beautify, hasAnnotationEdits: false) == .returnToSource)
        precondition(pinBeautify.actionForToggleBeautify(currentPanel: .beautify, hasAnnotationEdits: true) == .setPanel(.none))
        precondition(pinBeautify.actionForToggleOCR(currentPanel: .beautify, isBeautifyActive: true, hasAnnotationEdits: false) == .setPanel(.ocr))
        precondition(pinBeautify.actionForToggleOCR(currentPanel: .ocr, isBeautifyActive: true, hasAnnotationEdits: false) == .dismissOCR)

        var pinOCR = ScreenshotEditorReturnState(source: .pin(wasBeautified: false), entryPanel: .ocr, initialPanel: .ocr)
        precondition(pinOCR.actionForToggleOCR(currentPanel: .ocr, isBeautifyActive: false, hasAnnotationEdits: false) == .returnToSource)
        pinOCR.exitOCRForAnnotation()
        precondition(pinOCR.actionForToggleOCR(currentPanel: .ocr, isBeautifyActive: false, hasAnnotationEdits: false) == .dismissOCR)

        var beautifiedPinOCR = ScreenshotEditorReturnState(source: .pin(wasBeautified: true), entryPanel: .ocr, initialPanel: .ocr)
        precondition(beautifiedPinOCR.actionForToggleOCR(currentPanel: .ocr, isBeautifyActive: true, hasAnnotationEdits: false) == .returnToSource)
        precondition(beautifiedPinOCR.actionForToggleBeautify(currentPanel: .ocr, hasAnnotationEdits: false) == .setPanel(.beautify))
        precondition(beautifiedPinOCR.actionForToggleOCR(currentPanel: .ocr, isBeautifyActive: true, hasAnnotationEdits: false) == .dismissOCR)

        var beautifiedPinBeautify = ScreenshotEditorReturnState(source: .pin(wasBeautified: true), entryPanel: .beautify, initialPanel: .beautify)
        precondition(beautifiedPinBeautify.actionForToggleBeautify(currentPanel: .beautify, hasAnnotationEdits: false) == .setPanel(.none))

        var pinAnnotate = ScreenshotEditorReturnState(source: .pin(wasBeautified: false), entryPanel: .none, initialPanel: .none)
        precondition(pinAnnotate.actionForToggleBeautify(currentPanel: .beautify, hasAnnotationEdits: false) == .setPanel(.none))
        precondition(pinAnnotate.actionForToggleOCR(currentPanel: .ocr, isBeautifyActive: false, hasAnnotationEdits: false) == .dismissOCR)

        var selectionOCR = ScreenshotEditorReturnState(source: .selection, entryPanel: .ocr, initialPanel: .ocr)
        precondition(selectionOCR.actionForToggleOCR(currentPanel: .ocr, isBeautifyActive: false, hasAnnotationEdits: false) == .returnToSource)
        var selectionBeautify = ScreenshotEditorReturnState(source: .selection, entryPanel: .beautify, initialPanel: .beautify)
        precondition(selectionBeautify.actionForToggleBeautify(currentPanel: .beautify, hasAnnotationEdits: true) == .returnToSource)
        precondition(selectionBeautify.actionForToggleOCR(currentPanel: .ocr, isBeautifyActive: true, hasAnnotationEdits: false) == .dismissOCR)

        var standalone = ScreenshotEditorReturnState(source: .standalone, entryPanel: .beautify, initialPanel: .beautify)
        precondition(standalone.actionForToggleBeautify(currentPanel: .beautify, hasAnnotationEdits: false) == .setPanel(.none))
        precondition(standalone.actionForToggleOCR(currentPanel: .ocr, isBeautifyActive: false, hasAnnotationEdits: false) == .dismissOCR)

        print("PASS pin suspension, restoration, replacement, return transitions and dismissal for annotation, beautify and OCR")
    }

    private static func moreAnchor(in view: NSView) -> SettingsMoreMenuAnchorView? {
        if let anchor = view as? SettingsMoreMenuAnchorView { return anchor }
        for child in view.subviews where !child.isHidden {
            if let result = moreAnchor(in: child) { return result }
        }
        return nil
    }

    private static func checkPinMenu() async throws {
        let visible = CGRect(x: -1440, y: 160, width: 1440, height: 860)
        for y in [visible.minY + 20, visible.midY, visible.maxY - 48] {
            for x in [visible.minX + 12 + 84, visible.maxX - 48] {
                let anchor = CGRect(x: x, y: y, width: 36, height: 36)
                let layout = ScreenshotPinMenuLayout(anchor: anchor, visibleFrame: visible,
                                                     size: CGSize(width: 168, height: 406))
                func screenRect(_ rect: CGRect) -> CGRect {
                    CGRect(x: layout.frame.minX + rect.minX, y: layout.frame.maxY - rect.maxY,
                           width: rect.width, height: rect.height)
                }
                precondition(screenRect(layout.trigger) == anchor)
                let menu = screenRect(layout.placement.menuRect)
                precondition(visible.contains(menu))
                precondition(menu.contains(CGRect(x: anchor.maxX - 120, y: anchor.minY, width: 120, height: 36)))
                if y != visible.midY { precondition(layout.placement.expandsUpward == (y < visible.midY)) }
            }
        }

        let context = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let expectedTitles = [L10n.text("编辑标注"), L10n.text("美化"), L10n.text("提取文字"), L10n.text("问 Asky"),
                              L10n.text("透明度"), L10n.text("缩放比例"), L10n.text("关闭全部贴图")]
        let screenFrame = NSScreen.main!.visibleFrame
        for width: CGFloat in [170, 220, 322, 340, 480] {
            let rect = CGRect(x: screenFrame.minX + 100, y: screenFrame.minY + 80, width: width, height: 100)
            let panel = ScreenshotPinPanel(contentRect: rect)
            panel.appearance = NSAppearance(named: width == 322 ? .darkAqua : .aqua)
            var closedAll = 0
            var closedCurrent = 0
            let pin = ScreenshotPinWindowController(
                id: UUID(), image: context.makeImage()!, artwork: nil, label: nil, initialScreenRect: rect,
                callbacks: ScreenshotPinCallbacks(onEdit: { _, _, _, _, _, _ in }, onCopy: { _ in },
                                                  onSave: { _, _ in }, onAskAI: { _, _ in }),
                makePanel: { _ in panel }, onClose: { _ in closedCurrent += 1 }, onCloseAll: { closedAll += 1 }
            )
            defer { pin.dismiss() }
            let canvas = panel.contentView!
            canvas.mouseEntered(with: NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                            trackingNumber: 0, userData: nil)!)
            canvas.layoutSubtreeIfNeeded()
            if let contextMenu = canvas.menu(for: NSEvent()) {
                let titles = contextMenu.items.filter { !$0.isSeparatorItem }.map(\.title)
                precondition(titles.count == 10 && titles.suffix(2) == [L10n.text("关闭贴图"), L10n.text("关闭全部贴图")])
                let opacity = contextMenu.item(withTitle: L10n.text("透明度"))!.submenu!
                let zoom = contextMenu.item(withTitle: L10n.text("缩放比例"))!.submenu!
                precondition(opacity.items.map(\.title) == ["100%", "80%", "60%", "40%", "20%"])
                precondition(zoom.items.map(\.title) == ["25%", "50%", "75%", "100%", "125%", "150%", "200%", "300%", "400%"])
                precondition(zoom.item(withTitle: "100%")?.state == .on)
                zoom.performActionForItem(at: zoom.indexOfItem(withTitle: "200%"))
                precondition(panel.frame.size == CGSize(width: width * 2, height: rect.height * 2))
                zoom.performActionForItem(at: zoom.indexOfItem(withTitle: "100%"))
                precondition(panel.frame == rect)
                canvas.layoutSubtreeIfNeeded()
                contextMenu.performActionForItem(at: contextMenu.numberOfItems - 1)
                precondition(closedAll == 1 && closedCurrent == 0)
            } else {
                preconditionFailure("Missing pin right-click context menu")
            }
            guard let button = moreAnchor(in: canvas) else { preconditionFailure("Missing pin menu trigger") }
            let close = canvas.subviews.first { $0.frame.size == ScreenshotPinHUDLayout.closeButtonSize }!
            precondition(!close.isHidden)
            let origin = panel.convertToScreen(button.convert(button.bounds, to: nil))
            button.openMenu()
            canvas.layoutSubtreeIfNeeded()
            precondition(!close.isHidden, "The pin close button must remain mounted behind the menu")
            try await Task.sleep(for: .milliseconds(200))
            let presenter = SettingsMoreMenuPresenter.shared
            guard let overlay = presenter.activeOverlay, let window = overlay.window else {
                preconditionFailure("Pin did not open the shared menu")
            }
            let model = overlay.model
            precondition(!window.isVisible && !panel.isVisible && window !== panel)
            precondition(model.motion == .quick && model.isExpanded && model.menuRows == .compact)
            precondition(model.triggerRect.size == CGSize(width: 36, height: 36))
            precondition(window.level > panel.level)
            let toolbar = CGRect(x: origin.maxX - 120, y: origin.minY, width: 120, height: 36)
            let menu = model.placement.menuRect
            let screenMenu = CGRect(x: window.frame.minX + menu.minX, y: window.frame.maxY - menu.maxY,
                                    width: menu.width, height: menu.height)
            precondition(screenMenu.contains(toolbar), "Menu \(screenMenu) must cover toolbar \(toolbar) on pin \(panel.frame)")
            for x in [toolbar.minX + 22, toolbar.minX + 56, origin.midX] {
                let point = window.convertPoint(fromScreen: CGPoint(x: x, y: origin.midY))
                precondition(overlay.containsWindowPoint(point) && overlay.hitTest(point) != nil)
            }
            precondition(window.frame.minX + model.triggerRect.minX == origin.minX)
            precondition(window.frame.maxY - model.triggerRect.maxY == origin.minY)
            precondition(model.entries.filter(\.isSelectable).compactMap(\.title) == expectedTitles,
                         "Width \(width) got \(model.entries.filter(\.isSelectable).compactMap(\.title))")
            precondition(model.entries.filter(\.isSelectable).allSatisfy { $0.resolvedActionIcon != nil })
            let root = model.placement.menuRect
            precondition(root.size == SettingsMoreMenuPlacement.contentSize(entries: model.entries, menuRows: model.menuRows))
            let opacity = model.entries.first { $0.title == L10n.text("透明度") }!
            let zoom = model.entries.first { $0.title == L10n.text("缩放比例") }!
            precondition(opacity.value == "100%" && zoom.value == "100%")
            precondition(model.entries.first?.icon == "line-squiggle" && model.entries.last?.icon == "xmark.circle")
            for x in [visible.minX + 12 + 84, visible.maxX - 48] {
                for y in [visible.minY + 20, visible.maxY - 48] {
                    let layout = ScreenshotPinMenuLayout(anchor: CGRect(x: x, y: y, width: 36, height: 36),
                                                         visibleFrame: visible, size: root.size, entries: model.entries)
                    precondition(layout.submenuRects.count == 2)
                    for child in layout.submenuRects.values {
                        let parent = layout.placement.menuRect
                        precondition(x < visible.midX ? child.minX > parent.maxX : child.maxX < parent.minX)
                        let screen = CGRect(x: layout.frame.minX + child.minX, y: layout.frame.maxY - child.maxY,
                                            width: child.width, height: child.height)
                        precondition(visible.contains(screen))
                    }
                }
            }
            model.onInvoke(opacity.id)
            precondition(model.submenuEntries.compactMap(\.title) == ["100%", "80%", "60%", "40%", "20%"])
            precondition(model.submenuEntries.first?.trailingIcon == "checkmark")
            precondition(model.entries.compactMap(\.title) == expectedTitles && model.placement.menuRect == root)
            canvas.layoutSubtreeIfNeeded()
            precondition(!close.isHidden && moreAnchor(in: canvas) === button)
            let child = model.submenuRect!
            let point = CGPoint(x: child.midX, y: window.frame.height - child.midY)
            precondition(overlay.containsWindowPoint(point) && overlay.hitTest(point) != nil)
            precondition(model.handleSubmenuKey(53) && model.submenuRect == nil && !model.isClosing)
            precondition(!overlay.containsWindowPoint(point))
            model.moveHighlight(delta: 1)
            precondition(model.highlightedID == zoom.id && model.handleSubmenuKey(124))
            let selected = model.submenuEntries.first { $0.title == "100%" }!
            precondition(selected.trailingIcon == "checkmark" && model.highlightedID == selected.id)
            precondition(model.handleSubmenuKey(123) && model.submenuRect == nil)
            model.hover(zoom.id, inSubmenu: false)
            try await Task.sleep(for: .milliseconds(240))
            precondition(model.placement.menuRect == root && model.submenuID == zoom.id)
            if width == 322 {
                model.onInvoke(model.submenuEntries.first { $0.title == "150%" }!.id)
                precondition(panel.frame.size == CGSize(width: 483, height: 150))
                let reset = canvas.menu(for: NSEvent())!.item(withTitle: L10n.text("缩放比例"))!.submenu!
                precondition(reset.item(withTitle: "150%")?.state == .on)
                reset.performActionForItem(at: reset.indexOfItem(withTitle: "100%"))
                precondition(panel.frame.size == rect.size)
            } else if width == 480 {
                model.onInvoke(model.entries.last!.id)
                precondition(closedAll == 2 && closedCurrent == 0)
            } else {
                model.onInvoke(opacity.id)
                model.onInvoke(model.submenuEntries.first { $0.title == "60%" }!.id)
                precondition(abs(panel.alphaValue - 0.6) < 0.001)
                let updated = canvas.menu(for: NSEvent())!.item(withTitle: L10n.text("透明度"))!.submenu!
                precondition(updated.item(withTitle: "60%")?.state == .on)
            }
            try await Task.sleep(for: .milliseconds(180))
            precondition(presenter.activeOverlay == nil)
            canvas.layoutSubtreeIfNeeded()
            precondition(!close.isHidden, "Close must stay visible while the pin is hovered")
        }
        print("PASS pin More menu, side submenus, keyboard navigation, opacity, zoom, reset and Close All Pins")
    }

    private static func checkPinBorderAndExternalHUD(offscreen: Bool) {
        let originalBrand = BrandTheme.shared.color
        defer { BrandTheme.shared.color = originalBrand }

        // 1. Default resting border uses the selected brand color (not hover-only green).
        let lightAppearance = NSAppearance(named: .aqua)!
        let darkAppearance = NSAppearance(named: .darkAqua)!
        for brand in [BrandColor.purple, .blue, .orange] {
            BrandTheme.shared.color = brand
            let resting = ScreenshotPinBorderStyle.resolved(
                isActive: false,
                size: CGSize(width: 240, height: 140)
            )
            precondition(resting.lineWidth == 2.0, "Default pin border must be visible at rest")
            for appearance in [lightAppearance, darkAppearance] {
                var actual: NSColor?
                var expected: NSColor?
                appearance.performAsCurrentDrawingAppearance {
                    actual = resting.color.usingColorSpace(.sRGB)
                    expected = brand.nsColor.withAlphaComponent(0.9).usingColorSpace(.sRGB)
                }
                guard let actual, let expected else { preconditionFailure("Unable to resolve brand border color") }
                precondition(
                    abs(actual.redComponent - expected.redComponent) < 0.01
                        && abs(actual.greenComponent - expected.greenComponent) < 0.01
                        && abs(actual.blueComponent - expected.blueComponent) < 0.01
                        && abs(actual.alphaComponent - expected.alphaComponent) < 0.01,
                    "Pin resting border must match brand color \(brand.rawValue)"
                )
            }
        }

        // Render a resting (non-hovered, non-focused) pin canvas and sample its edge pixel to confirm brand color.
        BrandTheme.shared.color = .purple
        let whiteCtx = CGContext(data: nil, width: 120, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        whiteCtx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        whiteCtx.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
        let whiteImage = whiteCtx.makeImage()!

        let borderRect = CGRect(x: 200, y: 200, width: 60, height: 60)
        let borderPanel = ScreenshotPinPanel(contentRect: borderRect)
        borderPanel.appearance = lightAppearance
        let borderPin = ScreenshotPinWindowController(
            id: UUID(), image: whiteImage, artwork: nil, label: nil, initialScreenRect: borderRect,
            callbacks: ScreenshotPinCallbacks(onEdit: { _, _, _, _, _, _ in }, onCopy: { _ in },
                                              onSave: { _, _ in }, onAskAI: { _, _ in }),
            makePanel: { _ in borderPanel }, onClose: { _ in }, onCloseAll: {}
        )
        defer { borderPin.dismiss() }
        let borderCanvas = borderPanel.contentView!
        borderCanvas.appearance = lightAppearance
        guard let rep = borderCanvas.bitmapImageRepForCachingDisplay(in: borderCanvas.bounds) else {
            preconditionFailure("Failed to allocate pin border bitmap")
        }
        guard let layer = borderCanvas.layer, let bitmap = NSGraphicsContext(bitmapImageRep: rep) else {
            preconditionFailure("Missing pin layers")
        }
        let imageLayer = layer.sublayers?.first { $0.contents != nil && $0.minificationFilter == .trilinear }
        let stroke = layer.sublayers?.first { $0.borderWidth == 2 }
        precondition(imageLayer?.cornerCurve == .continuous && stroke?.cornerCurve == .continuous)
        precondition(imageLayer?.cornerRadius == DSRadius.window && stroke?.cornerRadius == imageLayer?.cornerRadius)
        precondition(imageLayer?.contents as AnyObject? === whiteImage && stroke?.borderColor?.alpha == 0.9)
        borderPanel.onKeyChange?(true)
        precondition(imageLayer?.contents as AnyObject? === whiteImage && stroke?.borderColor?.alpha == 1)
        borderPanel.onKeyChange?(false)
        // The bitmap graphics context already carries its Retina transform.
        layer.render(in: bitmap.cgContext)
        // Sample the middle of the top edge (away from rounded corners) where the 2pt brand border sits.
        guard let edgeColor = rep.colorAt(x: Int(rep.pixelsWide / 2), y: 0)?.usingColorSpace(.sRGB) else {
            preconditionFailure("Failed to sample pin border pixel")
        }
        // Purple brand color in light mode is #6A4FE0 (B > R > G), definitely not green (G > R, G > B).
        precondition(
            edgeColor.blueComponent > 0.7 && edgeColor.blueComponent > edgeColor.greenComponent + 0.3,
            "Resting pin edge should draw purple brand border, got \(edgeColor)"
        )

        // Standard pin corner radius matches LauncherLayout.shellCornerRadius (24 pt) and scales down on tiny pins.
        precondition(ScreenshotPinBorderStyle.cornerRadius(for: CGSize(width: 240, height: 140)) == LauncherLayout.shellCornerRadius)
        precondition(ScreenshotPinBorderStyle.cornerRadius(for: CGSize(width: 16, height: 16)) < 8)
        precondition(ScreenshotPinBorderStyle.resolved(isActive: false, size: CGSize(width: 10, height: 10)).lineWidth <= 2.0)

        // 2. External HUD threshold and geometry across edges and tiny/panoramic shapes.
        precondition(!ScreenshotPinHUDLayout.shouldUseExternalHUD(pinSize: CGSize(width: 170, height: 84)))
        precondition(ScreenshotPinHUDLayout.shouldUseExternalHUD(pinSize: CGSize(width: 169, height: 100)))
        precondition(ScreenshotPinHUDLayout.shouldUseExternalHUD(pinSize: CGSize(width: 300, height: 83)))
        precondition(ScreenshotPinHUDLayout.shouldUseExternalHUD(pinSize: CGSize(width: 40, height: 40)))

        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let toolbarSize = CGSize(width: 128, height: 42)
        let samplePins: [CGRect] = [
            CGRect(x: 680, y: 420, width: 48, height: 48),     // center tiny square
            CGRect(x: 680, y: 12, width: 40, height: 20),      // bottom-edge ultra-short
            CGRect(x: 680, y: 868, width: 40, height: 20),     // top-edge ultra-short
            CGRect(x: 1388, y: 856, width: 40, height: 24),    // top-right corner
            CGRect(x: 12, y: 12, width: 40, height: 24),       // bottom-left corner
            CGRect(x: 0, y: 450, width: 1440, height: 36),     // full-width short strip
            CGRect(x: 20, y: 200, width: 48, height: 320),     // tall narrow strip
        ]
        for pinRect in samplePins {
            let layout = ScreenshotPinHUDLayout(pinFrame: pinRect, visibleFrame: visible, toolbarSize: toolbarSize)
            precondition(visible.contains(layout.toolbarFrame), "Toolbar must stay inside screen for \(pinRect)")
            precondition(visible.contains(layout.closeFrame), "Close button must stay inside screen for \(pinRect)")
            precondition(!layout.toolbarFrame.intersects(pinRect), "Toolbar must stay outside pin \(pinRect)")
            precondition(layout.closeFrame.intersects(pinRect), "Close button should straddle top-right corner of pin \(pinRect)")
            precondition(!layout.toolbarFrame.intersects(layout.closeFrame), "Toolbar and close must not overlap for \(pinRect)")
        }

        // Hover bridge keeps controls alive in the gap between the pin and external HUD controls,
        // while the close button straddles the top-right corner (overlapping part of the pin and extending outside).
        let centerPin = CGRect(x: 680, y: 420, width: 48, height: 48)
        let centerLayout = ScreenshotPinHUDLayout(pinFrame: centerPin, visibleFrame: visible, toolbarSize: toolbarSize)
        precondition(centerLayout.toolbarBelow && centerLayout.closeOnRight)
        precondition(centerLayout.closeFrame.intersects(centerPin) && !centerPin.contains(centerLayout.closeFrame))
        precondition(centerLayout.closeFrame.maxX > centerPin.maxX && centerLayout.closeFrame.maxY > centerPin.maxY)
        precondition(centerLayout.isPointInHoverZone(CGPoint(x: centerPin.midX, y: centerPin.minY - 3), pinFrame: centerPin))
        precondition(centerLayout.isPointInHoverZone(CGPoint(x: centerLayout.closeFrame.midX, y: centerLayout.closeFrame.midY), pinFrame: centerPin))
        precondition(!centerLayout.isPointInHoverZone(CGPoint(x: 100, y: 100), pinFrame: centerPin))

        if offscreen { return }
        // 3. End-to-end controller verification for tiny pins: internal HUD stays hidden, external toolbar + close mount outside.
        let smallRects = [
            CGRect(x: 400, y: 300, width: 60, height: 40),
            CGRect(x: 400, y: 300, width: 280, height: 48),
        ]
        for smallRect in smallRects {
            let panel = ScreenshotPinPanel(contentRect: smallRect)
            let pin = ScreenshotPinWindowController(
                id: UUID(), image: whiteImage, artwork: nil, label: nil, initialScreenRect: smallRect,
                callbacks: ScreenshotPinCallbacks(onEdit: { _, _, _, _, _, _ in }, onCopy: { _ in },
                                                  onSave: { _, _ in }, onAskAI: { _, _ in }),
                makePanel: { _ in panel }, onClose: { _ in }, onCloseAll: {}
            )
            defer { pin.dismiss() }
            let canvas = panel.contentView!
            canvas.mouseEntered(with: NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                            trackingNumber: 0, userData: nil)!)
            canvas.layoutSubtreeIfNeeded()
            precondition(canvas.subviews.allSatisfy(\.isHidden), "Small pin \(smallRect) must not place HUD controls inside the image")
            guard let extToolbar = pin.externalToolbarPanel, let extClose = pin.externalClosePanel else {
                preconditionFailure("Small pin \(smallRect) must create external toolbar and close panels on hover")
            }
            precondition(!extToolbar.frame.intersects(panel.frame), "External toolbar must sit outside \(smallRect)")
            precondition(extClose.frame.intersects(panel.frame) && !panel.frame.contains(extClose.frame),
                         "External close button must straddle top-right corner of \(smallRect)")
            precondition(!extToolbar.frame.intersects(extClose.frame), "External toolbar and close must not overlap")
            precondition(extToolbar.frame.width == 116, "Unexpected toolbar width \(extToolbar.frame.width)")

            guard let extToolbarContent = extToolbar.contentView else { preconditionFailure("Missing external toolbar") }
            guard let anchor = moreAnchor(in: extToolbarContent) else { preconditionFailure("Missing external More button") }
            if let toolbarRep = extToolbarContent.bitmapImageRepForCachingDisplay(in: extToolbarContent.bounds) {
                extToolbarContent.cacheDisplay(in: extToolbarContent.bounds, to: toolbarRep)
                for (cx, cy) in [(0, 0), (toolbarRep.pixelsWide - 1, 0), (0, toolbarRep.pixelsHigh - 1),
                                 (toolbarRep.pixelsWide - 1, toolbarRep.pixelsHigh - 1)] {
                    let alpha = toolbarRep.colorAt(x: cx, y: cy)?.alphaComponent ?? 1
                    precondition(alpha < 0.05, "External toolbar corner (\(cx),\(cy)) must stay transparent (continuous glass), got alpha \(alpha)")
                }
            }
            anchor.openMenu()
            let presenter = SettingsMoreMenuPresenter.shared
            guard let overlay = presenter.activeOverlay, let menuWindow = overlay.window else {
                preconditionFailure("Missing external menu")
            }
            let model = overlay.model
            precondition(menuWindow.level > extClose.level && menuWindow.level > extToolbar.level)
            precondition(model.placement.menuRect.contains(model.triggerRect))
            if smallRect.width == 60 {
                // With a narrow pin the menu covers the close control. It must own the click there.
                let center = CGPoint(x: extClose.frame.midX, y: extClose.frame.midY)
                let point = menuWindow.convertPoint(fromScreen: center)
                precondition(overlay.containsWindowPoint(point) && overlay.hitTest(point) != nil)
            }
            let closeFrame = extClose.frame
            model.onInvoke(model.entries.first { $0.title == L10n.text("缩放比例") }!.id)
            panel.setFrameOrigin(CGPoint(x: smallRect.minX + 20, y: smallRect.minY))
            panel.onFrameDidMove?()
            precondition(extClose.frame == closeFrame.offsetBy(dx: 20, dy: 0))
            precondition(menuWindow.level > extClose.level)
            model.onInvoke(model.submenuEntries.first { $0.title == "200%" }!.id)
            precondition(panel.frame.size == CGSize(width: smallRect.width * 2, height: smallRect.height * 2))
            presenter.dismiss(animated: false)
        }

        print("PASS pin default brand border and small-pin external hover toolbar and close button")
    }

    private static func checkOCR() {
        let context = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .gradient(.aurora), padding: 72,
                                                  cornerRadius: 18, aspectRatio: .ratio1x1, position: .bottomRight)
        let source = ScreenshotArtwork(image: context.makeImage()!, viewport: CGRect(x: 0, y: 0, width: 200, height: 100),
                                       document: .init(), beautify: settings)
        let beauty = ScreenshotBeautifySession(source: source, initialPanel: .ocr)
        let layout = ScreenshotBeautifyLayout(image: source.image, settings: settings)
        func checkPanel(_ mode: ScreenshotEditorPanelMode) {
            precondition(beauty.panelMode == mode && beauty.settings == settings)
            let output = ScreenshotBeautifyRenderer.render(baseImage: source.image, annotations: source.document,
                                                           settings: beauty.settings, backdropImage: nil)!
            precondition(output.width == Int(layout.canvas.width) && output.height == Int(layout.canvas.height))
        }
        checkPanel(.ocr)
        beauty.dismissOCR()
        checkPanel(.beautify)
        beauty.setPanel(.ocr)
        checkPanel(.ocr)
        beauty.dismissOCR()
        checkPanel(.beautify)
        beauty.setPanel(.ocr)
        checkPanel(.ocr)
        let raw = source.forEditor(.ocr, settings: .init(backdrop: .none))
        let fromOCR = ScreenshotBeautifySession(source: raw, initialPanel: .ocr, defaultBeautifySettings: raw.beautify)
        precondition(!fromOCR.settings.isActive)
        fromOCR.dismissOCR()
        precondition(fromOCR.panelMode == .none && fromOCR.settings == raw.beautify)
        fromOCR.setPanel(.ocr)
        fromOCR.setPanel(.beautify)
        precondition(fromOCR.settings.isActive && fromOCR.settings.backdrop == .gradient(.aurora))
        fromOCR.setPanel(.none)
        precondition(!fromOCR.settings.isEnabled)
        fromOCR.setPanel(.beautify)
        precondition(fromOCR.settings.isActive)

        let ocr = ScreenshotOCRSession()
        let blocks: [OCRHelperProtocol.TextBlock] = [
            .init(text: "Hello", x: 0.125, y: 0.75, width: 0.25, height: 0.125),
            .init(text: "世界", x: 0.5, y: 0.75, width: 0.25, height: 0.125),
            .init(text: "Second", x: 0.125, y: 0.25, width: 0.25, height: 0.125),
        ]
        precondition(blocks[0].topLeftRect == CGRect(x: 0.125, y: 0.125, width: 0.25, height: 0.125))
        ocr.finish(blocks)
        precondition(ocr.fullText == "Hello 世界\nSecond" && ocr.preferredSelectedCopyText == nil)
        ocr.updateMarquee(CGRect(x: 0.7, y: 0.2, width: -0.5, height: -0.1))
        precondition(ocr.marqueeNormalizedRect != nil && ocr.selectedBlockIndices == [0, 1])
        ocr.endMarquee()
        precondition(ocr.marqueeNormalizedRect == nil && ocr.displayedText == "Hello 世界")
        precondition(ocr.preferredSelectedCopyText == ocr.boxedText)
        let panel = HiddenPanel(contentRect: CGRect(x: 0, y: 0, width: 712, height: 500),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let inspector = ScreenshotOCRInspector(ocr: ocr)
        let host = NSHostingView(rootView: inspector.environment(\.colorScheme, .light))
        host.frame = CGRect(x: 400, y: 0, width: 312, height: 500)
        panel.contentView!.addSubview(host)
        host.layoutSubtreeIfNeeded()
        guard let view = ocr.textView else { preconditionFailure("Missing extracted text view") }
        precondition(!view.isEditable && view.isSelectable && view.string == ocr.boxedText)
        view.setSelectedRange(NSRange(location: 6, length: 2))
        for scheme in [ColorScheme.light, .dark] {
            host.rootView = inspector.environment(\.colorScheme, scheme)
            host.layoutSubtreeIfNeeded()
            let colors = view.selectedTextAttributes
            precondition(colors[.backgroundColor] as? NSColor == DSColor.Interaction.textSelection(scheme))
            precondition(colors[.foregroundColor] == nil)
            let paragraph = view.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            precondition(paragraph?.minimumLineHeight == 22 && paragraph?.maximumLineHeight == 22)
            precondition(view.font?.pointSize == 14 && view.selectedRange() == NSRange(location: 6, length: 2))
        }
        precondition(ocr.preferredSelectedCopyText == "世界" && ocr.fullText == "Hello 世界\nSecond")
        ocr.selectBlock(at: CGPoint(x: 0.2, y: 0.7))
        precondition(ocr.selectedBlockIndices == [2] && ocr.preferredSelectedCopyText == "Second")
        ocr.selectBlock(at: CGPoint(x: 0.9, y: 0.8))
        precondition(ocr.selectedBlockIndices.isEmpty && ocr.preferredSelectedCopyText == nil)
        precondition(ocr.displayedText == ocr.fullText)
        // Use the actual editor hierarchy at a fractional scale with asymmetric padding.
        let canvas = ScreenshotAnnotationCanvasView(artwork: source, inOverlay: false)
        precondition(!canvas.isOpaque && !canvas.artwork.beautify.isEnabled && canvas.artwork.image === source.image)
        beauty.isPresented = true
        let stage = NSHostingView(rootView: BeautifyStage(canvas: canvas, beauty: beauty, ocr: ocr,
                                                           originScreenRect: nil, screenFrame: panel.frame))
        stage.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        panel.contentView!.addSubview(stage)
        stage.layoutSubtreeIfNeeded()
        let scale = 400 / layout.canvas.width
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: (layout.frame.minX + x) * scale, y: (layout.frame.minY + y) * scale)
        }
        let start = point(40, 180), end = point(270, 155), click = point(80, 60)
        guard let input = stage.hitTest(start) else { preconditionFailure("Missing OCR overlay") }
        precondition(input !== stage.hitTest(CGPoint(x: 10, y: 10)))
        input.mouseDown(with: mouseEvent(.leftMouseDown, at: click))
        input.mouseUp(with: mouseEvent(.leftMouseUp, at: click))
        precondition(ocr.selectedBlockIndices == [2])
        input.mouseDown(with: mouseEvent(.leftMouseDown, at: start))
        input.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end))
        precondition(ocr.marqueeNormalizedRect != nil && ocr.selectedBlockIndices == [0, 1])
        input.mouseUp(with: mouseEvent(.leftMouseUp, at: end))
        precondition(ocr.marqueeNormalizedRect == nil && ocr.boxedText == "Hello 世界")
        precondition(!panel.isVisible)
        print("PASS screenshot OCR panel switching, geometry, marquee, selectable text and copy priority")
    }

    private static func checkBeautifyControls() async throws {
        precondition(ScreenshotEditorPanelMode.beautify.inspectorRadius == DSRadius.popover && DSRadius.popover == 14)
        precondition(ScreenshotEditorPanelMode.ocr.inspectorRadius == DSRadius.window)
        let rect = CGRect(x: 0, y: 0, width: 312, height: 760)
        let context = CGContext(data: nil, width: 240, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let source = ScreenshotArtwork(image: context.makeImage()!, viewport: CGRect(x: 0, y: 0, width: 240, height: 120),
                                       document: .init())
        let saved = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = saved }
        for enabled in [false, true] {
            SurfaceCompatibility.state.liquidGlassEnabled = enabled
            for scheme in [ColorScheme.light, .dark] {
                let panel = HiddenPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: true)
                panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let beauty = ScreenshotBeautifySession(source: source, initialPanel: .beautify)
                let canvas = ScreenshotAnnotationCanvasView(artwork: source, inOverlay: false)
                let probe = DSActionProbe()
                let host = NSHostingView(rootView: ScreenshotBeautifyInspector(beauty: beauty, canvas: canvas)
                    .frame(width: rect.width, height: rect.height)
                    .screenshotInspectorSurface(.beautify)
                    .environment(\.colorScheme, scheme).environment(\.dsActionProbe, probe))
                panel.contentView = host
                for _ in 0..<20 {
                    host.layoutSubtreeIfNeeded()
                    if probe.frames["9:16"] != nil && probe.frames[ScreenshotBeautifyPosition.bottomRight.title] != nil { break }
                    try await Task.sleep(for: .milliseconds(15))
                }
                let names = ScreenshotCanvasAspectRatio.allCases.map { $0 == .auto ? L10n.text("自动") : $0.rawValue }
                let frames = names.compactMap { probe.frames[$0] }
                precondition(frames.count == names.count && frames.allSatisfy { $0.height == 28 })
                precondition(abs(frames.first!.minX - 16) <= 0.5 && abs(frames.last!.maxX - rect.width + 16) <= 0.5)
                let positions = ScreenshotBeautifyPosition.allCases
                let cells = positions.compactMap { probe.frames[$0.title] }
                precondition(cells.count == 9)
                // DSPositionGrid fills the inspector below its standalone label.
                let width = (rect.width - 2 * DSSpacing.lg - 2 * DSSpacing.sm) / 3
                for (index, cell) in cells.enumerated() {
                    precondition(cell.size == CGSize(width: width, height: DSSizing.formInputHeight), "Grid cell \(cell)")
                    precondition(cell.minX == DSSpacing.lg + CGFloat(index % 3) * (width + DSSpacing.sm))
                    precondition(cell.minY == cells[0].minY + CGFloat(index / 3) * (cell.height + DSSpacing.sm))
                }
                // Sample the tile clear of its text or position glyph, compositing translucent
                // pixels over a representative desktop when native glass is unavailable offscreen.
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                func brightness(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                    let pixel = bitmap.colorAt(x: Int(x * CGFloat(bitmap.pixelsWide) / rect.width),
                                               y: Int(y * CGFloat(bitmap.pixelsHigh) / rect.height))!.usingColorSpace(.sRGB)!
                    let backdrop: CGFloat = scheme == .dark ? 0.15 : 0.71
                    let luma = 0.2126 * pixel.redComponent + 0.7152 * pixel.greenComponent + 0.0722 * pixel.blueComponent
                    return luma * pixel.alphaComponent + backdrop * (1 - pixel.alphaComponent)
                }
                let group = probe.frames[L10n.text("渐变")]!
                let other = probe.frames[L10n.text("壁纸")]!
                for (selected, idle) in [(group, other), (frames[0], frames[1]), (cells[4], cells[3])] {
                    let tile = brightness(selected.minX + 6, selected.minY + 5)
                    let track = brightness(idle.minX + 6, idle.minY + 5)
                    let background = brightness(8, selected.minY + 5)
                    let brighter = selected != cells[4] || scheme == .dark
                    precondition((brighter ? tile > track : tile < track) && abs(tile - track) < 0.18 && abs(tile - background) < 0.17,
                                 "Selection contrast: \(scheme), glass \(enabled), tile \(tile), track \(track), panel \(background)")
                    precondition(abs(track - background) < 0.09)
                    if selected == cells[4] {
                        let glyph = (-9...9).map { brightness(selected.midX + CGFloat($0), selected.midY) }
                        precondition(glyph.contains { abs($0 - tile) > 0.4 })
                    }
                }
                for position in positions {
                    probe.actions[position.title]?()
                    precondition(beauty.settings.position == position)
                }
                for ratio in ScreenshotCanvasAspectRatio.allCases {
                    probe.actions[ratio == .auto ? L10n.text("自动") : ratio.rawValue]?()
                    precondition(beauty.settings.aspectRatio == ratio)
                }
                precondition(!panel.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0)
                beauty.close()
            }
        }
        print("PASS beautify 14 pt corners, 16 pt insets, segment and 3×3 contrast in both appearances with glass on/off")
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
        func check(_ settings: ScreenshotBeautifySettings, scale: CGFloat) {
            let layout = ScreenshotBeautifyLayout(image: image, settings: settings)
            let renderer = ImageRenderer(content: BeautifyPreview(layout: layout, scale: scale, settings: settings, source: image) {
                Color(cgColor: blue.cgColor)
            })
            renderer.scale = 2
            let preview = renderer.cgImage!
            // Pure red backdrop, blue content and black shadows cannot contribute green.
            // Read the entire image, including antialiased pixels at fractional Retina offsets.
            let rgba = CGContext(data: nil, width: preview.width, height: preview.height,
                                 bitsPerComponent: 8, bytesPerRow: preview.width * 4,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            rgba.draw(preview, in: CGRect(x: 0, y: 0, width: preview.width, height: preview.height))
            let bytes = rgba.data!.assumingMemoryBound(to: UInt8.self)
            let leaks = (0..<(preview.width * preview.height)).count { bytes[$0 * 4 + 1] > 2 }
            precondition(leaks == 0, "Found \(leaks) white edge pixels at \(settings), \(scale)")
            guard scale == 0.5 else { return }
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
                let pixel = ScreenshotImageEncoder.samplePixel(in: preview, x: px, y: py)!
                let exported = ScreenshotImageEncoder.samplePixel(in: export, x: px, y: py)!
                // Odd padding can antialias the outermost pixel. One pixel inward the content
                // coverage must match export exactly, even when the two shadow kernels differ.
                let ix = px == x ? x + 1 : right - 1
                let iy = py == y ? y + 1 : bottom - 1
                let inside = ScreenshotImageEncoder.samplePixel(in: preview, x: ix, y: iy)!
                let reference = ScreenshotImageEncoder.samplePixel(in: export, x: ix, y: iy)!
                let matches = exported.blue == 255 ? pixel.blue > 200 && pixel.red < 55 : pixel.blue == 0 && pixel.red > 0
                precondition(matches && inside.blue == reference.blue && (settings.shadowIntensity > 0 || pixel == exported),
                             "Mismatched preview corner at \(settings.position), \(px), \(py)")
            }
            if settings.shadowIntensity > 0, bottom + 2 < preview.height {
                let shadow = ScreenshotImageEncoder.samplePixel(in: preview, x: midX, y: bottom + 2)!
                precondition(shadow.red > 0 && shadow.red < 255 && shadow.blue == 0)
            }
        }
        for position in ScreenshotBeautifyPosition.allCases {
            for (padding, radius, shadow) in [(0.0, 0.0, 0.0), (24, 16, 0), (17, 36, 0.55), (53, 48, 1)] {
                let settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .solid(red), padding: padding,
                    cornerRadius: radius, shadowIntensity: shadow, aspectRatio: .ratio1x1, position: position)
                check(settings, scale: 0.5)
                check(settings, scale: 0.637)
            }
        }
        print("PASS screenshot beautify preview placement and exported corners at all nine positions, 72 renders, zero white leaks")
    }

    private static func checkTransparentWindow() {
        let frame = CGRect(x: -204.5, y: 200.5, width: 80.5, height: 50)
        let display = ScreenshotCaptureEngine.displayConfiguration(frame: frame, scale: 2, includeCursor: true)
        precondition(display.width == 161 && display.height == 100 && display.showsCursor)
        precondition(!display.ignoreShadowsDisplay && !display.ignoreShadowsSingleWindow && !display.capturesShadowsOnly)
        let shadowless = ScreenshotCaptureEngine.windowConfiguration(frame: frame, scale: 2,
                                                                     includeShadow: false, includeCursor: false)
        precondition(shadowless.width == 161 && shadowless.height == 100)
        precondition(shadowless.scalesToFit)
        precondition(!shadowless.shouldBeOpaque && shadowless.backgroundColor.alpha == 0)
        precondition(shadowless.ignoreShadowsSingleWindow)

        let shadowed = ScreenshotCaptureEngine.windowConfiguration(frame: frame, scale: 2,
                                                                   includeShadow: true, includeCursor: false)
        let expectedPad = Int((ScreenshotCaptureEngine.shadowCanvasPaddingPoints * 2).rounded())
        precondition(shadowed.width == 161 + expectedPad && shadowed.height == 100 + expectedPad)
        precondition(!shadowed.scalesToFit)
        precondition(!shadowed.shouldBeOpaque && shadowed.backgroundColor.alpha == 0)
        precondition(!shadowed.ignoreShadowsSingleWindow)
        let context = CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 160, height: 100),
                               cornerWidth: 40, cornerHeight: 40, transform: nil))
        context.fillPath()
        let window = context.makeImage()!
        let red = ScreenshotRGBColor(hex: 0xff0000)
        let settings = ScreenshotBeautifySettings(isEnabled: true, backdrop: .solid(red), padding: 20,
                                                 cornerRadius: 6, shadowIntensity: 1, shadowBlur: 0)
        let layout = ScreenshotBeautifyLayout(image: window, settings: settings)
        let renderer = ImageRenderer(content: BeautifyPreview(layout: layout, scale: 1, settings: settings, source: window) {
            Image(decorative: window, scale: 1)
        })
        let preview = renderer.cgImage!
        // A rectangular caster would darken the pixels immediately below the transparent corner.
        for y in [24, 115, 120] {
            precondition(ScreenshotImageEncoder.samplePixel(in: preview, x: 24, y: y) == red)
        }

        // Preview tray thumbnail view must preserve transparent margins instead of filling opaque charcoal.
        let nsWindowImage = NSImage(cgImage: window, size: NSSize(width: 160, height: 100))
        let item = ScreenshotPreviewItem(cgImage: window, artwork: nil, thumbnail: nsWindowImage,
                                         scaleFactor: 1, format: .png, fileURL: nil, label: nil,
                                         pixelWidth: window.width, pixelHeight: window.height, isSavedToDestination: false)
        let previewSurface = DraggableScreenshotNSView(item: item)
        previewSurface.frame = CGRect(x: 0, y: 0, width: 160, height: 100)
        precondition(!previewSurface.isOpaque)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 160, pixelsHigh: 100,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        previewSurface.cacheDisplay(in: previewSurface.bounds, to: rep)
        let cornerColor = rep.colorAt(x: 2, y: 2)!
        precondition(cornerColor.alphaComponent < 0.01,
                     "DraggableScreenshotNSView must not paint an opaque dark fill under transparent edges")
        let centerColor = rep.colorAt(x: 80, y: 50)!
        precondition(centerColor.alphaComponent > 0.99,
                     "DraggableScreenshotNSView must still draw the opaque screenshot body")
        print("PASS transparent single-window configuration, clipped preview shadow, and transparent preview tray")
    }

    private static func checkFloatingSurfaceLegacyFallback() {
        let savedLiquidGlass = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = savedLiquidGlass }

        let opaqueAccessibility = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        func assertLegacyBackdrop(_ panel: SurfacePanel, expectedRadius: CGFloat, circular: Bool, label: String) {
            guard let legacy = panel.contentView as? LegacySurfaceContainerView else {
                preconditionFailure("\(label): expected LegacySurfaceContainerView when Liquid Glass is OFF")
            }
            legacy.layoutSubtreeIfNeeded()
            precondition(legacy.layer?.cornerRadius == expectedRadius && legacy.layer?.masksToBounds == true,
                         "\(label): unexpected legacy corner radius \(String(describing: legacy.layer?.cornerRadius))")
            let expectedCurve: CALayerCornerCurve = circular ? .circular : .continuous
            precondition(legacy.layer?.cornerCurve == expectedCurve,
                         "\(label): unexpected legacy cornerCurve")
            precondition(legacy.effectView.blendingMode == .behindWindow && legacy.effectView.state == .active,
                         "\(label): LegacySurfaceContainerView must configure behind-window NSVisualEffectView")
            precondition(legacy.effectView.isHidden == opaqueAccessibility,
                         "\(label): effectView visibility must follow accessibility opacity")
            precondition(legacy.washView.layer?.backgroundColor != nil,
                         "\(label): LegacySurfaceContainerView must paint a non-nil wash/solid backing color")
            precondition(legacy.extraOverlaySubviews.isEmpty,
                         "\(label): extraOverlaySubviews must exclude effectView, washView, and hostedContent")
        }

        func assertNativeGlass(_ panel: SurfacePanel, expectedRadius: CGFloat, circular: Bool, label: String) {
            guard #available(macOS 26, *) else { preconditionFailure("Native glass requires macOS 26") }
            guard let glass = panel.contentView as? GlassSurfaceView else {
                preconditionFailure("\(label): expected GlassSurfaceView when Liquid Glass is ON")
            }
            precondition(glass.cornerRadius == expectedRadius,
                         "\(label): unexpected glass cornerRadius \(glass.cornerRadius)")
            let expectedCurve: CALayerCornerCurve = circular ? .circular : .continuous
            precondition(glass.layer?.cornerCurve == expectedCurve,
                         "\(label): unexpected glass cornerCurve")
        }

        SurfaceCompatibility.state.liquidGlassEnabled = false

        let toolbar = ScreenshotBarMetrics.toolbar
        let inspector = ScreenshotBarMetrics.inspector
        for metrics in [toolbar, inspector, .hoverBar] {
            precondition(metrics.radius - metrics.inset == metrics.buttonRadius)
        }
        let session = ScreenshotAnnotationSession(document: .init())
        session.activate(.rectangle)
        func barPanel<V: View>(_ view: V, metrics: ScreenshotBarMetrics, label: String) -> SurfacePanel {
            let content = view.windowSurfaceBackground(in: metrics.shape, scope: .control)
            let probe = NSHostingView(rootView: content)
            probe.layoutSubtreeIfNeeded()
            let size = probe.fittingSize
            precondition(size.height == metrics.height, "\(label) unexpected size \(size)")
            let panel = SurfacePanel()
            panel.setSurface(content, size: size, cornerRadius: metrics.radius, glass: true, scope: .control)
            if WindowSurface.usesNativeGlass(for: .control) {
                assertNativeGlass(panel, expectedRadius: metrics.radius, circular: false, label: label)
            } else {
                assertLegacyBackdrop(panel, expectedRadius: metrics.radius, circular: false, label: label)
            }
            return panel
        }
        let toolbarPanel = barPanel(ScreenshotAnnotationToolbar(
            session: session, onScroll: {}, onBeautify: {}, onOCR: {}, onPin: {},
            onAskAI: {}, onSave: {}, onCancel: {}, onCopy: {}
        ), metrics: toolbar, label: "ScreenshotToolbar")
        let inspectorPanel = barPanel(ScreenshotAnnotationInspector(session: session),
                                      metrics: inspector, label: "ScreenshotInspector")
        let state = ScreenshotScrollState()
        let scroll = ScreenshotScrollToolbarView(captureOnly: false, state: state, onToggleAutoScroll: {},
            onReset: {}, onEdit: {}, onPin: {}, onSave: {}, onCancel: {}, onFinish: {})
        let scrollPanel = barPanel(scroll, metrics: toolbar, label: "ScrollToolbar")
        state.pixelWidth = 3840
        state.pixelHeight = 32000
        for phase in ScreenshotScrollState.Phase.allCases {
            state.phase = phase
            let size = NSHostingView(rootView: scroll).fittingSize
            precondition(size.height == toolbar.height && size.width <= scrollPanel.frame.width)
        }
        let preview = ScreenshotScrollPreviewView(state: state)
            .windowSurfaceBackground(in: DSRadius.shape(DSRadius.popover))
        let previewPanel = SurfacePanel()
        previewPanel.setSurface(preview, size: CGSize(width: 184, height: 240), cornerRadius: DSRadius.popover, glass: true)
        assertLegacyBackdrop(previewPanel, expectedRadius: DSRadius.popover, circular: false, label: "ScrollPreview")

        // 3. Screenshot instant tooltip (rounded SurfacePanel)
        let tooltipPanel = ScreenshotTooltipPresenter.shared.presentSurfaceForTesting(text: "矩形", shortcut: "R")
        assertLegacyBackdrop(tooltipPanel, expectedRadius: TooltipBubble.cornerRadiusWithShortcut, circular: false, label: "ScreenshotTooltip")

        // 4. Structural guarantee: even a bare SurfacePanel view without .windowSurfaceBackground
        // still gets LegacySurfaceContainerView's frosted blur + wash when Liquid Glass is OFF.
        let barePanel = SurfacePanel()
        barePanel.setSurface(Text(verbatim: "Bare").padding(8), size: CGSize(width: 80, height: 32), cornerRadius: 12, glass: true)
        assertLegacyBackdrop(barePanel, expectedRadius: 12, circular: false, label: "BareGlassSurfacePanel")

        let surfaces: [(SurfacePanel, CGFloat, String, GlassScope)] = [
            (toolbarPanel, toolbar.radius, "ScreenshotToolbar", .control),
            (inspectorPanel, inspector.radius, "ScreenshotInspector", .control),
            (scrollPanel, toolbar.radius, "ScrollToolbar", .control),
            (previewPanel, DSRadius.popover, "ScrollPreview", .window),
            (tooltipPanel, TooltipBubble.cornerRadiusWithShortcut, "ScreenshotTooltip", .window),
            (barePanel, CGFloat(12), "BareGlassSurfacePanel", .window),
        ]
        for enabled in [true, false] {
            SurfaceCompatibility.state.liquidGlassEnabled = enabled
            for (panel, radius, label, scope) in surfaces {
                WindowSurface.reconcile(panel)
                if WindowSurface.usesNativeGlass(for: scope) {
                    assertNativeGlass(panel, expectedRadius: radius, circular: false, label: label)
                } else {
                    assertLegacyBackdrop(panel, expectedRadius: radius, circular: false, label: label)
                }
                precondition(!panel.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0)
            }
        }
        print("PASS screenshot panels follow the backdrop preference and toolbars follow system capability")
    }

    private static func checkToolbarActions() async throws {
        let metrics = ScreenshotBarMetrics.toolbar
        precondition(metrics.icon == 18 && metrics.button == 32 && metrics.height == 44)
        for showScroll in [true, false] {
            let probe = DSActionProbe()
            let session = ScreenshotAnnotationSession(document: .init())
            var invoked: [String] = []
            let scroll: (() -> Void)? = showScroll ? { invoked.append("scroll") } : nil
            let toolbar = ScreenshotAnnotationToolbar(
                session: session, onScroll: scroll, onBeautify: {}, onOCR: {},
                onPin: { invoked.append("pin") }, onAskAI: {}, onSave: {}, onCancel: {}, onCopy: {}
            )
            let host = NSHostingView(rootView: toolbar.fixedSize().background(DSColor.Background.canvas)
                .environment(\.dsActionProbe, probe))
            let panel = HiddenPanel(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.contentView = host
            let pinTitle = L10n.text("贴图置顶")
            let scrollTitle = L10n.text("滚动截长图")
            let titles = [L10n.text("美化"), L10n.text("提取文字"), pinTitle]
                + (showScroll ? [scrollTitle] : []) + [L10n.text("问 Asky")]
            for _ in 0..<20 {
                host.layoutSubtreeIfNeeded()
                if titles.allSatisfy({ probe.frames[$0] != nil }) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            // Some unordered panels omit SwiftUI accessibility children. Always check the
            // actual button frames and actions keyed by their accessibility labels as well.
            func actionLabels(_ element: NSAccessibilityProtocol) -> [String] {
                if element.accessibilityRole() == .button {
                    return [element.accessibilityLabel() ?? element.accessibilityTitle()].compactMap { $0 }
                }
                let children = element.accessibilityChildren() ?? []
                return children.compactMap { $0 as? NSAccessibilityProtocol }.flatMap { actionLabels($0) }
            }
            let labels = actionLabels(host)
            if !labels.isEmpty {
                precondition(labels.filter { titles.contains($0) || $0 == scrollTitle } == titles,
                             "Unexpected accessible toolbar order: \(labels)")
            }
            let frames = titles.compactMap { probe.frames[$0] }
            precondition(host.bounds.height == 44 && frames.count == titles.count)
            precondition(frames.allSatisfy { $0.size == CGSize(width: 32, height: 32) && $0.midY == 22 })
            for (left, right) in zip(frames, frames.dropFirst()) {
                precondition(right.minX - left.maxX == 2, "Toolbar order or spacing changed")
            }
            precondition((probe.frames[scrollTitle] != nil) == showScroll)
            probe.actions[pinTitle]?()
            probe.actions[scrollTitle]?()
            precondition(invoked == (showScroll ? ["pin", "scroll"] : ["pin"]))
            precondition(!panel.isVisible && !NSApp.isActive && Keychain.systemOperationCount == 0)
        }
        print("PASS screenshot toolbar 18 pt icons, 44 pt bar, 2 pt spacing and Pin/Scroll action order")
    }

    private static func checkToolbarCursor() {
        let bar = CGRect(x: -1100, y: 300, width: 800, height: ScreenshotBarMetrics.toolbar.height)
        func usesArrow(_ x: CGFloat, _ y: CGFloat, inspector: CGRect? = nil) -> Bool {
            ScreenshotSelectionOverlaySession.toolbarContains(CGPoint(x: x, y: y), toolbar: bar, inspector: inspector)
        }
        // Sweep across buttons, separators and both edges on a secondary display.
        for x in stride(from: bar.minX, through: bar.maxX, by: 0.5) {
            for y in [bar.minY, bar.midY, bar.maxY] {
                precondition(usesArrow(x, y))
            }
        }
        precondition(!usesArrow(bar.maxX + 0.5, bar.midY))
        for y in [bar.minY - 36 - 6, bar.maxY + 6] {
            let inspector = CGRect(x: bar.minX + 10, y: y, width: 260, height: 36)
            for row in stride(from: min(bar.midY, inspector.midY), through: max(bar.midY, inspector.midY), by: 0.5) {
                precondition(usesArrow(inspector.midX, row, inspector: inspector))
            }
            let gapY = y < bar.minY ? bar.minY - 3 : bar.maxY + 3
            precondition(!usesArrow(inspector.minX - 0.5, gapY, inspector: inspector))
            precondition(!usesArrow(inspector.maxX + 0.5, gapY, inspector: inspector))
            precondition(!usesArrow(inspector.midX, gapY))
            precondition(!usesArrow(inspector.midX, inspector.midY))
        }
    }

    private static func checkInspectorHeight() {
        let session = ScreenshotAnnotationSession(document: .init())
        func check() {
            let inspector = ScreenshotAnnotationInspector(session: session)
            let overlay = NSHostingView(rootView: inspector)
            let editor = NSHostingView(rootView: inspector
                .nativeGlassBackground(in: ScreenshotBarMetrics.inspector.shape)
                .opacity(session.showsInspector ? 1 : 0))
            precondition(overlay.fittingSize.height == 36 && editor.fittingSize.height == 36,
                         "Unexpected inspector height for \(String(describing: session.tool))")
        }
        for tool in ScreenshotAnnotationTool.allCases {
            session.activate(tool)
            check()
            if tool == .roundedRectangle {
                // SwiftUI does not expose button accessibility children in an unordered panel.
                // Compare the rendered selection for each preset with a non-preset radius.
                func pixels(_ radius: CGFloat, _ scheme: ColorScheme) -> [UInt8] {
                    session.modify { $0.cornerRadius = radius }
                    let inspector = ScreenshotAnnotationInspector(session: session)
                    let host = NSHostingView(rootView: inspector.fixedSize().background(DSColor.Background.canvas)
                        .environment(\.colorScheme, scheme))
                    let panel = HiddenPanel(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
                    panel.contentView = host
                    host.layoutSubtreeIfNeeded()
                    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: rep)
                    precondition(!panel.isVisible && host.bounds.height == 36)
                    let width = Int(host.bounds.width)
                    let context = CGContext(data: nil, width: width, height: 36,
                                            bitsPerComponent: 8, bytesPerRow: width * 4,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    context.draw(rep.cgImage!, in: host.bounds)
                    let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
                    return (0..<(width * 36)).map { bytes[$0 * 4] }
                }
                for scheme in [ColorScheme.light, .dark] {
                    let baseline = pixels(11, scheme)
                    let width = baseline.count / 36
                    for (index, radius) in [0, 8, 14, 24, 36].enumerated() {
                        let selected = pixels(CGFloat(radius), scheme)
                        let center = width - 6 - 12 - (4 - index) * 26
                        // Independent captures can differ by one sRGB level on antialiased edges.
                        let changed = baseline.indices.filter { abs(Int(baseline[$0]) - Int(selected[$0])) > 1 }
                        precondition(changed.count > 100 && changed.allSatisfy { abs($0 % width - center) <= 13 },
                                     "Expected only the radius \(radius) button to highlight in \(scheme)")
                        check()
                    }
                }
                print("PASS screenshot corner radius inspector presets and 36 pt height")
            }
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
        let selectedText = render(text)
        precondition(hasOutline(selectedText, around: text.bounds), "Text still needs a selection outline")
        for point in text.handles { precondition(pixel(selectedText, at: point).red == 255) }
        let rounded = ScreenshotAnnotation(tool: .roundedRectangle, start: start, end: end)
        let radiusHandle = rounded.cornerRadiusHandle(minInset: 14)!
        let roundedImage = render(rounded)
        precondition(pixel(roundedImage, at: radiusHandle).blue > 200)
        precondition(canvas.hitTest(radiusHandle) === canvas)
        let radiusTarget = CGPoint(x: start.x + 30, y: end.y - 30)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: radiusHandle))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: radiusTarget))
        precondition(canvas.session.document.selected == rounded)
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: radiusTarget))
        precondition(canvas.session.document.selected?.style.cornerRadius == 30)
        precondition(canvas.session.document.selected?.bounds == rounded.bounds)
        canvas.session.undo()
        precondition(canvas.session.document.selected == rounded)
        canvas.session.activate(.roundedRectangle)
        precondition(canvas.session.style.cornerRadius == 30)
        canvas.session.activate(nil)

        for tool in ScreenshotAnnotationTool.allCases where tool != .text && tool != .stepNumber {
            let item = ScreenshotAnnotation(tool: tool, start: start, end: end)
            canvas.session.document = .init()
            canvas.session.document.put(item)
            let index = tool == .roundedRectangle ? 2 : item.handles.firstIndex(of: end)!
            let handle = item.handles[index]
            if tool == .roundedRectangle {
                precondition(abs(hypot(end.x - 14 - handle.x, end.y - 14 - handle.y) - 14) < 0.0001)
            }
            let target = CGPoint(x: end.x + 12, y: end.y + 8)
            precondition(canvas.hitTest(handle) === canvas)
            canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: handle))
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
            guard canvas.isEditingText, let editor = canvas.subviews.compactMap({ $0 as? NSTextView }).first,
                  panel.firstResponder === editor else {
                preconditionFailure("Click must leave the text editor ready for input")
            }
            precondition(!editor.drawsBackground && !editor.isHorizontallyResizable && editor.isVerticallyResizable)
            precondition(editor.textContainer?.widthTracksTextView == true && editor.textContainer?.lineFragmentPadding == 0)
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

        let scale = canvas.bounds.width / viewport.width
        func key(_ code: UInt16, shift: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [],
                                        timestamp: 0, windowNumber: 0, context: nil, characters: "\r",
                                        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code)!
            activeEditor().keyDown(with: event)
        }
        func drag(_ from: CGPoint, _ to: CGPoint) {
            let start = canvas.convert(from, to: nil)
            let end = canvas.convert(to, to: nil)
            canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: start))
            canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end))
            precondition(!canvas.isEditingText)
            canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: end))
        }

        session.activate(.text)
        let anchor = CGPoint(x: canvas.bounds.width - 6, y: canvas.bounds.height - 34)
        drag(anchor, CGPoint(x: anchor.x + 1, y: anchor.y - 3))
        let editor = activeEditor()
        let initial = editor.frame
        precondition(initial.width < 80 && initial.minX == canvas.bounds.width - 120)
        let longText = "这是一段超过默认宽度的文本 ABC 123 456789"
        editor.setMarkedText(longText, selectedRange: NSRange(location: longText.utf16.count, length: 0),
                             replacementRange: selection)
        precondition(editor.hasMarkedText() && editor.string == longText)
        precondition(editor.frame.height > initial.height && editor.frame.width == 120)
        precondition(editor.frame.maxX == canvas.bounds.maxX && editor.frame.maxY == initial.maxY)
        editor.insertText(longText, replacementRange: editor.markedRange())
        precondition(!editor.hasMarkedText() && editor.frame.width == 120)
        editor.selectAll(nil)
        editor.insertText("短", replacementRange: selection)
        precondition(editor.frame.width < 80 && editor.frame.minX == initial.minX)
        editor.selectAll(nil)
        editor.insertText(longText, replacementRange: selection)
        key(36)
        let pointText = session.document.selected!
        precondition(!canvas.isEditingText && pointText.text == longText && pointText.start == pointText.end)
        precondition(pointText.textMaxWidth == 120 / scale && pointText.bounds.width == 120 / scale)
        precondition(viewport.contains(pointText.bounds))
        click(anchor, count: 2)
        precondition(activeEditor().selectedRange() == NSRange(location: 0, length: longText.utf16.count))
        precondition(activeEditor().frame.width == 120)
        activeEditor().insertText("discard this edit", replacementRange: activeEditor().selectedRange())
        activeEditor().cancelOperation(nil)
        precondition(!canvas.isEditingText && session.document.selected == pointText)

        session.document = .init()
        session.changed()
        let topLeft = CGPoint(x: 36 * scale, y: 260 * scale)
        let bottomRight = CGPoint(x: 146 * scale, y: 222 * scale)
        drag(bottomRight, topLeft)
        let box = activeEditor()
        let region = box.frame
        precondition(region.width == 110 * scale && region.height == 38 * scale && region.maxY == topLeft.y)
        box.insertText("Hello Hello Hello", replacementRange: selection)
        let wrapped = box.frame
        precondition(wrapped.width == region.width && wrapped.height > region.height && wrapped.maxY == region.maxY)
        key(36, shift: true)
        precondition(canvas.isEditingText && box.string == "Hello Hello Hello\n")
        precondition(box.frame.height > wrapped.height && box.frame.maxY == wrapped.maxY)
        key(76, shift: true)
        box.insertText("Asky", replacementRange: selection)
        key(76)
        let committed = session.document.selected!
        precondition(!canvas.isEditingText && committed.text == "Hello Hello Hello\n\nAsky")
        precondition(committed.start == CGPoint(x: 136, y: 360) && committed.end == CGPoint(x: 246, y: 322))
        precondition(committed.bounds.width == 110 && committed.bounds.height > 38)
        precondition(canvas.output() != nil && session.document.annotations.count == 1)
        let middle = CGPoint(x: region.midX, y: region.midY)
        click(middle, count: 2)
        let reopened = activeEditor()
        precondition(reopened.frame.width == region.width && reopened.string == committed.text)
        precondition(reopened.selectedRange() == NSRange(location: 0, length: committed.text.utf16.count))
        key(53)
        precondition(!canvas.isEditingText && session.document.selected == committed)
        let corner = committed.handles[1]
        let local = CGPoint(x: (corner.x - viewport.minX) * scale, y: (corner.y - viewport.minY) * scale)
        drag(local, CGPoint(x: local.x + 100 * scale, y: local.y - 8 * scale))
        let resized = session.document.selected!
        precondition(resized.bounds.width == 210 && resized.bounds.maxY == committed.bounds.maxY)
        precondition(resized.text == committed.text && resized.id == committed.id)
        session.undo()
        precondition(session.document.selected == committed)
        click(middle, count: 2)
        activeEditor().insertText("  \n\n ", replacementRange: selection)
        key(36)
        precondition(session.document.annotations.isEmpty && !canvas.isEditingText)
        if !inOverlay {
            canvas.setFrameSize(NSSize(width: 194.75, height: 146.0625))
            let layer = canvas.layer?.sublayers?.first { ($0.contents as? NSObject) === artwork.image }
            precondition(layer?.isHidden == false && layer?.frame == canvas.bounds && layer?.contentsGravity == .resize)
            precondition(canvas.layerContentsRedrawPolicy == .onSetNeedsDisplay)
            precondition(canvas.layerContentsPlacement == .scaleAxesIndependently)
            precondition(canvas.output() === artwork.image)
        }
        precondition(!panel.isVisible)
        print("PASS screenshot text drag, wrapping, Shift+Return/Enter, IME, re-editing and resize at scale \(scale)")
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
        let session = ScreenshotBeautifySession(source: original, initialPanel: .none,
                                                defaultBeautifySettings: style) { changes.append($0) }
        precondition(session.settings == style && !session.settings.isActive)
        session.setPanel(.beautify)
        precondition(changes.isEmpty && session.settings.isActive && session.isActive)
        @MainActor final class ChromeProbe { var changed = false }
        let chrome = ChromeProbe()
        withObservationTracking {
            _ = session.isActive
            _ = session.backdrop
        } onChange: {
            MainActor.assumeIsolated { chrome.changed = true }
        }
        session.settings.padding = 95
        session.settings.cornerRadius = 4
        session.settings.shadowIntensity = 0.2
        session.settings.shadowBlur = 24
        session.settings.aspectRatio = .ratio16x9
        session.settings.position = .topRight
        session.settings.wallpaperBlur = 13
        precondition(!chrome.changed, "Slider values must not invalidate toolbar or swatches")
        session.settings.backdrop = .artisticWallpaper(.roseQuartz)
        precondition(chrome.changed && session.backdrop == .artisticWallpaper(.roseQuartz))
        precondition(changes.isEmpty)
        session.flushPreferences()
        precondition(changes == [session.settings.preferredStyle])
        var prefs = SettingsPreferences()
        prefs.screenshotBeautifySettings = session.settings
        let saved = try JSONDecoder().decode(SettingsPreferences.self, from: JSONEncoder().encode(prefs))
        precondition(saved.screenshotBeautifySettings == changes.last)
        let next = ScreenshotBeautifySession(source: original, initialPanel: .beautify,
                                             defaultBeautifySettings: saved.screenshotBeautifySettings)
        precondition(next.settings == session.settings)
        let ocrFirst = ScreenshotBeautifySession(source: original, initialPanel: .ocr,
                                                 defaultBeautifySettings: saved.screenshotBeautifySettings) { changes.append($0) }
        precondition(ocrFirst.panelMode == .ocr && !ocrFirst.settings.isActive && ocrFirst.settings == saved.screenshotBeautifySettings)
        ocrFirst.setPanel(.beautify)
        precondition(ocrFirst.panelMode == .beautify && ocrFirst.settings == session.settings && changes.count == 1)
        let pin = original.forEditor(.beautify, settings: style)
        let edit = ScreenshotBeautifySession(source: pin, initialPanel: .beautify,
                                             defaultBeautifySettings: saved.screenshotBeautifySettings) { changes.append($0) }
        precondition(edit.settings == pin.beautify && changes.count == 1)
        edit.reset()
        precondition(edit.settings.isEnabled && changes.last == ScreenshotBeautifySettings())
        for missing in [ScreenshotBackdropStyle.customImage(id: UUID().uuidString),
                        .systemWallpaper(path: "/System/Library/Desktop Pictures/missing-\(UUID()).heic")] {
            var old = pin
            old.beautify.backdrop = missing
            let restored = ScreenshotBeautifySession(source: old, initialPanel: .beautify) { changes.append($0) }
            precondition(restored.settings.backdrop == .gradient(.aurora) && changes.count == 2)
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

    private static func checkWallpaperPreview() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "desktop.png")
        func write(_ width: Int) throws -> CGImage {
            let context = CGContext(data: nil, width: width, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.fill(CGRect(x: 0, y: 0, width: width, height: 120))
            let image = context.makeImage()!
            try ScreenshotImageEncoder.encode(image, format: .png).write(to: file, options: .atomic)
            return image
        }
        let base = try write(3200)
        var lookups = 0
        let store = ScreenshotBackdropStore(root: folder) { _ in
            lookups += 1
            return file
        }
        let desktop = ScreenshotBackdropStyle.desktopWallpaper(blurred: false)
        let blurred = ScreenshotBackdropStyle.desktopWallpaper(blurred: true)
        let preview = await store.image(for: desktop, screen: nil, preview: true)
        let full = await store.image(for: desktop, screen: nil)
        precondition(preview?.width == 2560 && full?.width == 3200)
        precondition(store.cachedImage(for: blurred, screen: nil, preview: true) === preview)
        precondition(store.cachedImage(for: blurred, screen: nil, preview: false) === full)
        let source = ScreenshotArtwork(image: base, viewport: CGRect(x: 0, y: 0, width: 1600, height: 60),
                                       document: .init(), beautify: .init(isEnabled: true, backdrop: desktop))
        let beauty = ScreenshotBeautifySession(source: source, initialPanel: .beautify, store: store)
        precondition(beauty.wallpaper === preview && beauty.wallpaperLoad == nil)
        let plain = source.forEditor(.ocr, settings: source.selectionSettings)
        let ocr = ScreenshotBeautifySession(source: plain, initialPanel: .ocr,
                                            defaultBeautifySettings: plain.beautify, store: store)
        precondition(!ocr.settings.isActive && ocr.wallpaper === preview)
        ocr.setPanel(.beautify)
        precondition(ocr.settings.isActive && ocr.wallpaper === preview)
        let initialLookups = lookups
        for step in 0..<120 {
            beauty.settings.backdrop = step.isMultiple(of: 2) ? blurred : desktop
            beauty.settings.wallpaperBlur = Double(step % 31)
            beauty.settings.padding = Double(step)
            beauty.settings.cornerRadius = Double(step % 49)
            beauty.settings.shadowIntensity = Double(step % 101) / 100
            beauty.settings.shadowBlur = Double(step % 81)
            beauty.settings.position = ScreenshotBeautifyPosition.allCases[step % 9]
            beauty.settings.aspectRatio = step.isMultiple(of: 2) ? .auto : .ratio4x5
            precondition(beauty.wallpaper === preview && !beauty.wallpaperFailed)
        }
        beauty.setPanel(.ocr)
        beauty.setPanel(.beautify)
        precondition(lookups == initialLookups && beauty.wallpaper === preview)
        // Check the rendered backdrop too. A black wallpaper and black shadows cannot
        // contribute any of the default Aurora gradient's blue channel.
        let start = ContinuousClock.now
        beauty.settings.position = .center
        beauty.settings.aspectRatio = .ratio16x9
        for step in 0..<60 {
            beauty.settings.padding = Double(step + 20)
            beauty.settings.wallpaperBlur = Double(step % 31)
            let layout = ScreenshotBeautifyLayout(image: base, settings: beauty.settings)
            let renderer = ImageRenderer(content: BeautifyPreview(layout: layout, scale: 800 / layout.canvas.width,
                settings: beauty.settings, source: base, wallpaper: beauty.wallpaper, wallpaperFailed: beauty.wallpaperFailed) {
                Color.black
            })
            let frame = renderer.cgImage!
            precondition(ScreenshotImageEncoder.samplePixel(in: frame, x: 400, y: 30)!.blue < 3)
        }
        print("PASS 60 offscreen wallpaper frames at 800x450 in \(start.duration(to: .now))")
        beauty.refreshDesktop(screen: nil)
        precondition(beauty.wallpaper === preview && beauty.wallpaperLoad == nil)
        _ = try write(1200)
        beauty.refreshDesktop(screen: nil)
        precondition(beauty.wallpaper === preview && !beauty.wallpaperFailed)
        await beauty.wallpaperLoad?.value
        precondition(beauty.wallpaper?.width == 1200 && beauty.wallpaper !== preview)
        let replacement = beauty.wallpaper
        let custom = ScreenshotBackdropStyle.customImage(id: try await store.importImage(file))
        beauty.settings.backdrop = custom
        precondition(beauty.wallpaper === replacement && !beauty.wallpaperFailed)
        await beauty.wallpaperLoad?.value
        precondition(beauty.wallpaper != nil && beauty.wallpaper === store.cachedImage(for: custom, screen: nil, preview: true))
        beauty.settings.backdrop = .bundledWallpaper(id: "missing")
        beauty.settings.backdrop = desktop
        await Task.yield()
        precondition(beauty.wallpaper === replacement && !beauty.wallpaperFailed)
        beauty.settings.backdrop = .bundledWallpaper(id: "missing")
        precondition(beauty.wallpaper === replacement && !beauty.wallpaperFailed)
        await beauty.wallpaperLoad?.value
        precondition(beauty.wallpaper == nil && beauty.wallpaperFailed)
        print("PASS wallpaper preview and export caching, slider changes, desktop refresh, replacement and failed loads")
    }

    private static func checkEditorScrims(_ source: ScreenshotArtwork) {
        let screens = [
            CGRect(x: 0, y: 0, width: 1440, height: 900),
            CGRect(x: -1600, y: 300, width: 1600, height: 1000),
            CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        ]
        for editor in screens {
            let others = ScreenshotEditorScrimPanel.companionFrames(displays: screens, editor: editor)
            precondition(others.count == 2 && !others.contains(editor))
            precondition(screens.allSatisfy { $0 == editor || others.contains($0) })
            precondition(ScreenshotEditorScrimPanel.companionFrames(displays: [editor], editor: editor).isEmpty)
        }
        func checkPixel(_ view: NSView, at point: CGPoint, expected: CGFloat) {
            let sample = CGRect(origin: point, size: CGSize(width: 1, height: 1))
            let bitmap = view.bitmapImageRepForCachingDisplay(in: sample)!
            view.cacheDisplay(in: sample, to: bitmap)
            let pixel = bitmap.colorAt(x: 0, y: 0)!.usingColorSpace(.sRGB)!
            precondition(abs(pixel.alphaComponent - expected) < 0.005, "Scrim at \(point) expected \(expected), got \(pixel)")
            precondition(expected == 0 || pixel.redComponent + pixel.greenComponent + pixel.blueComponent < 0.01)
        }
        let frame = screens[1]
        for (theme, opacity) in [(NSAppearance.Name.aqua, 0.36), (.darkAqua, 0.52)] {
            let appearance = NSAppearance(named: theme)!
            precondition(DSColor.Overlay.screenshotScrim(in: appearance).alpha == opacity)
            // Instantiate but never order the editor. Its background must extend beyond the
            // safe insets and rounded workspace clip, even while returning to the selection.
            let editor = ScreenshotEditorWindow(image: source.image, artwork: source, initialPanel: .beautify,
                                                returnSource: .selection, onAction: { _, _, _ in }, onClose: { _, _ in })
            editor.appearance = appearance
            let content = editor.contentView!
            content.layoutSubtreeIfNeeded()
            precondition(!editor.isVisible && !editor.isKeyWindow && editor.level == .normal)
            precondition(editor.frame == editor.screen?.frame && content.bounds.size == editor.frame.size)
            checkPixel(content, at: CGPoint(x: 1, y: 1), expected: opacity)
            checkPixel(content, at: CGPoint(x: content.bounds.maxX - 2, y: content.bounds.maxY - 2), expected: opacity)
            editor.close()

            for fromSelection in [true, false] {
                let beauty = ScreenshotBeautifySession(source: source, initialPanel: .beautify,
                                                       retainsSelectionScrim: fromSelection)
                let panel = ScreenshotEditorScrimPanel(frame: frame, beauty: beauty)
                panel.appearance = appearance
                precondition(panel.level == .screenSaver && panel.frame == frame)
                precondition(panel.ignoresMouseEvents && panel.styleMask.contains(.nonactivatingPanel))
                precondition(!panel.canBecomeKey && !panel.canBecomeMain && !panel.hasShadow)
                precondition(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]))
                let view = panel.contentView!
                precondition(!panel.isVisible && view.bounds.size == frame.size)
                for presented in [false, true, false] {
                    beauty.isPresented = presented
                    view.layoutSubtreeIfNeeded()
                    let expected = presented || fromSelection ? opacity : 0
                    for point in [CGPoint(x: 1, y: 1), CGPoint(x: frame.width / 2, y: frame.height / 2),
                                  CGPoint(x: frame.width - 2, y: frame.height - 2)] {
                        checkPixel(view, at: point, expected: expected)
                    }
                }
                beauty.close()
            }
        }
        print("PASS full-display editor scrims, menu bar, 3-screen placement, 36%/52% selection transitions and level")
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
        let entry = overlay.artwork.forEditor(.beautify, settings: .init(), cleanImage: clean)
        checkEditorScrims(entry)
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
        let ocrEntry = overlay.artwork.forEditor(.ocr, settings: kept, cleanImage: clean)
        precondition(ocrEntry.image === clean && ocrEntry.document == editor.session.document)
        precondition(ocrEntry.beautify == kept && !ocrEntry.beautify.isEnabled)
        let reopened = overlay.artwork.forEditor(.beautify, settings: kept, cleanImage: clean)
        precondition(reopened.image === clean)
        precondition(reopened.viewport == viewport && reopened.document == editor.session.document)
        precondition(reopened.beautify == result.beautify)
        overlay.session.undo()
        precondition(overlay.session.document.selected == arrow)
        let invalid = ScreenshotPinPlacement(naturalSize: .zero, initialScreenRect: nil, visibleFrame: secondary)
        precondition(invalid.zoom.isFinite && !invalid.frame.isEmpty && invalid.frame.midX.isFinite)
        let tall = ScreenshotPinPlacement(naturalSize: CGSize(width: 1500, height: 15_000),
                                          initialScreenRect: nil, visibleFrame: secondary, backingScale: 2)
        precondition(tall.zoom < 0.1 && tall.frame.height == 920)
        for size in [tall.baseSize, CGSize(width: 2560, height: 1440), CGSize(width: 8000, height: 8000)] {
            for scale: CGFloat in [1, 2] {
                let maxZoom = ScreenshotPinPlacement.maximumZoom(for: size, backingScale: scale)
                let w = ceil(size.width * scale * maxZoom), h = ceil(size.height * scale * maxZoom)
                precondition(maxZoom <= 4 && w <= 8192 && h <= 8192 && w * h <= 33_554_432)
            }
        }
        let originalPin = ScreenshotPinPlacement(naturalSize: viewport.size, initialScreenRect: topLeft, visibleFrame: secondary)
        precondition(originalPin.frame == topLeft && originalPin.zoom == 1)
        let smallPin = ScreenshotPinPlacement(naturalSize: viewport.size, initialScreenRect: nil, visibleFrame: secondary)
        precondition(smallPin.frame.size == viewport.size && smallPin.zoom == 1)
        let panorama = ScreenshotPinPlacement(naturalSize: CGSize(width: 3200, height: 50),
                                              initialScreenRect: nil, visibleFrame: secondary)
        precondition(panorama.frame.size == CGSize(width: 1472, height: 23) && secondary.contains(panorama.frame))
        print("PASS screenshot beautify transition geometry, clean capture viewport, annotations, history, settings and pin sizing")
    }

    private static func checkOutputStore() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        let store = ScreenshotOutputStore(directory: staging)
        let image = CGContext(data: nil, width: 1200, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let copy = await store.prepare(image, label: nil, dpi: 72, copy: true, format: .png, directory: nil, preview: true)
        precondition(copy.savedURL == nil && copy.thumbnail?.width == 600 && copy.thumbnail?.height == 120)
        precondition(!FileManager.default.fileExists(atPath: root.path))
        precondition(abs(NSImage(data: copy.pngData!)!.size.width - 1200) < 1)
        let both = await store.prepare(image, label: nil, dpi: 144, copy: true, format: .png, directory: root, preview: true)
        let saved = try Data(contentsOf: both.savedURL!)
        precondition(saved == both.pngData && abs(NSImage(data: saved)!.size.width - 600) < 1)
        let live = try await store.stage(image, label: "OCR")
        let attrs = try FileManager.default.attributesOfItem(atPath: live.path)
        precondition(attrs[.posixPermissions] as? Int == 0o600)
        let stale = staging.appendingPathComponent("Asky_old.png")
        try saved.write(to: stale)
        await store.purgeStaleFiles()
        precondition(!FileManager.default.fileExists(atPath: stale.path) && FileManager.default.fileExists(atPath: live.path))
        await store.remove(live)
        precondition(!FileManager.default.fileExists(atPath: live.path) && FileManager.default.fileExists(atPath: both.savedURL!.path))
        print("PASS screenshot copy-only privacy, thumbnail size, PNG reuse, DPI and staging cleanup")
        try await checkPreviewDragging(image: image, savedURL: both.savedURL!, root: root)
    }

    private static func checkPreviewDragging(image: CGImage, savedURL: URL, root: URL) async throws {
        final class OffscreenDrag: DraggableScreenshotNSView {
            var writer: NSURL?
            override func startSession(with draggingItem: NSDraggingItem, event: NSEvent) {
                writer = draggingItem.item as? NSURL
                precondition(writer != nil)
            }
        }
        let fm = FileManager.default
        let directory = root.appendingPathComponent("drag", isDirectory: true)
        let store = ScreenshotOutputStore(directory: directory, dropRetention: .milliseconds(300))
        func preview(url: URL?) -> ScreenshotPreviewItem {
            ScreenshotPreviewItem(cgImage: image, artwork: nil,
                                  thumbnail: NSImage(cgImage: image, size: CGSize(width: 600, height: 120)),
                                  scaleFactor: 2, format: .jpeg, fileURL: url, label: "Drag",
                                  pixelWidth: image.width, pixelHeight: image.height, isSavedToDestination: url != nil)
        }
        let panel = HiddenPanel(contentRect: CGRect(x: 0, y: 0, width: 280, height: 168),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let view = OffscreenDrag(item: preview(url: nil), store: store)
        panel.contentView = view
        let down = mouseEvent(.leftMouseDown, at: CGPoint(x: 20, y: 20))
        let drag = mouseEvent(.leftMouseDragged, at: CGPoint(x: 24, y: 20))
        view.mouseDown(with: down)
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 23, y: 20)))
        precondition(view.writer == nil && !fm.fileExists(atPath: directory.path))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 23, y: 20)))

        func dragURL() async throws -> URL {
            view.writer = nil
            view.mouseDown(with: down)
            view.mouseDragged(with: drag)
            for _ in 0..<200 where view.writer == nil { try await Task.sleep(for: .milliseconds(10)) }
            guard let writer = view.writer else { preconditionFailure("Missing drag URL") }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            precondition(board.writeObjects([writer]))
            precondition(board.types?.contains(.fileURL) == true)
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            precondition(urls?.first == writer as URL)
            return writer as URL
        }
        let cancelled = try await dragURL()
        let attrs = try fm.attributesOfItem(atPath: cancelled.path)
        precondition(attrs[.posixPermissions] as? Int == 0o600 && cancelled.pathExtension == "jpg")
        let data = try Data(contentsOf: cancelled)
        precondition(data.starts(with: [0xff, 0xd8]) && abs(NSImage(data: data)!.size.width - 600) < 1)
        view.finishDrag(succeeded: false)
        for _ in 0..<20 where fm.fileExists(atPath: cancelled.path) { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!fm.fileExists(atPath: cancelled.path))

        let accepted = try await dragURL()
        view.finishDrag(succeeded: true)
        view.removeFromSuperview()
        try await Task.sleep(for: .milliseconds(30))
        precondition(fm.fileExists(atPath: accepted.path))
        for _ in 0..<100 where fm.fileExists(atPath: accepted.path) { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!fm.fileExists(atPath: accepted.path))
        let pending = try await store.stage(image, label: "accepted")
        await store.finishDrag(pending, succeeded: true)
        await store.purgeStaleFiles()
        precondition(!fm.fileExists(atPath: pending.path))
        panel.contentView = view
        view.update(item: preview(url: savedURL))
        let saved = try await dragURL()
        precondition(saved == savedURL)
        view.finishDrag(succeeded: false)
        await store.purgeStaleFiles()
        precondition(fm.fileExists(atPath: saved.path))
        print("PASS screenshot drag threshold, file URL, format, DPI, permissions, cancellation and delayed cleanup")
    }

    private static func checkOverlayConcurrencyAndCleanup() async throws {
        let initialKeys = ScreenshotSelectionOverlaySession.shortcutEvents(hasSelection: false)
        let selectionKeys = ScreenshotSelectionOverlaySession.shortcutEvents(hasSelection: true)
        precondition(initialKeys.contains { $0.keyCode == 53 } && initialKeys.contains { $0.keyCode == 49 })
        precondition(!initialKeys.contains { $0.keyCode == 36 || $0.modifierFlags.contains(.command) })
        precondition(selectionKeys.contains { $0.keyCode == 36 })
        for code: UInt16 in 123...126 {
            precondition(selectionKeys.contains { $0.keyCode == code && $0.modifierFlags.contains(.shift) })
            precondition(selectionKeys.contains { $0.keyCode == code && !$0.modifierFlags.contains(.shift) })
        }

        final class OffscreenOverlayPanel: ScreenshotOverlayPanel {
            override var isOffscreenTestPanel: Bool { true }
            var isOffscreenVisible = false
            var closedCount = 0
            var keyRequests = 0
            override func makeKey() { keyRequests += 1 }
            override func orderFrontRegardless() { isOffscreenVisible = true }
            override func orderOut(_ sender: Any?) { isOffscreenVisible = false }
            override func close() {
                isOffscreenVisible = false
                closedCount += 1
            }
            override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
        }

        let context = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let dualFrames = [
            CapturedDisplayFrame(displayID: 1, screenFrame: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                 scaleFactor: 2, image: image, windows: []),
            CapturedDisplayFrame(displayID: 2, screenFrame: CGRect(x: -2560, y: 0, width: 2560, height: 1440),
                                 scaleFactor: 2, image: image, windows: []),
        ]

        let workspace = NSWorkspace.shared.notificationCenter
        for (center, name) in [(NotificationCenter.default, NSApplication.didResignActiveNotification),
                               (.default, NSApplication.didChangeScreenParametersNotification),
                               (workspace, NSWorkspace.activeSpaceDidChangeNotification),
                               (workspace, NSWorkspace.didActivateApplicationNotification)] {
            var cancelled = 0
            let session = ScreenshotSelectionOverlaySession(
                frames: dualFrames, mode: .standard, colorFormat: .hex, includeWindowShadow: false, includeCursor: false,
                makePanel: { OffscreenOverlayPanel(contentRect: $0) }, onEnterEditor: { _, _, _, _ in },
                onComplete: { if case .cancel = $0 { cancelled += 1 } }
            )
            session.present()
            workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                           userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
            precondition(cancelled == 0)
            center.post(name: name, object: nil)
            center.post(name: name, object: nil)
            precondition(cancelled == 1 && !ScreenshotSelectionOverlaySession.isOverlayVisible)
        }

        final class HiddenToolbar: SurfacePanel {
            override func orderFrontRegardless() {}
            override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
        }
        enum Exit { case focus, space, screen, escape }
        for exit in [Exit.focus, .space, .screen, .escape] {
            let panel = OffscreenOverlayPanel(contentRect: dualFrames[0].screenFrame)
            var cancellations = 0
            let session = ScreenshotSelectionOverlaySession(
                frames: [dualFrames[0]], mode: .standard, colorFormat: .hex,
                includeWindowShadow: false, includeCursor: false, makePanel: { _ in panel },
                makeToolbarPanel: { HiddenToolbar() }, onEnterEditor: { _, _, _, _ in },
                onComplete: { if case .cancel = $0 { cancellations += 1 } }
            )
            session.present()
            let selection = panel.contentView!.subviews.first!
            let end = CGPoint(x: 650, y: 450)
            selection.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 100, y: 100)))
            selection.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end))
            selection.mouseUp(with: mouseEvent(.leftMouseUp, at: end))
            let canvas = selection.subviews.compactMap { $0 as? ScreenshotAnnotationCanvasView }.first!
            let artwork = canvas.artwork
            session.suspendForEditor()
            precondition(!panel.isOffscreenVisible && !ScreenshotSelectionOverlaySession.isOverlayVisible)
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
            session.resumeFromEditor(with: artwork)
            let initialRequests = panel.keyRequests
            precondition(initialRequests == 0 && !panel.canBecomeKey && panel.styleMask.contains(.nonactivatingPanel))
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
            let previousApp = NSWorkspace.shared.frontmostApplication
            workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                           userInfo: previousApp.map { [NSWorkspace.applicationUserInfoKey: $0] })
            precondition(panel.isOffscreenVisible && cancellations == 0 && !canvas.isHidden)
            switch exit {
            case .focus:
                try await Task.sleep(for: .milliseconds(500))
                precondition(panel.keyRequests == initialRequests && panel.isOffscreenVisible)
                workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                               userInfo: previousApp.map { [NSWorkspace.applicationUserInfoKey: $0] })
            case .space: workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            case .screen: NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            case .escape: panel.cancelOperation(nil)
            }
            precondition(cancellations == 1 && !panel.isOffscreenVisible && !ScreenshotSelectionOverlaySession.isOverlayVisible)
        }
        print("PASS editor return preserves selection and immediately honors Escape, Space and display changes")

        // 1. Deallocating an undismissed overlay session must still close its panels and reset visibility.
        var orphanPanels: [OffscreenOverlayPanel] = []
        do {
            var session: ScreenshotSelectionOverlaySession? = ScreenshotSelectionOverlaySession(
                frames: dualFrames,
                mode: .standard,
                colorFormat: .hex,
                includeWindowShadow: false,
                includeCursor: false,
                makePanel: { rect in
                    let panel = OffscreenOverlayPanel(contentRect: rect)
                    orphanPanels.append(panel)
                    return panel
                },
                onEnterEditor: { _, _, _, _ in },
                onComplete: { _ in }
            )
            session?.present()
            precondition(orphanPanels.count == 2 && orphanPanels.allSatisfy(\.isOffscreenVisible))
            precondition(orphanPanels.allSatisfy { $0.keyRequests == 0 })
            precondition(ScreenshotSelectionOverlaySession.isOverlayVisible)
            session = nil
        }
        precondition(orphanPanels.allSatisfy { !$0.isOffscreenVisible && $0.closedCount == 1 && $0.contentView == nil },
                     "Deallocated overlay session must never leave live panels on screen")
        precondition(!ScreenshotSelectionOverlaySession.isOverlayVisible,
                     "Deallocated overlay session must decrement visibleOverlaySessionCount")

        // 2. Concurrent execute(.area) triggers must cancel stale captures and only present the latest session.
        let root = FileManager.default.temporaryDirectory
            .appending(path: "asky-screenshot-concurrency-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let agent = AgentWindowController(model: AgentModel(app: app), presentation: WindowPresentation())
        var createdPanels: [OffscreenOverlayPanel] = []
        var captureContinuations: [CheckedContinuation<[CapturedDisplayFrame], Error>] = []
        var lastExcludedIDs: Set<CGWindowID> = []

        let coordinator = ScreenshotCoordinator(
            app: app,
            agentWindow: agent,
            checkScreenRecordingPermission: { true },
            captureDisplays: { _, excludedIDs in
                lastExcludedIDs = excludedIDs
                return try await withCheckedThrowingContinuation { continuation in
                    captureContinuations.append(continuation)
                }
            },
            makeOverlayPanel: { rect in
                let panel = OffscreenOverlayPanel(contentRect: rect)
                createdPanels.append(panel)
                return panel
            },
            hideLauncher: {}
        )

        func pumpMainRunLoop() async {
            for _ in 0..<8 {
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }

        // 2a. Repeated triggers of the same command while capture is in flight deduplicate to a single capture.
        coordinator.execute(.area, afterHidingLauncher: false)
        await pumpMainRunLoop()
        coordinator.execute(.area, afterHidingLauncher: false)
        coordinator.execute(.area, afterHidingLauncher: false)
        await pumpMainRunLoop()
        precondition(captureContinuations.count == 1,
                     "Duplicate in-flight triggers of the same command must deduplicate, got \(captureContinuations.count)")

        // 2b. Switching commands mid-capture cancels stale captures and only presents the latest session.
        coordinator.execute(.ocr, afterHidingLauncher: false)
        await pumpMainRunLoop()
        coordinator.execute(.area, afterHidingLauncher: false)
        await pumpMainRunLoop()
        precondition(captureContinuations.count == 3, "Expected 3 distinct overlapping captures, got \(captureContinuations.count)")

        // Stale capture #1 and #2 finish first — neither may present any panel.
        captureContinuations[0].resume(returning: dualFrames)
        await pumpMainRunLoop()
        precondition(createdPanels.isEmpty && !ScreenshotSelectionOverlaySession.isOverlayVisible,
                     "Stale capture #1 must not present an overlay")

        captureContinuations[1].resume(returning: dualFrames)
        await pumpMainRunLoop()
        precondition(createdPanels.isEmpty && !ScreenshotSelectionOverlaySession.isOverlayVisible,
                     "Stale capture #2 must not present an overlay")

        // Latest capture #3 finishes — exactly one dual-display session (2 panels) appears.
        captureContinuations[2].resume(returning: dualFrames)
        await pumpMainRunLoop()
        precondition(createdPanels.count == 2 && createdPanels.allSatisfy(\.isOffscreenVisible),
                     "Latest capture must present exactly 2 panels")
        precondition(ScreenshotSelectionOverlaySession.isOverlayVisible)

        // Pressing Escape (cancelOperation) on a panel dismisses both panels cleanly.
        createdPanels[0].cancelOperation(nil)
        precondition(createdPanels.allSatisfy { !$0.isOffscreenVisible && $0.closedCount == 1 && $0.contentView == nil })
        precondition(!ScreenshotSelectionOverlaySession.isOverlayVisible)

        // 3. Dismissing while a capture is still in flight cancels it so no late overlay appears.
        captureContinuations.removeAll()
        createdPanels.removeAll()
        coordinator.execute(.area, afterHidingLauncher: false)
        await pumpMainRunLoop()
        precondition(captureContinuations.count == 1)
        coordinator.dismissTransientUI()
        captureContinuations[0].resume(returning: dualFrames)
        await pumpMainRunLoop()
        precondition(createdPanels.isEmpty && !ScreenshotSelectionOverlaySession.isOverlayVisible,
                     "Dismissing mid-capture must suppress late overlay presentation")

        // 4. Re-triggering while an overlay is already active dismisses the old session before showing the new one.
        captureContinuations.removeAll()
        createdPanels.removeAll()
        coordinator.execute(.area, afterHidingLauncher: false)
        await pumpMainRunLoop()
        captureContinuations[0].resume(returning: dualFrames)
        await pumpMainRunLoop()
        precondition(createdPanels.count == 2 && createdPanels.allSatisfy(\.isOffscreenVisible))

        let previousIDs = Set(createdPanels.map { CGWindowID($0.windowNumber) })
        coordinator.execute(.area, afterHidingLauncher: false)
        await pumpMainRunLoop()
        precondition(previousIDs.count == 2 && previousIDs.isSubset(of: lastExcludedIDs))
        precondition(createdPanels.count == 2 && createdPanels.allSatisfy { !$0.isOffscreenVisible && $0.closedCount == 1 },
                     "Re-triggering must dismiss the active overlay before capturing again")
        captureContinuations[1].resume(returning: dualFrames)
        await pumpMainRunLoop()
        precondition(createdPanels.count == 4)
        precondition(createdPanels[0...1].allSatisfy { !$0.isOffscreenVisible && $0.closedCount == 1 })
        precondition(createdPanels[2...3].allSatisfy(\.isOffscreenVisible))
        coordinator.dismissTransientUI()
        precondition(createdPanels.allSatisfy { !$0.isOffscreenVisible && $0.closedCount == 1 && $0.contentView == nil })
        precondition(!ScreenshotSelectionOverlaySession.isOverlayVisible)
        print("PASS screenshot overlay concurrency, cancellation, re-trigger and deinit cleanup")
    }

    private static func checkAskAICommandAndCaptureFlow() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "asky-screenshot-ask-ai-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            WindowRoomHUD.shared.dismiss()
            try? FileManager.default.removeItem(at: root)
        }

        let app = try AppModel(root: root)
        let askAIID = ScreenshotCommand.askAI.rawValue
        precondition(AppModel.standaloneCommands.contains { $0.0 == askAIID && $0.1 == "截图问 AI" })
        precondition(PanelCommand.standalone.contains { $0.id == askAIID })

        // --- Scenario 3: Global shortcut binding, conflict detection, persistence & disable switches ---
        let panel = PanelCommand.command(id: askAIID, titleKey: ScreenshotCommand.askAI.defaultTitleKey)
        let sibling = PanelCommand.command(id: ScreenshotCommand.area.rawValue, titleKey: ScreenshotCommand.area.defaultTitleKey)
        let shortcut = LauncherActionShortcut(code: 18, modifiers: 0x1800, label: "⌘⇧1")
        app.preferences.searchCommandHotKeys = [askAIID: shortcut]
        let bindings = HotKeyManager.bindings(in: app.preferences)
        precondition(bindings[.panel(panel)] == shortcut, "screenshotAskAI shortcut must register in HotKeyManager.bindings")

        let coordinatorTool = ShortcutCoordinator(app: app)
        precondition(
            coordinatorTool.conflictMessage(for: .panel(sibling), code: shortcut.code, modifiers: shortcut.modifiers, in: app.preferences) != nil,
            "Duplicate shortcut on another screenshot command must report a conflict"
        )

        // Verify persistence across a fresh isolated AppModel reload.
        let reloadedApp = try AppModel(root: root)
        precondition(reloadedApp.preferences.searchCommandHotKeys?[askAIID] == shortcut,
                     "screenshotAskAI shortcut must persist in isolated LocalStore")

        // --- Scenario 2: Launcher search ("截图问 AI" / "capa") & behind-launcher PID preservation ---
        let launcherModel = LauncherModel(app: app, searchProviders: [])
        var dispatchedFromLauncher: (ScreenshotCommand, Bool, pid_t?)?
        launcherModel.onExecuteScreenshot = { command, afterHiding, externalPID in
            dispatchedFromLauncher = (command, afterHiding, externalPID)
        }
        launcherModel.query = "截图问 AI"
        precondition(launcherModel.results.contains { $0.target.identifier == askAIID },
                     "Launcher search for '截图问 AI' must match screenshotAskAI")
        launcherModel.query = "capa"
        guard let askResult = launcherModel.results.first(where: { $0.target.identifier == askAIID }) else {
            fatalError("Launcher search for 'capa' must match screenshotAskAI")
        }
        launcherModel.recordBehindLauncherTarget(ownWindow: nil, externalPID: 7777)
        launcherModel.onHide = { [weak launcherModel] in launcherModel?.reset() }
        launcherModel.executeSearchCommand(askResult)
        precondition(dispatchedFromLauncher?.0 == .askAI && dispatchedFromLauncher?.1 == true && dispatchedFromLauncher?.2 == 7777,
                     "Launcher trigger must preserve behindLauncherExternalPID before onHide clears it")

        // Verify disabling screenshotAskAI disables HotKey binding, Launcher search, and command execution.
        app.preferences.disabledSearchCommands.insert(askAIID)
        precondition(HotKeyManager.bindings(in: app.preferences)[.panel(panel)] == nil,
                     "Disabling screenshotAskAI must unregister its global hotkey")
        launcherModel.query = ""
        launcherModel.query = "capa"
        precondition(!launcherModel.results.contains { $0.target.identifier == askAIID },
                     "Disabled screenshotAskAI must not appear in Launcher search")
        app.preferences.disabledSearchCommands.remove(askAIID)

        app.preferences.screenshotEnabled = false
        precondition(HotKeyManager.bindings(in: app.preferences)[.panel(panel)] == nil,
                     "Disabling Screenshot feature must unregister screenshotAskAI global hotkey")
        app.preferences.screenshotEnabled = true

        // --- Scenario 1: Cold-start & idle-reclaimed AgentWindowController injection + composer focus ---
        let agentModel = AgentModel(app: app)
        let agentWindow = AgentWindowController(model: agentModel, presentation: WindowPresentation())
        // Simulate cold-start / >60s idle teardown where the window hierarchy has been released.
        agentWindow.prewarmIfNeeded()
        agentWindow.releaseIfIdle()
        precondition(agentWindow.window == nil, "releaseIfIdle must tear down hidden idle window")

        let ctx = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let mockImage = ctx.makeImage()!

        @MainActor final class CaptureHarness {
            var presentedCount = 0
            var focusAppliedCount = 0
            var receivedPreferredPID: pid_t?
            var capturedMetadata: LinkedWindowMetadata?
            var allowPermission = true
            var resolvedTargetApp: NSRunningApplication? = NSRunningApplication.current
            var shouldFailWindowCapture = false
        }
        let harness = CaptureHarness()
        let composerTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))

        let screenshotCoordinator = ScreenshotCoordinator(
            app: app,
            agentWindow: agentWindow,
            checkScreenRecordingPermission: { harness.allowPermission },
            resolveTargetExternalApp: { preferred in
                harness.receivedPreferredPID = preferred
                return harness.resolvedTargetApp
            },
            captureFrontmostWindow: { pid, _ in
                if harness.shouldFailWindowCapture {
                    throw ScreenshotCaptureError.captureFailed
                }
                return CapturedWindowSnapshot(
                    image: mockImage,
                    ownerPID: pid,
                    appName: "MockApp",
                    windowTitle: "Main Window"
                )
            },
            presentAgentWindow: {
                harness.presentedCount += 1
                // Exercise the real cold-start window + timeline reload + focus request path headlessly.
                agentWindow.prewarmIfNeeded()
                agentWindow.model.reloadConversations()
                agentWindow.model.resumeTimeline()
                agentWindow.window?.requestComposerFocus()
                if composerTextView.superview == nil {
                    agentWindow.window?.contentView?.addSubview(composerTextView)
                }
                agentWindow.window?.registerComposerTextView(composerTextView) {
                    harness.focusAppliedCount += 1
                }
            },
            hideLauncher: {}
        )
        screenshotCoordinator.onLinkedWindowMetadata = { metadata in
            harness.capturedMetadata = metadata
            agentModel.handleLinkedWindowMetadata(metadata)
        }

        let initialFocusRev = agentModel.quoteFocusRevision
        screenshotCoordinator.execute(.askAI, afterHidingLauncher: false, preferredExternalPID: 4242)
        for _ in 0..<40 {
            if !agentModel.attachments.isEmpty && harness.presentedCount > 0 { break }
            try? await Task.sleep(for: .milliseconds(25))
        }

        precondition(harness.receivedPreferredPID == 4242, "preferredExternalPID must flow into target app resolution")
        precondition(harness.presentedCount == 1, "AI window must be presented once after capture")
        precondition(harness.focusAppliedCount >= 1 && agentModel.quoteFocusRevision > initialFocusRev,
                     "Cold-start AI window must focus composer after capture injection")
        precondition(agentModel.attachments.count == 1, "Captured window image must survive cold-start reload/resumeTimeline")
        precondition(FileManager.default.fileExists(atPath: agentModel.attachments[0].path),
                     "Attached image must be persisted inside isolated attachments directory")
        precondition(harness.capturedMetadata?.appName == "MockApp" && harness.capturedMetadata?.windowTitle == "Main Window")
        precondition(agentModel.linkedAttachmentSources[agentModel.attachments[0].id]?.appName == "MockApp",
                     "Linked window source metadata must be bound to the attached screenshot")

        // --- Scenario 4: Graceful fallbacks (no window, denied permission, capture error, disabled) ---
        let attachmentCountBeforeErrors = agentModel.attachments.count
        let presentedBeforeErrors = harness.presentedCount

        // The prior attachment can be visible before AX enrichment finishes.
        // End that launch so coalescing cannot swallow the next independent case.
        screenshotCoordinator.dismissTransientUI()

        // 4a. No eligible external windows (e.g. all minimized/hidden).
        WindowRoomHUD.shared.dismiss()
        harness.resolvedTargetApp = nil
        screenshotCoordinator.execute(.askAI, afterHidingLauncher: false)
        for _ in 0..<20 where WindowRoomHUD.shared.current == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        precondition(WindowRoomHUD.shared.current?.message == ScreenshotCaptureError.windowNotFound.localizedDescription,
                     "Missing external window must display friendly warning HUD")
        precondition(agentModel.attachments.count == attachmentCountBeforeErrors && harness.presentedCount == presentedBeforeErrors)

        // 4b. Screen recording permission denied.
        WindowRoomHUD.shared.dismiss()
        harness.resolvedTargetApp = NSRunningApplication.current
        harness.allowPermission = false
        screenshotCoordinator.execute(.askAI, afterHidingLauncher: false)
        try? await Task.sleep(for: .milliseconds(60))
        precondition(agentModel.attachments.count == attachmentCountBeforeErrors && harness.presentedCount == presentedBeforeErrors)

        // 4c. Capture engine failure (e.g. empty/0-size or failed capture).
        harness.allowPermission = true
        harness.shouldFailWindowCapture = true
        WindowRoomHUD.shared.dismiss()
        screenshotCoordinator.execute(.askAI, afterHidingLauncher: false)
        for _ in 0..<20 where WindowRoomHUD.shared.current == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        precondition(WindowRoomHUD.shared.current?.message == ScreenshotCaptureError.captureFailed.localizedDescription,
                     "Failed capture must surface warning HUD without attaching bad image")
        precondition(agentModel.attachments.count == attachmentCountBeforeErrors && harness.presentedCount == presentedBeforeErrors)

        // 4d. Disabled command must be a no-op.
        harness.shouldFailWindowCapture = false
        app.preferences.disabledSearchCommands.insert(askAIID)
        screenshotCoordinator.execute(.askAI, afterHidingLauncher: false)
        try? await Task.sleep(for: .milliseconds(60))
        precondition(agentModel.attachments.count == attachmentCountBeforeErrors && harness.presentedCount == presentedBeforeErrors)

        print("PASS screenshotAskAI isolated E2E: cold-start/idle-reclaim focus, Launcher vs hotkey, shortcut lifecycle & error fallbacks")
    }

    private static func checkScreenshotHUDSilence() async throws {
        final class OffscreenPin: ScreenshotPinPanel {
            var orderCount = 0
            override var canBecomeKey: Bool { false }
            override func orderFrontRegardless() { orderCount += 1 }
            override func orderOut(_ sender: Any?) {}
            override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
        }

        let pasteboard = NSPasteboard.general
        let savedPasteboardItems: [[(NSPasteboard.PasteboardType, Data)]] = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
        }
        defer {
            WindowRoomHUD.shared.dismiss()
            pasteboard.clearContents()
            let restored: [NSPasteboardItem] = savedPasteboardItems.compactMap { entries in
                guard !entries.isEmpty else { return nil }
                let item = NSPasteboardItem()
                for (type, data) in entries {
                    item.setData(data, forType: type)
                }
                return item
            }
            if !restored.isEmpty {
                pasteboard.writeObjects(restored)
            }
        }

        let root = FileManager.default.temporaryDirectory
            .appending(path: "asky-screenshot-hud-\(UUID().uuidString)", directoryHint: .isDirectory)
        let saveDir = root.appending(path: "exports", directoryHint: .isDirectory)
        let blockingFile = root.appending(path: "not-a-directory", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try Data("block".utf8).write(to: blockingFile)
        defer { try? FileManager.default.removeItem(at: root) }

        let app = try AppModel(root: root)
        app.preferences.screenshotPreviewPosition = .off
        app.preferences.screenshotSaveDirectoryPath = saveDir.path
        let agent = AgentWindowController(model: AgentModel(app: app), presentation: WindowPresentation())

        var createdPins: [OffscreenPin] = []
        @MainActor final class CaptureState { var shouldFail = false }
        let capture = CaptureState()
        let coordinator = ScreenshotCoordinator(
            app: app,
            agentWindow: agent,
            checkScreenRecordingPermission: { true },
            captureDisplays: { _, _ in
                if capture.shouldFail {
                    throw ScreenshotCaptureError.captureFailed
                }
                return []
            },
            makePinPanel: { rect in
                let panel = OffscreenPin(contentRect: rect)
                createdPins.append(panel)
                return panel
            },
            hideLauncher: {}
        )

        let ctx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let sampleImage = ctx.makeImage()!

        func savedFiles() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: saveDir, includingPropertiesForKeys: nil)
        }

        // 1. copyOnly, saveOnly, and copyAndSave outputs must succeed silently without showing a HUD.
        WindowRoomHUD.shared.dismiss()
        coordinator.output(sampleImage, label: "hud-copy", scaleFactor: 2, action: .copyOnly, preview: false)
        await coordinator.waitForPendingOutput()
        precondition(pasteboard.data(forType: .png) != nil, "copyOnly must place PNG on pasteboard")
        precondition(WindowRoomHUD.shared.current == nil, "copyOnly screenshot must not show a HUD")

        WindowRoomHUD.shared.dismiss()
        coordinator.output(sampleImage, label: "hud-save", scaleFactor: 2, action: .saveOnly, preview: false)
        await coordinator.waitForPendingOutput()
        let savedAfterSaveOnly = try savedFiles().count
        precondition(savedAfterSaveOnly == 1, "saveOnly must write a screenshot file")
        precondition(WindowRoomHUD.shared.current == nil, "saveOnly screenshot must not show a HUD")

        WindowRoomHUD.shared.dismiss()
        pasteboard.clearContents()
        coordinator.output(sampleImage, label: "hud-both", scaleFactor: 2, action: .copyAndSave, preview: false)
        await coordinator.waitForPendingOutput()
        let savedAfterCopyAndSave = try savedFiles().count
        precondition(pasteboard.data(forType: .png) != nil && savedAfterCopyAndSave == 2,
                     "copyAndSave must both copy PNG and save file")
        precondition(WindowRoomHUD.shared.current == nil, "copyAndSave screenshot must not show a HUD")

        // 2. Direct clipboard pin must pin offscreen silently without showing a HUD.
        WindowRoomHUD.shared.dismiss()
        coordinator.execute(.pin, afterHidingLauncher: false)
        for _ in 0..<20 where createdPins.isEmpty {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition(createdPins.count == 1 && createdPins[0].orderCount == 1,
                     "execute(.pin) with pasteboard image must create a pin window")
        precondition(WindowRoomHUD.shared.current == nil, "clipboard pin must not show a HUD")

        // 3. Overlay C-key color copy uses the screen picker HUD after dismissal.
        WindowRoomHUD.shared.dismiss()
        let sampled = SampledRGB(red: 18, green: 52, blue: 86)
        let expectedColor = ScreenColor(red: sampled.red, green: sampled.green, blue: sampled.blue)
            .formatted(app.preferences.screenColorFormat)
        coordinator.handleOverlayOutcome(.copyColor(sampled), scaleFactor: 2)
        precondition(pasteboard.string(forType: .string) == expectedColor,
                     "copyColor must write formatted color to pasteboard")
        precondition(WindowRoomHUD.shared.current == StatusToast(
            message: "\(L10n.text("已复制")) \(expectedColor)", kind: .success
        ))

        // 4. OCR copySelection and copyAll must copy text silently without showing a HUD.
        let ocr = ScreenshotOCRSession()
        ocr.finish([
            .init(text: "Alpha", x: 0.1, y: 0.7, width: 0.3, height: 0.1),
            .init(text: "Beta", x: 0.1, y: 0.4, width: 0.3, height: 0.1),
        ])
        ocr.selectBlock(at: CGPoint(x: 0.2, y: 0.25))
        WindowRoomHUD.shared.dismiss()
        ocr.copySelection()
        precondition(pasteboard.string(forType: .string) == "Alpha", "OCR copySelection must copy selected block")
        precondition(WindowRoomHUD.shared.current == nil, "OCR copySelection must not show a HUD")

        WindowRoomHUD.shared.dismiss()
        ocr.copyAll()
        precondition(pasteboard.string(forType: .string) == "Alpha\nBeta", "OCR copyAll must copy full OCR text")
        precondition(WindowRoomHUD.shared.current == nil, "OCR copyAll must not show a HUD")

        // 5. Scroll auto-stop at bottom must remain silent without showing a HUD.
        let scrollSession = ScreenshotScrollSession(
            displayID: CGMainDisplayID(),
            selectionInScreen: CGRect(x: 0, y: 0, width: 200, height: 200),
            screenFrame: CGRect(x: 0, y: 0, width: 1280, height: 800),
            scaleFactor: 2,
            targetPID: nil,
            label: nil,
            excludedWindowIDs: []
        ) { _ in }
        WindowRoomHUD.shared.dismiss()
        scrollSession.handleAutoScrollReachedBottom()
        precondition(WindowRoomHUD.shared.current == nil, "scroll bottom stop must not show a HUD")

        // 6. Error paths must still display .error HUDs.
        WindowRoomHUD.shared.dismiss()
        app.preferences.screenshotSaveDirectoryPath = blockingFile.path
        coordinator.output(sampleImage, label: "hud-save-fail", scaleFactor: 2, action: .saveOnly, preview: false)
        await coordinator.waitForPendingOutput()
        precondition(WindowRoomHUD.shared.current == StatusToast(message: L10n.text("保存截图失败"), kind: .error),
                     "save failure must still present an error HUD")

        WindowRoomHUD.shared.dismiss()
        capture.shouldFail = true
        coordinator.execute(.area, afterHidingLauncher: false)
        for _ in 0..<20 where WindowRoomHUD.shared.current == nil {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition(
            WindowRoomHUD.shared.current == StatusToast(
                message: ScreenshotCaptureError.captureFailed.localizedDescription,
                kind: .error
            ),
            "capture failure must still present an error HUD"
        )
        print("PASS screenshot HUD silence on routine actions and preserved error HUDs")
    }
}
