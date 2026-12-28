import AppKit
import LocalStore

/// Measure the mounted SwiftUI controls in window coordinates, including the app menu overlay.
@MainActor
enum PreviewZoomRegression {
    static func check(_ window: NSWindow, _ name: String, narrow: Bool = false) {
        precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive && !window.isVisible)
        precondition(Keychain.systemOperationCount == 0)
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        var visited = Set<ObjectIdentifier>()
        var frames = [String: CGRect]()
        func collect(_ node: NSObject) {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return }
            func read(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            if let id = read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String,
               id.hasPrefix("content-preview-") || id == "launcher-app-menu-button",
               let frame = (node.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue, !frame.isEmpty {
                frames[id] = view.convert(window.convertFromScreen(frame), from: nil)
            }
            for child in read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? [] {
                collect(child)
            }
            for child in (node as? NSView)?.subviews ?? [] { collect(child) }
        }
        collect(view)
        func rect(_ id: String) -> CGRect {
            guard let frame = frames[id] else { fatalError("\(name) missing \(id): \(frames)") }
            return frame
        }
        let left = rect("launcher-app-menu-button")
        let expand = rect("content-preview-expand")
        let more = rect("content-preview-more")
        let bounds = view.bounds
        let rightInset = bounds.maxX - more.maxX
        precondition(bounds.width == window.frame.width && left.minX == GlassWindowLayout.edgeInset &&
                     left.minX == rightInset && left.maxX < expand.minX && expand.maxX < more.minX, "\(name) \(frames)")
        if narrow && frames["content-preview-zoom"] == nil {
            precondition(expand.minX - left.maxX < 116 + 16, "Zoom disappeared with space to spare")
            return
        }
        let zoom = rect("content-preview-zoom")
        let label = rect("content-preview-zoom-percentage")
        let minus = rect("content-preview-zoom-out")
        let plus = rect("content-preview-zoom-in")
        precondition(zoom.width == 116 && minus.size == plus.size && plus.size == CGSize(width: 28, height: 28))
        precondition(abs(label.midX - zoom.midX) <= 0.5 && abs(minus.midX + plus.midX - 2 * zoom.midX) <= 1)
        precondition(zoom.minX > left.maxX && zoom.maxX < expand.minX && abs(zoom.midY - more.midY) <= 0.5)
        precondition(abs(zoom.midX - bounds.midX) <= 0.5 || (narrow && bounds.midX + zoom.width / 2 + 8 > expand.minX),
                     "\(name) \(frames)")
        print("\(name) width=\(bounds.width) window=\(bounds.midX) stepper=\(zoom.midX) label=\(label.midX) insets=\(left.minX)/\(rightInset)")
    }
}
