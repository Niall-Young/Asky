import AppKit
import SwiftUI
import Theme

enum SettingsChoiceLayout {
    static let triggerHeight: CGFloat = 32
    static let triggerCornerRadius: CGFloat = 8
    static let menuCornerRadius = rowCornerRadius + menuPadding
    static let menuPadding: CGFloat = 6
    static let rowSpacing: CGFloat = 2
    static let rowHeight = AgentMenuLayout.rowHeight
    static let rowCornerRadius: CGFloat = 8
    static let rowHorizontalPadding: CGFloat = 10
    static let iconSize: CGFloat = 16
    static let iconSpacing: CGFloat = 8
    static let checkmarkSize: CGFloat = 12
    static let compactMinMenuWidth: CGFloat = 136
    static let searchableMinMenuWidth = AgentMenuLayout.width
    static let maxMenuWidth: CGFloat = 340
    static let maxMenuHeight: CGFloat = 320
    static let dividerHeight: CGFloat = 0.5
    static let dividerInset: CGFloat = 8
    static let edgeMargin: CGFloat = 12
    static let openAnimationDuration: TimeInterval = 0.28
    static let closeAnimationDuration: TimeInterval = 0.22
    static let openFrameDelay: TimeInterval = 0.016

    static var searchHeaderTotalHeight: CGFloat {
        SettingsSearchField.menuHeight + dividerHeight
    }

    static var openAnimation: Animation {
        .spring(response: openAnimationDuration, dampingFraction: 0.84)
    }

    static var closeAnimation: Animation {
        .spring(response: closeAnimationDuration, dampingFraction: 0.88)
    }
}

enum SettingsMenuMotion {
    case standard, quick, anchoredSelect

    var open: Animation {
        if self == .anchoredSelect { return .easeOut(duration: 0.14) }
        return self == .quick ? .spring(response: 0.16, dampingFraction: 0.92) : SettingsChoiceLayout.openAnimation
    }

    var close: Animation {
        if self == .anchoredSelect { return .easeOut(duration: 0.10) }
        return self == .quick ? .spring(response: 0.12, dampingFraction: 0.94) : SettingsChoiceLayout.closeAnimation
    }
}

/// Placement and drawing must use the same dimensions, including for menus hosted outside Settings.
struct MenuRowMetrics: Equatable {
    let minimumWidth: CGFloat
    let height: CGFloat
    let fontSize: CGFloat
    let iconSlotWidth: CGFloat
    let iconSpacing: CGFloat

    var regular = false
    var font: Font { .system(size: fontSize, weight: regular ? .regular : .medium) }
    var measurementFont: NSFont { .systemFont(ofSize: fontSize, weight: regular ? .regular : .medium) }

    static let launcher = MenuRowMetrics(
        minimumWidth: 120, height: DSLauncherSizing.fieldOption, fontSize: DSLauncherType.fieldOption.size,
        iconSlotWidth: SettingsChoiceLayout.iconSize, iconSpacing: SettingsChoiceLayout.iconSpacing, regular: true
    )

    static let settings = AgentMenuLayout.rows

    // Standalone tools keep their smaller popups independently of Settings and chat.
    static let compact = MenuRowMetrics(
        minimumWidth: 120, height: 32, fontSize: 13,
        iconSlotWidth: SettingsChoiceLayout.iconSize, iconSpacing: SettingsChoiceLayout.iconSpacing
    )
}

/// The real trigger and temporary material share one spring transaction. Clamp the
/// spring overshoot only for alpha, leaving the geometry free to bounce.
struct MenuMorphOpacity: ViewModifier, Animatable {
    enum Layer { case trigger, surface, rows }

    // A selected row can carry exactly the same text at a different origin.
    // Fade rows in the wide part of the spring and the trigger in the narrow
    // part. The material itself fades continuously across both intervals.
    static func opacity(_ layer: Layer, progress: Double) -> Double {
        let p = min(1, max(0, progress))
        let handoff = 0.68
        switch layer {
        case .surface: return p
        case .trigger:
            let t = min(1, p / handoff)
            return (1 - t * t * t).squareRoot()
        case .rows:
            let t = min(1, (1 - p) / (1 - handoff))
            return (1 - t * t).squareRoot()
        }
    }

