import AppKit
import Theme
import ToolService

@MainActor
final class WindowDragSnapPreviewController {
    private final class PreviewPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    // This is a translucent selection outline. Keep the blur independent of
    // the tint so that the window under the selection stays legible.
    private final class Outline: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let tint = BrandTheme.shared.color.nsColor
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 15, yRadius: 15)
            tint.withAlphaComponent(0.14).setFill()
            path.fill()
            let glow = NSShadow()
            glow.shadowColor = tint.withAlphaComponent(0.5)
            glow.shadowBlurRadius = 7
            glow.shadowOffset = .zero
            glow.set()
            tint.withAlphaComponent(0.85).setStroke()
            path.lineWidth = 2
            path.stroke()
        }
    }

    let panel: NSPanel
    private(set) var displayed: WindowDragSnap.Placement?

    private let present: (NSPanel) -> Void

    init(present: @escaping (NSPanel) -> Void = { $0.orderFrontRegardless() }) {
        self.present = present
        panel = PreviewPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.animationBehavior = .none
        let content = NSView()
        let blur = NSVisualEffectView()
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.material = .hudWindow
        blur.alphaValue = 0.32
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 16
        blur.layer?.masksToBounds = true
        for view in [blur, Outline()] {
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
        panel.contentView = content
    }

    func show(_ placement: WindowDragSnap.Placement, primaryHeight: CGFloat) {
        guard displayed != placement else { return }
        let rect = placement.frame
        let frame = CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        if displayed?.screenID == placement.screenID && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.09
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
            present(panel)
        }
        displayed = placement
    }

    func hide() {
        guard displayed != nil else { return }
        panel.orderOut(nil)
        displayed = nil
    }
}
