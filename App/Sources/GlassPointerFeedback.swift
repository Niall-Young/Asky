import AppKit
import SwiftUI
import Theme

/// Unified hover surface fill shared across non-glass buttons, menus, popovers, and legacy
/// glass fallbacks. Light mode uses neutral dark tint (`ThemeColor.kInteractionHover` = black 6%)
/// instead of additive white. Pressing never changes color or opacity anywhere in the app;
/// interactive push/pill/circle/icon buttons may apply only the centralized `0.97` press-down scale.
enum InteractionHighlight {
    static let lightInk = ThemeColor.kText.color(for: .light, opaque: true)

    static func hoverFill(for scheme: ColorScheme) -> Color {
        ThemeColor.kInteractionHover.color(for: scheme)
    }

    static func tintColor(for scheme: ColorScheme) -> Color {
        scheme == .light ? lightInk : .white
    }
}

/// Centralized subtle press-down scale (`0.97`) shared across interactive SwiftUI and AppKit buttons.
/// Never alters color or opacity, and respects Reduce Motion and disabled states.
@MainActor
enum ButtonPressFeedback {
    static let pressedScale: CGFloat = 0.97
    static let pressDuration: TimeInterval = 0.08
    static let releaseDuration: TimeInterval = 0.14

    static var pressAnimation: Animation { .easeOut(duration: pressDuration) }
    static var releaseAnimation: Animation { .easeOut(duration: releaseDuration) }

    /// Applies centered `0.97` layer scaling to an AppKit view without changing `anchorPoint` or `frame`.
    static func applyLayerScale(to view: NSView, pressed: Bool, animated: Bool = true) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let active = pressed && !reduceMotion
        if !active && view.layer == nil { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let target: CATransform3D
        if active {
            let cx = view.bounds.midX
            let cy = view.bounds.midY
            var transform = CATransform3DIdentity
            transform = CATransform3DTranslate(transform, cx, cy, 0)
            transform = CATransform3DScale(transform, pressedScale, pressedScale, 1)
            transform = CATransform3DTranslate(transform, -cx, -cy, 0)
            target = transform
        } else {
            target = CATransform3DIdentity
        }
        if animated && !reduceMotion {
            let animation = CABasicAnimation(keyPath: "transform")
            animation.fromValue = layer.presentation()?.transform ?? layer.transform
            animation.toValue = target
            animation.duration = active ? pressDuration : releaseDuration
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(animation, forKey: "askyButtonPressScale")
        } else {
            layer.removeAnimation(forKey: "askyButtonPressScale")
        }
        layer.transform = target
    }
}

private struct ButtonPressScaleModifier: ViewModifier {
    let isPressed: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var active: Bool { isPressed && enabled && !reduceMotion }

    func body(content: Content) -> some View {
        content
            .scaleEffect(active ? ButtonPressFeedback.pressedScale : 1)
            .animation(
                reduceMotion ? nil : (active ? ButtonPressFeedback.pressAnimation : ButtonPressFeedback.releaseAnimation),
                value: active
            )
    }
}

#if DEBUG
extension EnvironmentValues {
    /// Unordered windows receive no system tracking. Exercise the shared hover fill in offscreen tests.
    @Entry var simulateGlassHover = false
}
#endif

/// Hover surface fill and action cursor. When `legacyOnly` is true, suppresses the flat hover
/// wash whenever native macOS 26 Liquid Glass is active (so `.interactive()` owns hover without
/// double-stacking) while preserving `kInteractionHover` on legacy/opaque fallbacks.
private struct GlassHoverFeedback<S: Shape>: ViewModifier {
    let shape: S
    var illumination: Bool
    var legacyOnly: Bool
    var followsLiquidGlassSetting: Bool
    var forceOpaque: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    #if DEBUG
    @Environment(\.simulateGlassHover) private var simulateHover
    #endif

    private var showsFlatHover: Bool {
        guard illumination, enabled else { return false }
        #if DEBUG
        if simulateHover { return true }
        #endif
        guard hovered else { return false }
        if legacyOnly {
            return !SurfaceCompatibility.usesNativeGlassControl(
                followsLiquidGlassSetting: followsLiquidGlassSetting,
                forceOpaque: forceOpaque,
                reduceTransparency: reduceTransparency,
                contrast: contrast
            )
        }
        return true
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if showsFlatHover {
                    shape.fill(InteractionHighlight.hoverFill(for: scheme))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showsFlatHover)
            .onHover { hovered = $0 }
            .background(ActionArrowCursor())
    }
}

extension View {
    /// Applies centralized `0.97` press-down scale feedback without changing color or opacity.
    func buttonPressScale(_ isPressed: Bool) -> some View {
        modifier(ButtonPressScaleModifier(isPressed: isPressed))
    }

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

    func glassHoverFeedback<S: Shape>(
        in shape: S,
        illumination: Bool = true,
        legacyOnly: Bool = false,
        followsLiquidGlassSetting: Bool = false,
        forceOpaque: Bool = false
    ) -> some View {
        modifier(GlassHoverFeedback(
            shape: shape,
            illumination: illumination,
            legacyOnly: legacyOnly,
            followsLiquidGlassSetting: followsLiquidGlassSetting,
            forceOpaque: forceOpaque
        ))
    }
}

/// Label-only button style that renders completely static while pressed (no dimming, no scale).
/// Use for rows, checkboxes, text links, cards, and input-like triggers instead of `.plain`.
struct PresslessButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

extension ButtonStyle where Self == PresslessButtonStyle {
    static var pressless: PresslessButtonStyle { PresslessButtonStyle() }
}

/// Label-only button style that applies centralized `0.97` press-down scale without dimming or recoloring.
/// Use for interactive push, pill, circle, icon, and toolbar buttons that style their own label.
struct PressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .buttonPressScale(configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressScaleButtonStyle {
    static var pressScale: PressScaleButtonStyle { PressScaleButtonStyle() }
}

/// Reports a trigger button's pressed state upward so an enclosing morphing glass container
/// can apply `.buttonPressScale(isTriggerPressed && !isPresented)` to glass and label together.
struct PressTrackingButtonStyle: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                if isPressed != pressed {
                    isPressed = pressed
                }
            }
            .onDisappear {
                if isPressed {
                    isPressed = false
                }
            }
    }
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

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            super.mouseDown(with: event)
            return
        }
        ButtonPressFeedback.applyLayerScale(to: self, pressed: true)
        super.mouseDown(with: event)
        ButtonPressFeedback.applyLayerScale(to: self, pressed: false)
    }

    func resetPointerState() {
        setHovered(false)
        ButtonPressFeedback.applyLayerScale(to: self, pressed: false, animated: false)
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
                guard let window = NSApp.window(withWindowNumber: number) else { return }
                refreshCursor(at: window.convertPoint(fromScreen: point), in: window)
            }
        }

        static func refreshCursor(at location: NSPoint, in window: NSWindow) {
            if let cursor = cursor(at: location, in: window) {
                cursor.set()
                return
            }
            guard let target = window.contentView?.hitTest(location),
                  let event = NSEvent.enterExitEvent(with: .cursorUpdate, location: location, modifierFlags: [],
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                      context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else {
                NSCursor.arrow.set()
                return
            }
            // Selectable text resolves its own insertion, link or streaming cursor in this event.
            // Keep the default for passive views whose cursorUpdate does nothing.
            if (target as? NSTextView)?.isSelectable != true { NSCursor.arrow.set() }
            target.cursorUpdate(with: event)
        }
    }
}