    let layer: Layer
    nonisolated var animatableData: Double

    init(_ layer: Layer, expanded: Bool) {
        self.layer = layer
        animatableData = expanded ? 1 : 0
    }

    #if DEBUG
    static var sample: ((Layer, Double) -> Void)?
    static var willUnmount: (() -> Void)?
    #endif

    func body(content: Content) -> some View {
        let alpha = Self.opacity(layer, progress: animatableData)
        #if DEBUG
        let _ = Self.sample?(layer, alpha)
        #endif
        return content.opacity(alpha)
    }
}

/// Never draw a second trigger in the overlay. The original owns its current
/// text, intrinsic width, hover and keyboard focus throughout the handoff.
struct SettingsChoiceSurface<Menu: View>: View {
    let isExpanded: Bool
    let triggerSize: CGSize
    let menuSize: CGSize
    let alignment: Alignment
    var collapsedCornerRadius: CGFloat? = nil
    var followsLiquidGlassSetting = false
    @ViewBuilder let menu: () -> Menu
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useNativeLiquidGlass: Bool {
        SurfaceCompatibility.usesNativeGlassControl(
            followsLiquidGlassSetting: followsLiquidGlassSetting,
            reduceTransparency: reduceTransparency, contrast: contrast
        )
    }

    var body: some View {
        let size = isExpanded ? menuSize : triggerSize
        let cornerRadius = isExpanded ? SettingsChoiceLayout.menuCornerRadius : (collapsedCornerRadius ?? SettingsChoiceLayout.menuCornerRadius)
        let cornerStyle: RoundedCornerStyle = (!isExpanded && collapsedCornerRadius != nil) ? .circular : .continuous
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: cornerStyle)
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    shape
                        .fill(.clear)
                        .frame(width: size.width, height: size.height)
                        .glassEffect(.regular, in: shape)
                        .overlay(alignment: alignment) { content(size: size).clipShape(shape) }
                        .glassEffect(.identity)
                }
            } else {
                content(size: size)
                    .clipShape(shape)
                    .nativeGlassBackground(in: shape, followsLiquidGlassSetting: followsLiquidGlassSetting)
                    .legacyFloatingShadow(followsLiquidGlassSetting: followsLiquidGlassSetting)
            }
        }
        .modifier(MenuMorphOpacity(.surface, expanded: isExpanded))
        .frame(width: menuSize.width, height: menuSize.height, alignment: alignment)
    }

    private func content(size: CGSize) -> some View {
        ZStack(alignment: alignment) {
            if isExpanded {
                menu().transition(.modifier(
                    active: MenuMorphOpacity(.rows, expanded: false),
                    identity: MenuMorphOpacity(.rows, expanded: true)
                ))
            }
        }
        .frame(width: size.width, height: size.height, alignment: alignment)
    }
}

struct SettingsMenuGeometry {
    let menuRect: CGRect
    let alignment: Alignment
    let expandsUpward: Bool
    let isScrollable: Bool

