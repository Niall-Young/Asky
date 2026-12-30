import AppKit
import Contracts
import LocalStore
import SwiftUI

/// Exercise real header hit testing without posting input or activating the app.
@main @MainActor
private enum WindowSnapRegression {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try require(NSApp.activationPolicy() == .prohibited && Keychain().isIsolated, "isolation required")
                try checkDrag()
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    NSApp.appearance = NSAppearance(named: appearance)
                    try checkGuideColors(scheme: appearance == .darkAqua ? .dark : .light)
                    for enabled in [true, false] {
                        SurfaceCompatibility.state.liquidGlassEnabled = enabled
                        try await checkHeaders()
                    }
                }
                try require(Keychain.systemOperationCount == 0 && !NSApp.isActive, "unexpected Keychain access or activation")
                print("PASS: both appearances, Launcher header events (glass on/off), cross-display drag, guides, pixels, isActive=false, system Keychain operations=0")
                exit(0)
            } catch {
                print("FAIL: \(error.localizedDescription)")
                exit(1)
            }
        }
        NSApp.run()
    }

    static func require(_ condition: Bool, _ message: String, line: Int = #line) throws {
        guard condition else {
            throw NSError(domain: "WindowSnapRegression", code: line,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    static func checkDrag() throws {
        let screen = NSRect(x: -1600, y: -150, width: 1600, height: 1000)
        let size = NSSize(width: 800, height: 600)
        let target = WindowSnapPlacement.launcher.topLeft(in: screen, size: size)
        try require(target == NSPoint(x: -1200, y: 720), "launcher anchor on secondary display")
        try require(WindowSnapPlacement.settings.topLeft(in: screen, size: size) == NSPoint(x: -1200, y: 750),
                    "resized settings anchor")
        let frame = NSRect(x: target.x, y: target.y - size.height, width: size.width, height: size.height)
        var drag = WindowSnapDrag(start: .zero, frame: frame)
        func move(_ x: CGFloat, _ y: CGFloat) -> NSPoint? {
            drag.position(at: NSPoint(x: x, y: y), target: target)
        }
        try require(move(1, 1) == nil, "a click must not begin a drag")
        try require(move(5, 6) == target, "both axes snap")
        try require(move(12, -40) == NSPoint(x: target.x, y: target.y - 40), "slide vertically")
        try require(move(20, -40) == NSPoint(x: target.x + 20, y: target.y - 40), "free movement")
        try require(move(11, 3) == NSPoint(x: target.x + 11, y: target.y), "slide horizontally")
        try require(move(6, 0) == target, "re-enter snap zone")
        try require(move(0, 0) == target, "return to drag start")
        let guides = WindowSnapGuides(owner: LauncherPanel())
        try require(!guides.canBecomeKey && !guides.canBecomeMain && guides.ignoresMouseEvents && !guides.isVisible,
                    "guides must not take focus or intercept the drag")
    }

    static func checkGuideColors(scheme: ColorScheme) throws {
        let original = BrandTheme.shared.color
        defer { BrandTheme.shared.color = original }
        let lines = WindowSnapGuides.Lines(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
        lines.anchor = NSRect(x: 20, y: 37, width: 40, height: 0)
        lines.setAligned(x: false, y: false, at: 0)
        func sample() throws -> (top: NSColor, side: NSColor) {
            guard let bitmap = lines.bitmapImageRepForCachingDisplay(in: lines.bounds) else {
                throw CocoaError(.coderValueNotFound)
            }
            lines.cacheDisplay(in: lines.bounds, to: bitmap)
            let scale = bitmap.pixelsWide / 80
            guard let top = bitmap.colorAt(x: 4 * scale, y: 40 * scale)?.usingColorSpace(.sRGB),
                  let side = bitmap.colorAt(x: 18 * scale, y: 76 * scale)?.usingColorSpace(.sRGB) else {
                throw CocoaError(.coderValueNotFound)
            }
            return (top, side)
        }
        func requireColor(_ color: NSColor, matches expected: NSColor, _ message: String) throws {
            try require(abs(color.redComponent - expected.redComponent) < 0.02 &&
                        abs(color.greenComponent - expected.greenComponent) < 0.02 &&
                        abs(color.blueComponent - expected.blueComponent) < 0.02, message)
        }
        let idle = try sample()
        try require(idle.top == idle.side && idle.top.alphaComponent > 0, "neutral guides before snapping")
        for (index, color) in [BrandColor.purple, .green].enumerated() {
            BrandTheme.shared.color = color
            let expected = NSColor(color.color(for: scheme)).usingColorSpace(.sRGB)!
            let start = TimeInterval(index) * 10 + 1

            // Top alignment flashes only the horizontal guide.
            lines.setAligned(x: false, y: true, at: start)
            let topFlashed = try sample()
            try requireColor(topFlashed.top, matches: expected, "top alignment flashes the horizontal guide")
            try require(topFlashed.side == idle.side, "top alignment leaves the vertical guides neutral")
            try require(lines.topFlashAlpha == 1 && lines.sideFlashAlpha == 0, "only the top flash is active")
            lines.advanceFlash(to: start + 0.15)
            let topFading = try sample()
            try require(lines.topFlashAlpha > 0 && lines.topFlashAlpha < 1, "top flash fades after snapping")
            try require(topFading.top != idle.top && topFading.side == idle.side, "fading top guide keeps the tint")
            lines.advanceFlash(to: start + 1)
            let topSettled = try sample()
            try require(lines.topFlashAlpha == 0 && topSettled.top == idle.top && topSettled.side == idle.side,
                        "top highlight goes out after one flash")
            lines.setAligned(x: false, y: true, at: start + 2)
            let topHeld = try sample()
            try require(topHeld.top == idle.top, "staying top-aligned does not re-flash")
            lines.setAligned(x: false, y: false, at: start + 3)

            // Horizontal alignment flashes both vertical guides together.
            lines.setAligned(x: true, y: false, at: start + 4)
            let sideFlashed = try sample()
            try requireColor(sideFlashed.side, matches: expected, "both vertical guides flash in the brand color")
            try require(sideFlashed.top == idle.top, "horizontal alignment leaves the top guide neutral")
            try require(lines.sideFlashAlpha == 1 && lines.topFlashAlpha == 0, "only the side flash is active")
            lines.advanceFlash(to: start + 4.15)
            let sideFading = try sample()
            try require(lines.sideFlashAlpha > 0 && lines.sideFlashAlpha < 1, "side flash fades after snapping")
            try require(sideFading.side != idle.side && sideFading.top == idle.top, "fading side guides keep the tint")
            lines.advanceFlash(to: start + 5)
            let sideSettled = try sample()
            try require(lines.sideFlashAlpha == 0 && sideSettled.top == idle.top && sideSettled.side == idle.side,
                        "side highlight goes out after one flash")
            lines.setAligned(x: true, y: false, at: start + 6)
            let sideHeld = try sample()
            try require(sideHeld.side == idle.side, "staying horizontally aligned does not re-flash")
            lines.setAligned(x: false, y: false, at: start + 7)

            // Snapping on both axes at once flashes all three guides.
            lines.setAligned(x: true, y: true, at: start + 8)
            let bothFlashed = try sample()
            try requireColor(bothFlashed.top, matches: expected, "both-axis snap flashes the horizontal guide")
            try requireColor(bothFlashed.side, matches: expected, "both-axis snap flashes the vertical guides")
            lines.advanceFlash(to: start + 9)
            let bothSettled = try sample()
            try require(lines.topFlashAlpha == 0 && lines.sideFlashAlpha == 0 &&
                        bothSettled.top == idle.top && bothSettled.side == idle.side,
                        "both highlights go out after one flash")
            lines.setAligned(x: false, y: false, at: start + 9)
        }
    }

    static func checkHeaders() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        let panel = LauncherPanel()
        let clipboard = ClipboardController(app: app)
        let host = NSHostingView(rootView: LauncherView(model: model, presentation: presentation, clipboard: clipboard))
        host.sizingOptions = []
        host.frame = panel.contentLayoutRect
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: LauncherLayout.shellCornerRadius)

        func check(_ window: NSWindow, at x: CGFloat, belowTop y: CGFloat, drag: Bool = true,
                   editor: Bool = false) async throws {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            guard let content = window.contentView else { throw CocoaError(.coderValueNotFound) }
            content.layoutSubtreeIfNeeded()
            let point = NSPoint(x: x, y: window.frame.height - y)
            let hit = content.superview?.hitTest(point)
            try require(hit != nil && (hit is WindowSnapDragArea.DragView) == drag,
                        "Expected drag=\(drag) at \(point), got \(String(describing: hit))")
            if editor {
                try require(hit is CompletionTextField || hit is NSTextView, "Search must retain text selection")
            }
            try require(!window.isVisible && !NSApp.isActive, "test must stay offscreen")
        }
        try await check(panel, at: 220, belowTop: 8)
        try await check(panel, at: 28, belowTop: 30)
        try await check(panel, at: 220, belowTop: 30, drag: false, editor: true)
        try simulateDrag(panel, placement: .launcher)
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        model.inputState.replaceRawQuery("orca", keywords: app.keywords, bookmarksEnabled: false)
        model.results = [
            SearchResult(source: .app, target: .init(kind: "app", identifier: "/Applications/Orca.app"),
                         title: "Orca", actions: [.open]),
            SearchResult(source: .file, target: .init(kind: "file", identifier: NSHomeDirectory() + "/orca"),
                         title: "orca", actions: [.open])
        ]
        presentation.hasExpanded = true
        try await check(panel, at: 440, belowTop: 54)
        try await check(panel, at: 220, belowTop: 32, drag: false, editor: true)
        try await check(panel, at: 220, belowTop: 110, drag: false)
        try simulateDrag(panel, placement: .launcher)
        presentation.isClipboard = true
        try await check(panel, at: 220, belowTop: 8)
        try await check(panel, at: 28, belowTop: 30, drag: false)
        try await check(panel, at: panel.frame.width - 40, belowTop: 32, drag: false)
        try simulateDrag(panel, placement: .launcher)
        presentation.isClipboard = false
        model.editSnippet(nil)
        try await check(panel, at: 220, belowTop: 26)
        if CommandLine.arguments.contains("--launcher-only") { return }
        let settings = SettingsWindow.make(app: app)
        try await check(settings, at: 90, belowTop: 27)
        try await check(settings, at: 440, belowTop: 27)
        try simulateDrag(settings, placement: .settings)
        let controller = AgentWindowController(model: AgentModel(app: app), presentation: WindowPresentation())
        controller.prewarmIfNeeded()
        guard let agent = controller.window else { throw CocoaError(.coderValueNotFound) }
        try await Task.sleep(for: .milliseconds(100))
        let owners = [settings, agent]
        for window in owners { try checkDisplays(window) }
        let ineligible = owners.filter { window in
            let behavior = window.collectionBehavior
            return !behavior.isSuperset(of: [.moveToActiveSpace, .canJoinAllApplications, .fullScreenAuxiliary]) ||
                !behavior.isDisjoint(with: [.primary, .fullScreenNone, .canJoinAllSpaces, .transient])
        }
        try require(ineligible.isEmpty,
                    "Cannot follow guides into another app’s full-screen Space: \(ineligible.map { type(of: $0) })")
    }

    /// Use an invisible carrier to move a titled window entirely outside the
    /// desktop. AppKit constrains an independent titled window back on screen.
    static func checkDisplays(_ window: NSWindow) throws {
        let desktop = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }
        try require(!desktop.isNull && !window.isVisible && window.alphaValue == 1, "initial window")
        let carrier = NSWindow(contentRect: NSRect(x: desktop.minX - 100, y: 0, width: 2, height: 2),
                               styleMask: .borderless, backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        carrier.ignoresMouseEvents = true
        carrier.alphaValue = 0
        window.alphaValue = 0
        carrier.orderBack(nil)
        carrier.addChildWindow(window, ordered: .below)
        defer {
            if window.parent === carrier { carrier.removeChildWindow(window) }
            window.orderOut(nil)
            carrier.orderOut(nil)
        }
        let offset = desktop.minX - 9000
        let start = NSRect(origin: NSPoint(x: 320, y: 180), size: window.frame.size)
        func move(to origin: NSPoint) throws {
            carrier.setFrameOrigin(NSPoint(x: carrier.frame.minX + offset + origin.x - window.frame.minX,
                                           y: carrier.frame.minY + origin.y - window.frame.minY))
            try require(window.frame.maxX < desktop.minX - 100, "must remain outside every real screen")
        }
        try move(to: start.origin)
        window.alphaValue = 1
        let screens: [(NSRect, Int)] = [
            (NSRect(x: 0, y: 0, width: 1512, height: 982), 2),
            (NSRect(x: -1920, y: 0, width: 1920, height: 1080), 1),
            (NSRect(x: 1512, y: -200, width: 2560, height: 1440), 2),
        ]
        let lines = WindowSnapGuides.Lines()
        defer { lines.stopFlash() }
        var drag = WindowSnapDrag(start: .zero, frame: start)
        guard let frameLayer = window.contentView?.superview?.layer else { throw CocoaError(.coderValueNotFound) }
        let initialScale = frameLayer.contentsScale
        defer { frameLayer.contentsScale = initialScale }
        for (screen, scale) in screens {
            // WindowServer owns the read-only backingScaleFactor. Simulate the
            // transition on the frame layer and in the bitmap at the seam.
            if screen.minX != 0 {
                let seam = screen.minX < 0 ? screen.maxX : screen.minX
                try move(to: NSPoint(x: seam - start.width / 2, y: start.minY))
            }
            frameLayer.contentsScale = CGFloat(scale)
            if screen.minX != 0 { try checkPixels(window, scale: scale) }
            let anchor = WindowSnapPlacement.settings.topLeft(in: screen, size: start.size)
            var point = anchor
            if window is SettingsEditingWindow {
                let pointer = NSPoint(x: anchor.x - start.minX + 4, y: anchor.y - start.maxY - 4)
                guard let snapped = drag.position(at: pointer, target: anchor) else { throw CocoaError(.coderValueNotFound) }
                lines.setAligned(x: snapped.x == anchor.x, y: snapped.y == anchor.y)
                try require(lines.topFlashAlpha == 1 && lines.sideFlashAlpha == 1, "both guides flash")
                lines.setAligned(x: false, y: false)
                point = snapped
            }
            // AI uses performDrag; supply the resulting origin without driving the system mouse.
            try move(to: NSPoint(x: point.x, y: point.y - start.height))
            let landed = window.frame.offsetBy(dx: -offset, dy: 0)
            try require(screen.contains(landed) && landed.minX == anchor.x && landed.maxY == anchor.y,
                        "unexpected landing \(landed) on \(screen)")
            try checkPixels(window, scale: scale)
        }
        window.alphaValue = 0
        carrier.removeChildWindow(window)
        try require(window.frame.maxX < desktop.minX - 100, "detached offscreen")
        window.alphaValue = 1
        try require(window.isVisible && window.alphaValue == 1 && !window.hidesOnDeactivate &&
                    !window.isKeyWindow && !NSApp.isActive && window.level == .normal, "standalone owner after release")
        try checkPixels(window, scale: 2)
    }

    static func checkPixels(_ window: NSWindow, scale: Int) throws {
        guard let view = window.contentView?.superview else { throw CocoaError(.coderValueNotFound) }
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try require(window.isVisible && window.alphaValue == 1 && !NSApp.isActive && !window.isKeyWindow,
                    "owner disappeared during drag")
        guard let layer = view.layer, layer.masksToBounds, !layer.bounds.isEmpty,
              layer.mask?.bounds.isEmpty != true, layer.bounds.size == window.frame.size,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale,
                                            pixelsHigh: Int(view.bounds.height) * scale, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)
        else { throw CocoaError(.coderValueNotFound) }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let alpha = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 0
        try require(alpha > 0, "\(type(of: window)) transparent at \(scale)x")
    }

    /// AppKit ignores mouse events sent to unordered windows. Hit-test the installed
    /// header, then deliver the entire sequence to its original mouse-down target.
    static func simulateDrag(_ window: NSWindow, placement: WindowSnapPlacement) throws {
        guard let screen = NSScreen.main, let content = window.contentView else { throw CocoaError(.coderValueNotFound) }
        let anchor = placement.topLeft(in: screen.visibleFrame, size: window.frame.size)
        window.setFrameTopLeftPoint(anchor)
        let start = NSPoint(x: 440, y: window.frame.height - 12)
        guard let view = content.hitTest(start) as? WindowSnapDragArea.DragView else {
            throw CocoaError(.coderValueNotFound)
        }
        let origin = window.convertPoint(toScreen: start)
        func event(_ type: NSEvent.EventType, _ dx: CGFloat, _ dy: CGFloat) -> NSEvent {
            let pointer = NSPoint(x: origin.x + dx, y: origin.y + dy)
            return NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: pointer),
                                      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                      clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, 0, 0))
        view.mouseDragged(with: event(.leftMouseDragged, 40, -32))
        try require(window.frame.minX == anchor.x + 40 && window.frame.maxY == anchor.y - 32, "free drag")
        view.mouseDragged(with: event(.leftMouseDragged, 7, -32))
        try require(window.frame.minX == anchor.x && window.frame.maxY == anchor.y - 32, "horizontal snap")
        view.mouseDragged(with: event(.leftMouseDragged, 13, -7))
        try require(window.frame.minX == anchor.x && window.frame.maxY == anchor.y, "hold X and snap Y")
        view.mouseDragged(with: event(.leftMouseDragged, 15, -15))
        try require(window.frame.minX == anchor.x + 15 && window.frame.maxY == anchor.y - 15, "release both axes")
        view.mouseDragged(with: event(.leftMouseDragged, 4, -4))
        view.mouseUp(with: event(.leftMouseUp, 4, -4))
        view.mouseDragged(with: event(.leftMouseDragged, 36, -36))
        try require(window.frame.minX == anchor.x && window.frame.maxY == anchor.y && !window.isVisible,
                    "snap back and end drag on mouse up")
    }
}
