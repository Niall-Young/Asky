import AppKit
import SwiftUI
import Theme

/// Unified hover surface fill shared across menus, popovers, and glass controls.
/// Light mode uses neutral dark tint (`ThemeColor.kInteractionHover` = black 6%) instead of
/// additive white, matching Settings, Launcher, Clipboard, and AI surfaces consistently.
/// Pressing never changes color or size anywhere in the app: only hover illuminates a surface.
enum InteractionHighlight {
    static let lightInk = ThemeColor.kText.color(for: .light, opaque: true)

    static func hoverFill(for scheme: ColorScheme) -> Color {
        ThemeColor.kInteractionHover.color(for: scheme)
    }

    static func tintColor(for scheme: ColorScheme) -> Color {
        scheme == .light ? lightInk : .white
    }
}

/// Hover-only surface light. Press feedback is forbidden app-wide: a click must never
/// recolor, dim, flash, or resize a control.
private struct GlassHoverFeedback<S: Shape>: ViewModifier {
    let shape: S
    var illumination: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .overlay {
                if illumination, enabled, hovered {
                    shape.fill(InteractionHighlight.hoverFill(for: scheme))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .onHover { hovered = $0 }
            .background(ActionArrowCursor())
    }
}

extension View {
    /// Resolve action cursors without adding glass or illumination.
    func actionArrowCursor(enabled: Bool = true) -> some View {
        background {
            if enabled { ActionArrowCursor() }
        }
    }

    /// Resolve a pointing-hand cursor over clickable non-link surfaces (e.g. reply cards).
    func pointingHandCursor(enabled: Bool = true) -> some View {
        background {
            if enabled { ActionArrowCursor(cursor: .pointingHand) }
        }
    }

    func glassHoverFeedback<S: Shape>(in shape: S, illumination: Bool = true) -> some View {
        modifier(GlassHoverFeedback(shape: shape, illumination: illumination))
    }
}

/// Label-only button style that renders unchanged while pressed. Replaces `.plain`, which
/// dims its label on click, so label-only buttons stay static on press.
struct PresslessButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

extension ButtonStyle where Self == PresslessButtonStyle {
    static var pressless: PresslessButtonStyle { PresslessButtonStyle() }
}

/// Rows inside a glass container (menus, source cards) light up in place like the
/// selection actions: hover only brightens the row; it never grows.
struct GlassRowButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity)
            .contentShape(.rect(cornerRadius: cornerRadius))
            .glassHoverFeedback(in: RoundedRectangle(cornerRadius: cornerRadius))
    }
}

/// A continuous pool of light around the hovered icon, fading across one shared
/// glass surface. Separate clipped halves create an artificial seam at the center.
struct GlassCapsuleIllumination: View {
    var hoveredIndex: Int?
    var itemCount: Int = 2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            let count = max(1, itemCount)
            let slotWidth = geometry.size.width / CGFloat(count)
            let radius = count == 2 ? geometry.size.width * 0.70 : slotWidth * 1.4
            let tint = InteractionHighlight.tintColor(for: scheme)
            ZStack {
                ForEach(0..<count, id: \.self) { index in
                    Capsule()
                        .fill(RadialGradient(stops: [
                            .init(color: tint, location: 0),
                            .init(color: tint.opacity(0.85), location: 0.28),
                            .init(color: tint.opacity(0.30), location: 0.65),
                            .init(color: tint.opacity(0), location: 1)
                        ], center: UnitPoint(x: (CGFloat(index) + 0.5) / CGFloat(count), y: 0.5),
                           startRadius: 0, endRadius: radius))
                        .opacity(hoveredIndex == index ? (scheme == .light ? 0.06 : 0.08) : 0)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hoveredIndex)
    }
}

/// Reports pointer hover while leaving action dispatch, keyboard activation and
/// drag-out cancellation with AppKit. The owner can illuminate each button separately.
final class GlassPointerButton: NSButton {
    var onHoverChanged: ((Bool) -> Void)?
    private(set) var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?
    private weak var observedWindow: NSWindow?

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== window {
            removeLifecycleObservers()
            resetPointerState()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installLifecycleObservers()
        if !canAcceptHover {
            resetPointerState()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
        if !canAcceptHover {
            resetPointerState()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard canAcceptHover else {
            resetPointerState()
            return
        }
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    func resetPointerState() {
        setHovered(false)
    }

    private var canAcceptHover: Bool {
        guard let window, window.isVisible, !window.isMiniaturized, !isHiddenOrHasHiddenAncestor else {
            return false
        }
        return true
    }

    private func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        onHoverChanged?(hovered)
    }

    private func installLifecycleObservers() {
        removeLifecycleObservers()
        guard let window else { return }
        observedWindow = window
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleWindowInactiveOrHidden),
                           name: NSWindow.willCloseNotification, object: window)
        center.addObserver(self, selector: #selector(handleWindowInactiveOrHidden),
                           name: NSWindow.willMiniaturizeNotification, object: window)
        center.addObserver(self, selector: #selector(handleOcclusionStateChanged),
                           name: NSWindow.didChangeOcclusionStateNotification, object: window)
        center.addObserver(self, selector: #selector(handleWindowInactiveOrHidden),
                           name: NSApplication.didHideNotification, object: NSApp)
    }