    static func resolve(
        triggerRect: CGRect,
        containerSize: CGSize,
        topInset: CGFloat,
        menuWidth: CGFloat,
        naturalHeight: CGFloat,
        preferUpward: Bool = false
    ) -> SettingsMenuGeometry {
        let margin = SettingsChoiceLayout.edgeMargin
        let topLimit = max(margin, topInset + 8)
        let spaceBelow = max(triggerRect.height, containerSize.height - margin - triggerRect.minY)
        let spaceAbove = max(triggerRect.height, triggerRect.maxY - topLimit)

        let expandsUpward: Bool
        let availableHeight: CGFloat
        if preferUpward && spaceAbove >= triggerRect.height {
            expandsUpward = true
            availableHeight = spaceAbove
        } else if naturalHeight <= spaceBelow || spaceBelow >= spaceAbove {
            expandsUpward = false
            availableHeight = spaceBelow
        } else {
            expandsUpward = true
            availableHeight = spaceAbove
        }

        let maxHeight = min(availableHeight, SettingsChoiceLayout.maxMenuHeight)
        let menuHeight = max(triggerRect.height, min(naturalHeight, maxHeight))
        let isScrollable = naturalHeight > menuHeight + 0.5

        let horizontal: HorizontalAlignment
        let minX: CGFloat
        if triggerRect.maxX - menuWidth >= margin {
            horizontal = .trailing
            minX = triggerRect.maxX - menuWidth
        } else if triggerRect.minX + menuWidth <= containerSize.width - margin {
            horizontal = .leading
            minX = triggerRect.minX
        } else {
            horizontal = .trailing
            minX = max(margin, min(containerSize.width - margin - menuWidth, triggerRect.maxX - menuWidth))
        }

        let vertical: VerticalAlignment = expandsUpward ? .bottom : .top
        let rawMinY = expandsUpward ? (triggerRect.maxY - menuHeight) : triggerRect.minY
        let minY = max(topLimit, min(containerSize.height - margin - menuHeight, rawMinY))

        return SettingsMenuGeometry(
            menuRect: CGRect(x: round(minX), y: round(minY), width: ceil(menuWidth), height: ceil(menuHeight)),
            alignment: Alignment(horizontal: horizontal, vertical: vertical),
            expandsUpward: expandsUpward,
            isScrollable: isScrollable
        )
    }
}

extension NSView {
    /// NSGlassEffectView composites only children of its content holder.
    var choiceOverlayContainer: NSView {
        if #available(macOS 26, *), let glass = self as? GlassSurfaceView {
            return glass.overlayContainerView
        }
        return self
    }

    @MainActor
    func resolveSettingsMenuWindowPlacement() -> (window: NSWindow, contentView: NSView, rect: CGRect, topInset: CGFloat)? {
        guard let window, let contentView = window.contentView else { return nil }
        let inWindow = convert(bounds, to: nil)
        let inContent = contentView.convert(inWindow, from: nil)
        let swiftUIRect = contentView.isFlipped
            ? inContent
            : CGRect(x: inContent.minX, y: contentView.bounds.height - inContent.maxY, width: inContent.width, height: inContent.height)
        let layoutTopInset = max(0, contentView.bounds.height - window.contentLayoutRect.maxY)
        return (window, contentView, swiftUIRect, max(layoutTopInset, contentView.safeAreaInsets.top))
    }

    @MainActor
    func containsSettingsMenuWindowPoint(_ pointInWindow: NSPoint, menuRect: CGRect) -> Bool {
        let local = convert(pointInWindow, from: nil)
        let swiftUIPoint = isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
        return menuRect.contains(swiftUIPoint)
    }

    @MainActor
    func containsSettingsMenuSuperviewPoint(_ point: NSPoint, menuRect: CGRect) -> Bool {
        let local = convert(point, from: superview)
        let swiftUIPoint = isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
        return menuRect.contains(swiftUIPoint)
    }
}

@MainActor
final class SettingsMenuSessionController<Overlay: NSView> {
    @MainActor
    final class Session {
        let id: UUID
        weak var window: NSWindow?
        var panel: FormPopoverPanel?
        weak var returnFocus: SettingsChoiceAnchorView?
        let overlay: Overlay
        let motion: SettingsMenuMotion
        let backdropCursor = ActionArrowCursor.CursorView()
        let isClosing: () -> Bool
        let setClosing: (Bool) -> Void
        let setExpanded: (Bool) -> Void
        let containsWindowPoint: (NSPoint) -> Bool
        let isScrollable: () -> Bool
        let shouldIgnoreKeyDown: () -> Bool
        let onMoveHighlight: (Int) -> Void
        var onSubmenuKey: ((UInt16) -> Bool)?
        let onConfirm: (Bool) -> Bool
        let onDismissed: () -> Void
        var monitor: Any?
        var observers: [NSObjectProtocol] = []

