import AppKit
import SwiftUI

/// Exercise real header hit testing without ordering windows or posting input.
@main @MainActor
private enum WindowSnapRegression {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try checkDrag()
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    NSApp.appearance = NSAppearance(named: appearance)
                    try await checkHeaders()
                }
                print("PASS: window snapping and offscreen header hit testing in both appearances")
                exit(0)
            } catch {
                print("FAIL: \(error)")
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

    static func checkHeaders() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        let panel = LauncherPanel()
        let clipboard = ClipboardController(app: app)
        panel.contentView = NSHostingView(rootView: LauncherView(model: model, presentation: presentation, clipboard: clipboard))

        func check(_ window: NSWindow, at x: CGFloat, belowTop y: CGFloat, drag: Bool = true) async throws {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            guard let content = window.contentView else { throw CocoaError(.coderValueNotFound) }
            content.layoutSubtreeIfNeeded()
            let point = NSPoint(x: x, y: window.frame.height - y)
            let hit = content.superview?.hitTest(point)
            try require(hit != nil && (hit is WindowSnapDragArea.DragView) == drag,
                        "Expected drag=\(drag) at \(point), got \(String(describing: hit))")
            try require(!window.isVisible && !NSApp.isActive, "test must stay offscreen")
        }
        try await check(panel, at: 220, belowTop: 8)
        try await check(panel, at: 28, belowTop: 30)
        try await check(panel, at: 220, belowTop: 30, drag: false)
        try simulateDrag(panel, placement: .launcher)
        panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight))
        presentation.isClipboard = true
        try await check(panel, at: 220, belowTop: 8)
        try await check(panel, at: 28, belowTop: 30, drag: false)
        presentation.isClipboard = false
        model.editSnippet(nil)
        try await check(panel, at: 220, belowTop: 26)
        let settings = SettingsWindow.make(app: app)
        try await check(settings, at: 90, belowTop: 27)
        try await check(settings, at: 440, belowTop: 27)
        try simulateDrag(settings, placement: .settings)
    }

    /// Send local events straight to a hidden header. Never post to the system event queue.
    static func simulateDrag(_ window: NSWindow, placement: WindowSnapPlacement) throws {
        guard let screen = NSScreen.main, let content = window.contentView else { throw CocoaError(.coderValueNotFound) }
        let anchor = placement.topLeft(in: screen.visibleFrame, size: window.frame.size)
        window.setFrameTopLeftPoint(anchor)
        let start = NSPoint(x: 440, y: window.frame.height - 12)
        guard let view = content.hitTest(start) as? WindowSnapDragArea.DragView else { throw CocoaError(.coderValueNotFound) }
        func event(_ type: NSEvent.EventType, dx: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x + dx, y: start.y),
                               modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, dx: 0))
        view.mouseDragged(with: event(.leftMouseDragged, dx: 40))
        try require(window.frame.minX == anchor.x + 40, "drag outside guides")
        view.mouseDragged(with: event(.leftMouseDragged, dx: -36))
        try require(window.frame.minX == anchor.x, "snap to guides")
        view.mouseUp(with: event(.leftMouseUp, dx: 0))
        view.mouseDragged(with: event(.leftMouseDragged, dx: 36))
        try require(window.frame.minX == anchor.x && !window.isVisible, "release ends drag")
    }
}
