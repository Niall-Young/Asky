import AppKit
import SwiftUI
import Theme

/// Unified hover & press surface fill shared across menus, popovers, and glass controls.
/// Light mode uses neutral dark tint (`ThemeColor.kInteractionHover` = black 6%) instead of
/// additive white, matching Settings, Launcher, Clipboard, and AI surfaces consistently.
enum InteractionHighlight {
    static let lightInk = Color(.sRGB, red: 0x0E / 255.0, green: 0x0F / 255.0, blue: 0x11 / 255.0)

    static func hoverFill(for scheme: ColorScheme) -> Color {
        ThemeColor.kInteractionHover.color(for: scheme)
    }

    static func pressFill(for scheme: ColorScheme, lightOpacity: Double = 0.10, darkOpacity: Double = 0.14) -> Color {
        scheme == .light ? lightInk.opacity(lightOpacity) : Color.white.opacity(darkOpacity)
    }

    static func tintColor(for scheme: ColorScheme) -> Color {
        scheme == .light ? lightInk : .white
    }
}

/// Custom macOS feedback referenced to the supplied iOS recording, not a system animation.
/// Hover changes light only; pressing expands the existing surface without changing layout.
private struct GlassPointerFeedback<S: Shape>: ViewModifier {
    let pressed: Bool
    let shape: S
    var illumination: Bool
    var scales: Bool = true
    var pressedOpacity: Double = 0.16
    @State private var hovered = false
    @State private var size = CGSize.zero
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let active = pressed && enabled
        let animatesScale = scales && !reduceMotion
        content
            .overlay {
                if illumination {
                    let fill: Color = !enabled ? .clear
                        : active ? InteractionHighlight.pressFill(
                            for: scheme,
                            lightOpacity: min(pressedOpacity, 0.12),
                            darkOpacity: pressedOpacity
                        )
                        : hovered ? InteractionHighlight.hoverFill(for: scheme)
                        : .clear
                    shape.fill(fill)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            // Desktop feedback is deliberately subtler than the touch reference.
            // Cap both relative growth and the total increase of a wide capsule.
            // Track size only: a visualEffect proxy also reruns on every scroll offset change.
            .scaleEffect(active && animatesScale ? 1 + min(0.06, 3 / max(size.width, size.height, 1)) : 1)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .animation(reduceMotion ? nil : active
                       ? .easeOut(duration: 0.10)
                       : (scales ? .spring(response: 0.34, dampingFraction: 0.42) : .easeOut(duration: 0.12)), value: active)
            .onHover { hovered = $0 }
            .background(ActionArrowCursor())
    }
}

extension View {
    /// Resolve action cursors without adding glass, illumination or press effects.
    func actionArrowCursor(enabled: Bool = true) -> some View {
        background {
            if enabled { ActionArrowCursor() }
        }
    }

    func glassPointerFeedback<S: Shape>(pressed: Bool, in shape: S, illumination: Bool = true, scales: Bool = true, pressedOpacity: Double = 0.16) -> some View {
        modifier(GlassPointerFeedback(pressed: pressed, shape: shape, illumination: illumination, scales: scales, pressedOpacity: pressedOpacity))
    }
}

/// Rows inside a glass container (menus, source cards) light up in place like the
/// selection actions: hover and press only brighten the row; it never grows.
struct GlassRowButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 8
    var pressedOpacity: Double = 0.14

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity)
            .contentShape(.rect(cornerRadius: cornerRadius))
            .glassPointerFeedback(pressed: configuration.isPressed, in: RoundedRectangle(cornerRadius: cornerRadius), scales: false, pressedOpacity: pressedOpacity)
    }
}

/// A continuous pool of light around the active icon, fading across one shared
/// glass surface. Separate clipped halves create an artificial seam at the center.
struct GlassCapsuleIllumination: View {
    var pressedIndex: Int?
    var hoveredIndex: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            let tint = InteractionHighlight.tintColor(for: scheme)
            ZStack {
                ForEach(0..<2) { index in
                    Capsule()
                        .fill(RadialGradient(stops: [
                            .init(color: tint, location: 0),
                            .init(color: tint.opacity(0.85), location: 0.28),
                            .init(color: tint.opacity(0.30), location: 0.65),
                            .init(color: tint.opacity(0), location: 1)
                        ], center: UnitPoint(x: index == 0 ? 0.25 : 0.75, y: 0.5),
                           startRadius: 0, endRadius: geometry.size.width * 0.70))
                        .opacity(pressedIndex == index ? (scheme == .light ? 0.12 : 0.18)
                            : pressedIndex == nil && hoveredIndex == index ? (scheme == .light ? 0.06 : 0.08) : 0)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: pressedIndex)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hoveredIndex)
    }
}

/// Reports pointer tracking while leaving action dispatch, keyboard activation and
/// drag-out cancellation with AppKit. The owner can illuminate each button separately.
final class GlassPointerButton: NSButton {
    var onPressChanged: ((Bool) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    private(set) var isHovered = false
    private(set) var isPressed = false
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

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { super.mouseDown(with: event); return }
        setPressed(true)
        defer { setPressed(false) }
        super.mouseDown(with: event)
    }

    func resetPointerState() {
        setPressed(false)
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

    private func setPressed(_ pressed: Bool) {
        guard isPressed != pressed else { return }
        isPressed = pressed
        onPressChanged?(pressed)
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

/// A morphing button owns its glass outside the label, so observe the press and
/// apply the feedback after that glass rather than scaling just the label.
struct GlassPressObserverStyle: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, value in pressed = value }
            .onDisappear { pressed = false }
    }
}

/// Native text consults these regions before handling cursor events, so covered
/// text never briefly installs an I-beam before the deferred SwiftUI refresh.
struct ActionArrowCursor: NSViewRepresentable {
    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ view: CursorView, context: Context) {}

    static func applyIfCovered(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard let window, CursorView.contains(event.locationInWindow, in: window) else { return false }
        NSCursor.arrow.set()
        return true
    }

    final class CursorView: NSView {
        private struct Entry { weak var view: CursorView? }
        private static var regions: [Entry] = []
        private static var refreshPending = false
        private var cursorTrackingArea: NSTrackingArea?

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

        static func contains(_ location: NSPoint, in window: NSWindow) -> Bool {
            regions.removeAll { $0.view == nil }
            return regions.contains { entry in
                guard let view = entry.view, view.window === window,
                      !view.visibleRect.isEmpty,
                      !view.isHiddenOrHasHiddenAncestor else { return false }
                return view.bounds.intersection(view.visibleRect).contains(view.convert(location, from: nil))
            }
        }

        private static func refreshCursor() {
            guard !refreshPending else { return }
            refreshPending = true
            DispatchQueue.main.async {
                refreshPending = false
                let point = NSEvent.mouseLocation
                let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
                guard let window = NSApp.window(withWindowNumber: number),
                      let content = window.contentView else { return }
                let location = window.convertPoint(fromScreen: point)
                if contains(location, in: window) {
                    NSCursor.arrow.set()
                } else if let target = content.hitTest(location),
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