        init(
            id: UUID,
            window: NSWindow,
            overlay: Overlay,
            motion: SettingsMenuMotion = .standard,
            isClosing: @escaping () -> Bool,
            setClosing: @escaping (Bool) -> Void,
            setExpanded: @escaping (Bool) -> Void,
            containsWindowPoint: @escaping (NSPoint) -> Bool,
            isScrollable: @escaping () -> Bool,
            shouldIgnoreKeyDown: @escaping () -> Bool,
            onMoveHighlight: @escaping (Int) -> Void,
            onConfirm: @escaping (Bool) -> Bool,
            onDismissed: @escaping () -> Void
        ) {
            self.id = id
            self.window = window
            self.overlay = overlay
            self.motion = motion
            self.isClosing = isClosing
            self.setClosing = setClosing
            self.setExpanded = setExpanded
            self.containsWindowPoint = containsWindowPoint
            self.isScrollable = isScrollable
            self.shouldIgnoreKeyDown = shouldIgnoreKeyDown
            self.onMoveHighlight = onMoveHighlight
            self.onConfirm = onConfirm
            self.onDismissed = onDismissed
        }
    }

    private(set) var activeSession: Session?

    var activeOverlay: Overlay? { activeSession?.overlay }

    func isActive(sessionID: UUID) -> Bool { activeSession?.id == sessionID }