    private func removeLifecycleObservers() {
        let center = NotificationCenter.default
        if let observedWindow {
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: observedWindow)
            center.removeObserver(self, name: NSWindow.willMiniaturizeNotification, object: observedWindow)
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: observedWindow)
            self.observedWindow = nil
        }
        center.removeObserver(self, name: NSApplication.didHideNotification, object: NSApp)
    }

    @objc private func handleWindowInactiveOrHidden() {
        resetPointerState()
    }

    @objc private func handleOcclusionStateChanged() {
        if let window, !window.occlusionState.contains(.visible) {
            resetPointerState()
        }
    }
}

/// Native text consults these regions before handling cursor events, so covered
/// text never briefly installs an I-beam before the deferred SwiftUI refresh.
struct ActionArrowCursor: NSViewRepresentable {
    var cursor: NSCursor = .arrow

    func makeNSView(context: Context) -> CursorView { CursorView(cursor: cursor) }
    func updateNSView(_ view: CursorView, context: Context) {
        if view.cursor != cursor {
            view.cursor = cursor
            CursorView.refreshCursor()
        }
    }

    static func applyIfCovered(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard let window, let cursor = CursorView.cursor(at: event.locationInWindow, in: window) else { return false }
        cursor.set()
        return true
    }

    final class CursorView: NSView {
        private struct Entry { weak var view: CursorView? }
        private static var regions: [Entry] = []
        private static var refreshPending = false
        private var cursorTrackingArea: NSTrackingArea?
        var cursor: NSCursor

        init(cursor: NSCursor = .arrow) {
            self.cursor = cursor
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Self.regions.removeAll { $0.view == nil || $0.view === self }
            if window != nil { Self.regions.append(Entry(view: self)) }
            Self.refreshCursor()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
            // SwiftUI's unclipped native backgrounds can have a visibleRect larger
            // than their bounds. Never let an action claim that surrounding text.
            let activeRect = bounds.intersection(visibleRect)
            let area = NSTrackingArea(rect: activeRect,
                options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeAlways],
                owner: self, userInfo: nil)
            addTrackingArea(area)
            cursorTrackingArea = area
            if let window, window.isVisible, !activeRect.isEmpty,
               activeRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                Self.refreshCursor()
            }
        }

        override func cursorUpdate(with event: NSEvent) { Self.refreshCursor() }
        override func mouseEntered(with event: NSEvent) { Self.refreshCursor() }
        override func mouseMoved(with event: NSEvent) { Self.refreshCursor() }
        override func mouseExited(with event: NSEvent) { Self.refreshCursor() }

        static func cursor(at location: NSPoint, in window: NSWindow, above overlay: NSView? = nil) -> NSCursor? {
            regions.removeAll { $0.view == nil }
            var best: CursorView?
            for entry in regions {
                guard let view = entry.view, view.window === window,
                      !view.visibleRect.isEmpty,
                      !view.isHiddenOrHasHiddenAncestor,
                      view.bounds.intersection(view.visibleRect).contains(view.convert(location, from: nil)) else {
                    continue
                }
                if let current = best {
                    if isInFront(view, of: current) { best = view }
                } else {
                    best = view
                }
            }
            if let overlay, let best, !isInFront(best, of: overlay) { return nil }
            return best?.cursor
        }

        private static func isInFront(_ a: NSView, of b: NSView) -> Bool {
            if a === b { return false }
            if a.isDescendant(of: b) { return true }
            if b.isDescendant(of: a) { return false }
            var ancestorsA: [NSView] = []
            var cur: NSView? = a
            while let v = cur { ancestorsA.append(v); cur = v.superview }
            var ancestorsB: [NSView] = []
            cur = b
            while let v = cur { ancestorsB.append(v); cur = v.superview }
            var i = ancestorsA.count - 1
            var j = ancestorsB.count - 1
            guard i >= 0, j >= 0, ancestorsA[i] === ancestorsB[j] else { return false }
            while i > 0, j > 0, ancestorsA[i - 1] === ancestorsB[j - 1] {
                i -= 1
                j -= 1
            }
            let childA = ancestorsA[i - 1]
            let childB = ancestorsB[j - 1]
            let zA = childA.layer?.zPosition ?? 0
            let zB = childB.layer?.zPosition ?? 0
            if zA != zB { return zA > zB }
            let siblings = ancestorsA[i].subviews
            guard let idxA = siblings.firstIndex(of: childA),
                  let idxB = siblings.firstIndex(of: childB) else { return false }
            return idxA > idxB
        }

        static func refreshCursor() {
            guard !refreshPending else { return }
            refreshPending = true
            DispatchQueue.main.async {
                refreshPending = false
                let point = NSEvent.mouseLocation
                let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
                guard let window = NSApp.window(withWindowNumber: number),
                      let content = window.contentView else { return }
                let location = window.convertPoint(fromScreen: point)
                if let cursor = cursor(at: location, in: window) {
                    cursor.set()
                } else {
                    NSCursor.arrow.set()
                    if let target = content.hitTest(location),
                       let event = NSEvent.enterExitEvent(with: .cursorUpdate, location: location, modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number,
                           context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) {
                        // Restore the actual view's cursor, including text and link cursors.
                        target.cursorUpdate(with: event)
                    }
                }
            }
        }
    }
}