    func mount(session: Session, in contentView: NSView, onOpenChanged: @escaping (Bool) -> Void) {
        if session.motion == .anchoredSelect, let window = session.window { SelectSessions.begin(in: window) }
        let overlay = session.overlay
        overlay.frame = contentView.bounds
        overlay.autoresizingMask = [.width, .height]
        // Keep the dismissal area above the dialog's editors and below the menu's
        // search field, independent of SwiftUI's material-specific subview order.
        session.backdropCursor.frame = contentView.bounds
        session.backdropCursor.autoresizingMask = [.width, .height]
        contentView.addSubview(overlay, positioned: .above, relativeTo: nil)
        contentView.addSubview(session.backdropCursor, positioned: .below, relativeTo: overlay)
        if session.motion == .quick {
            // Establish the collapsed glass geometry without flushing the whole window.
            overlay.layoutSubtreeIfNeeded()
        } else {
            contentView.layoutSubtreeIfNeeded()
            overlay.displayIfNeeded()
            CATransaction.flush()
        }

        activeSession = session
        onOpenChanged(true)
        installMonitors(for: session)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            session.setExpanded(true)
        } else {
            let sessionID = session.id
            let delay = session.motion == .standard ? SettingsChoiceLayout.openFrameDelay : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.activeSession?.id == sessionID, !session.isClosing() else { return }
                withAnimation(session.motion.open) {
                    session.setExpanded(true)
                }
            }
        }
    }

    func dismiss(sessionID: UUID? = nil, animated: Bool, restoringKeyboardFocus: Bool = false) {
        guard let session = activeSession else { return }
        if let sessionID, session.id != sessionID { return }
        if session.isClosing() {
            if !animated { teardownImmediately() }
            return
        }

        // Window close, resize and deactivation must still interrupt a contraction.
        removeEventMonitor(for: session)
        session.panel?.ignoresMouseEvents = true
        if let anchor = session.returnFocus, anchor.window === session.window {
            anchor.finishMenu(restoringKeyboardFocus: restoringKeyboardFocus)
        }
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !shouldAnimate {
            teardownImmediately()
            return
        }

        let closingID = session.id
        session.setClosing(true)
        withAnimation(session.motion.close, completionCriteria: .removed) {
            session.setExpanded(false)
        } completion: { [weak self] in
            guard let self, let current = self.activeSession,
                  current.id == closingID, current.isClosing() else { return }
            #if DEBUG
            if current.motion == .anchoredSelect { SelectTransition.willUnmount?(closingID) }
            else { MenuMorphOpacity.willUnmount?() }
            #endif
            self.teardownImmediately()
        }
    }

    func teardownImmediately() {
        guard let session = activeSession else { return }
        activeSession = nil
        removeMonitors(for: session)
        if !session.isClosing() { session.setExpanded(false) }
        session.overlay.removeFromSuperview()
        session.backdropCursor.removeFromSuperview()
        session.panel?.detach()
        session.onDismissed()
    }

    private func installMonitors(for session: Session) {
        let sessionID = session.id
        let center = NotificationCenter.default
        if let window = session.window {
            var names: [Notification.Name] = [
                NSWindow.didResignKeyNotification,
                NSWindow.willCloseNotification,
                NSWindow.didResizeNotification,
            ]
            if session.motion == .anchoredSelect {
                names += [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification, SelectSessions.willOpen]
            }
            session.observers = names.map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        if name == NSWindow.didResignKeyNotification,
                           ScreenshotSelectionOverlaySession.isOverlayVisible {
                            return
                        }
                        self?.dismiss(sessionID: sessionID, animated: false)
                    }
                }
            }
        }

        if session.motion == .anchoredSelect, let clip = session.returnFocus?.enclosingScrollView?.contentView {
            let initialBounds = clip.bounds
            session.observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification,
                                                       object: clip, queue: .main) { [weak self, weak clip] _ in
                MainActor.assumeIsolated {
                    guard clip?.bounds != initialBounds, self?.activeSession?.isClosing() == false else { return }
                    self?.dismiss(sessionID: sessionID, animated: false)
                }
            })
        }
        session.monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            let consumed: Bool = MainActor.assumeIsolated {
                guard let self, let current = self.activeSession, current.id == sessionID,
                      !current.isClosing(),
                      !ScreenshotSelectionOverlaySession.isOverlayVisible else { return false }
                // A nonactivating child panel can host the menu while its parent keeps keyboard focus.
                let sameWindow = event.window != nil && event.window === current.window
                let inOverlayWindow = event.window != nil && event.window === current.overlay.window

                switch event.type {
                case .leftMouseDown, .rightMouseDown:
                    if inOverlayWindow && current.containsWindowPoint(event.locationInWindow) { return false }
                    // A Select closes before dispatch so the original click can operate the next control.
                    let consume: Bool
                    if current.motion == .anchoredSelect {
                        consume = sameWindow && current.returnFocus.map {
                            $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
                        } == true
                    } else {
                        consume = current.returnFocus == nil && (sameWindow || inOverlayWindow)
                    }
                    #if DEBUG
                    if current.motion == .anchoredSelect { SelectTransition.sampleDismissal?(sessionID, consume) }
                    #endif
                    self.dismiss(sessionID: sessionID, animated: true)
                    return consume

                case .scrollWheel:
                    if inOverlayWindow && current.containsWindowPoint(event.locationInWindow) {
                        return !current.isScrollable()
                    }
                    self.dismiss(sessionID: sessionID, animated: true)
                    return false

                case .keyDown:
                    guard sameWindow || event.window == nil else { return false }
                    if let panel = current.panel, (panel.firstResponder as? NSTextView)?.hasMarkedText() == true ||
                        event.modifierFlags.contains(.command) {
                        return panel.editSearch(event)
                    }
                    if current.shouldIgnoreKeyDown() { return false }
                    if current.motion == .anchoredSelect && event.modifierFlags.contains(.command) { return false }
                    if current.onSubmenuKey?(event.keyCode) == true { return true }
                    switch event.keyCode {
                    case 53, 48: // Escape, Tab
                        self.dismiss(sessionID: sessionID, animated: true, restoringKeyboardFocus: true)
                        return true
                    case 126: // Up arrow
                        current.onMoveHighlight(-1)
                        return true
                    case 125: // Down arrow
                        current.onMoveHighlight(1)
                        return true
                    case 36, 76: // Return, Keypad Enter
                        return current.onConfirm(false)
                    case 49: // Space
                        return current.onConfirm(true)
                    default:
                        return current.panel?.editSearch(event) == true
                    }

                default:
                    return false
                }
            }
            return consumed ? nil : event
        }
    }

    private func removeEventMonitor(for session: Session) {
        if let monitor = session.monitor {
            NSEvent.removeMonitor(monitor)
            session.monitor = nil
        }
    }

    private func removeMonitors(for session: Session) {
        removeEventMonitor(for: session)
        let center = NotificationCenter.default
        for observer in session.observers {
            center.removeObserver(observer)
        }
        session.observers = []
    }
}
