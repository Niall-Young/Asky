import AppKit
import ObjectiveC
import QuartzCore
import SwiftUI
import Theme

/// The AI and Notes workspaces share a circular AppKit mask and matching SwiftUI rim.
/// A continuous curve has a different silhouette even at the same nominal radius.
enum FrostedWindowChrome {
    static let radius = DSRadius.window
    static let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
    static let inset = DSAISizing.chromeInset
    static let controlSize = DSAISizing.headerControl
    static let actionWidth = DSAISizing.headerAction
    static let iconSize: CGFloat = 20
    static let menuShape = RoundedRectangle(cornerRadius: controlSize / 2, style: .continuous)

    @MainActor
    static func makeSurface<Content: View>(_ host: NSHostingView<Content>, size: NSSize) -> NSView {
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        return WindowSurface.frostedContentView(host, cornerRadius: radius, circular: true)
    }

    @MainActor
    static func install<Content: View>(_ host: NSHostingView<Content>, in window: NSWindow) {
        let surface = makeSurface(host, size: window.contentLayoutRect.size)
        window.contentView = surface
        // Only after attachment can updateCorners clip the containing AppKit frame too.
        updateCorners(of: surface)
    }

    @MainActor
    static func makeAction(target: AnyObject, action: Selector, width: CGFloat = actionWidth) -> GlassPointerButton {
        let button = GlassPointerButton(title: "", target: target, action: action)
        button.setButtonType(.momentaryPushIn)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: controlSize)
        ])
        return button
    }

    @MainActor
    static func updateCorners(of surface: NSView) {
        WindowSurface.updateCorners(of: surface, radius: radius, circular: true)
    }
}

/// Surface geometry and active-tint settings preserved when a window swaps
/// between native Liquid Glass and the legacy material container at runtime.
struct WindowSurfaceConfiguration {
    var nativeCornerRadius: CGFloat
    var legacyCornerRadius: CGFloat
    var circular: Bool
    var matchesActiveAppearance: Bool = false
    var scope: GlassScope = .window
    var glassOverride: Bool?

    @MainActor var usesNativeGlass: Bool {
        WindowSurface.usesNativeGlass(for: scope, override: glassOverride)
    }

    func radius(forNativeGlass nativeGlass: Bool) -> CGFloat {
        nativeGlass ? nativeCornerRadius : legacyCornerRadius
    }

    mutating func update(radius: CGFloat, circular: Bool, forNativeGlass nativeGlass: Bool) {
        if nativeCornerRadius == legacyCornerRadius {
            nativeCornerRadius = radius
            legacyCornerRadius = radius
        } else if nativeGlass {
            nativeCornerRadius = radius
        } else {
            legacyCornerRadius = radius
        }
        self.circular = circular
    }
}

/// Spotlight-style floating surfaces: each window frame is exactly one
/// surface, AppKit's own glass view fills it and the window server draws the
/// shadow from that shape. Nothing transparent surrounds the glass, so there
/// is no envelope for the shadow to trace and nothing drawn behind the glass.
@MainActor
enum WindowSurface {
    static let materialDidChangeNotification = Notification.Name("AskyWindowSurfaceMaterialDidChange")

    private final class WeakWindow {
        weak var window: NSWindow?
        init(_ window: NSWindow) { self.window = window }
    }

    private static var trackedWindows: [WeakWindow] = []
    private static var accessibilityObserver: NSObjectProtocol?

    /// AppKit hosts the glass on macOS 26 with Liquid Glass on and no
    /// accessibility override; otherwise SwiftUI draws the fallback surface.
    static var usesNativeGlass: Bool {
        usesNativeGlass(for: .window)
    }

    static func usesNativeGlass(for scope: GlassScope, override: Bool? = nil) -> Bool {
        guard scope.allowsGlass(override: override) else { return false }
        let workspace = NSWorkspace.shared
        return !workspace.accessibilityDisplayShouldReduceTransparency
            && !workspace.accessibilityDisplayShouldIncreaseContrast
    }

    static func register(_ window: NSWindow) {
        installAccessibilityObserverIfNeeded()
        trackedWindows.removeAll { $0.window == nil }
        if !trackedWindows.contains(where: { $0.window === window }) {
            trackedWindows.append(WeakWindow(window))
        }
    }

    private static func installAccessibilityObserverIfNeeded() {
        guard accessibilityObserver == nil else { return }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                WindowSurface.reconcileAllWindows()
            }
        }
    }

    /// Full-size content, native title bars and sheet dimmers share this ancestor.
    static func clipFrame(_ frameView: NSView, radius: CGFloat, circular: Bool) {
        frameView.wantsLayer = true
        frameView.layer?.cornerRadius = radius
        frameView.layer?.cornerCurve = circular ? .circular : .continuous
        frameView.layer?.masksToBounds = true
    }

    static func updateCorners(of view: NSView, radius: CGFloat, circular: Bool) {
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = circular ? .circular : .continuous
        if let window = view.window, !window.styleMask.contains(.titled),
           window.contentView === view, let frameView = view.superview {
            clipFrame(frameView, radius: radius, circular: circular)
        }
        if #available(macOS 26, *), let glass = view as? GlassSurfaceView {
            glass.updateCorners(radius: radius, circular: circular)
        } else if let legacy = view as? LegacySurfaceContainerView {
            legacy.updateCorners(radius: radius, circular: circular)
        } else if let solid = view as? SolidSurfaceContainerView {
            solid.updateCorners(radius: radius, circular: circular)
            view.window?.invalidateShadow()
            return
        } else if let frosted = view as? FrostedSurfaceContainerView {
            frosted.updateCorners(radius: radius, circular: circular)
            view.window?.invalidateShadow()
            return
        }
        if !usesNativeGlass {
            view.window?.invalidateShadow()
        }
    }

    /// Wraps `content` in the window-filling glass view when it applies.
    /// Both views are clipped to the rounded shape: the glass leaves faint
    /// alpha in the window corners, and the window server derives the shadow
    /// from any nonzero alpha, which shows as a square dark corner.
    static func glassContentView(
        _ content: NSView,
        cornerRadius: CGFloat,
        legacyCornerRadius: CGFloat? = nil,
        scope: GlassScope = .window,
        glassOverride: Bool? = nil
    ) -> NSView {
        let config = WindowSurfaceConfiguration(
            nativeCornerRadius: cornerRadius,
            legacyCornerRadius: legacyCornerRadius ?? cornerRadius,
            circular: false, scope: scope, glassOverride: glassOverride
        )
        let usesNativeGlass = config.usesNativeGlass
        let effectiveRadius = config.radius(forNativeGlass: usesNativeGlass)
        content.wantsLayer = true
        content.layer?.cornerRadius = effectiveRadius
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        if #available(macOS 26, *), usesNativeGlass {
            let glass = GlassSurfaceView(frame: content.frame)
            // All window backgrounds share the search shell's untinted native material.
            glass.autoresizingMask = [.width, .height]
            glass.style = .regular
            glass.tintColor = nil
            glass.cornerRadius = effectiveRadius
            glass.surfaceConfig = config
            glass.install(content, cornerRadius: effectiveRadius)
            glass.wantsLayer = true
            glass.layer?.cornerRadius = effectiveRadius
            glass.layer?.cornerCurve = .continuous
            glass.layer?.masksToBounds = true
            return glass
        }
        let container = LegacySurfaceContainerView(frame: content.frame)
        container.surfaceConfig = config
        container.install(content, cornerRadius: effectiveRadius)
        return container
    }

    /// Wraps `content` in a non-glass rounded container for solid-canvas workspaces
    /// (such as AI chat), keeping modal overlays above SwiftUI platform subviews and
    /// clipping the borderless window shadow cleanly without ever swapping to Liquid Glass.
    static func solidContentView(
        _ content: NSView,
        cornerRadius: CGFloat,
        circular: Bool = false
    ) -> NSView {
        let curve: CALayerCornerCurve = circular ? .circular : .continuous
        content.wantsLayer = true
        content.layer?.cornerRadius = cornerRadius
        content.layer?.cornerCurve = curve
        content.layer?.masksToBounds = true
        let container = SolidSurfaceContainerView(frame: content.frame)
        container.install(content, cornerRadius: cornerRadius, circular: circular)
        return container
    }

    /// Wraps `content` in a high-frost, high-contrast translucent workspace container
    /// (AI chat and Notepad) backed by an active `.hudWindow` behind-window blur and
    /// a dense neutral wash, without ever swapping to clear Liquid Glass.
    static func frostedContentView(
        _ content: NSView,
        cornerRadius: CGFloat,
        circular: Bool = false
    ) -> NSView {
        let curve: CALayerCornerCurve = circular ? .circular : .continuous
        content.wantsLayer = true
        content.layer?.cornerRadius = cornerRadius
        content.layer?.cornerCurve = curve
        content.layer?.masksToBounds = true
        let container = FrostedSurfaceContainerView(frame: content.frame)
        container.install(content, cornerRadius: cornerRadius, circular: circular)
        return container
    }

    /// Reconciles `window`'s AppKit surface container with the current Liquid Glass /
    /// accessibility state while preserving the hosted content view, overlays, and focus.
    static func reconcile(_ window: NSWindow) {
        guard let current = window.contentView else { return }
        if let frosted = current as? FrostedSurfaceContainerView {
            frosted.reconcileAppearance()
            return
        }
        let hostedContent: NSView?
        let config: WindowSurfaceConfiguration
        let overlays: [NSView]
        if #available(macOS 26, *), let glass = current as? GlassSurfaceView {
            guard !glass.surfaceConfig.usesNativeGlass else { return }
            hostedContent = glass.hostedContent
            config = glass.surfaceConfig
            overlays = glass.extraOverlaySubviews
        } else if let legacy = current as? LegacySurfaceContainerView {
            if !legacy.surfaceConfig.usesNativeGlass {
                legacy.reconcileAppearance()
                return
            }
            hostedContent = legacy.hostedContent
            config = legacy.surfaceConfig
            overlays = legacy.extraOverlaySubviews
        } else {
            return
        }

        guard let content = hostedContent else { return }
        let surfaceSize = current.bounds.size
        let savedResponder: NSView? = {
            guard let responderView = window.firstResponder as? NSView else { return nil }
            if let editor = responderView as? NSTextView, editor.isFieldEditor,
               let delegateView = editor.delegate as? NSView, delegateView.isDescendant(of: content) {
                return delegateView
            }
            return responderView.isDescendant(of: content) ? responderView : nil
        }()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        for overlay in overlays {
            overlay.removeFromSuperview()
        }
        content.removeFromSuperview()
        content.frame = NSRect(origin: .zero, size: surfaceSize)

        let replacement = glassContentView(
            content,
            cornerRadius: config.nativeCornerRadius,
            legacyCornerRadius: config.legacyCornerRadius,
            scope: config.scope, glassOverride: config.glassOverride
        )
        replacement.frame = NSRect(origin: .zero, size: surfaceSize)
        if #available(macOS 26, *), let glass = replacement as? GlassSurfaceView {
            glass.surfaceConfig = config
            glass.matchesActiveAppearance = config.matchesActiveAppearance
            for overlay in overlays {
                overlay.frame = glass.overlayContainerView.bounds
                glass.overlayContainerView.addSubview(overlay)
            }
        } else if let legacy = replacement as? LegacySurfaceContainerView {
            legacy.surfaceConfig = config
            for overlay in overlays {
                overlay.frame = legacy.bounds
                legacy.addSubview(overlay)
            }
        }

        window.contentView = replacement
        (window as? SurfacePanel)?.applyLockedKeyAppearance()
        updateCorners(
            of: replacement,
            radius: config.radius(forNativeGlass: config.usesNativeGlass),
            circular: config.circular
        )
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        if let savedResponder, savedResponder.window === window, window.firstResponder !== savedResponder {
            window.makeFirstResponder(savedResponder)
        }
        window.invalidateShadow()
        if window.isVisible {
            window.displayIfNeeded()
        }
    }

    static func reconcileAllWindows() {
        trackedWindows.removeAll { $0.window == nil }
        var seen = Set<ObjectIdentifier>()
        var windows: [NSWindow] = []
        for entry in trackedWindows {
            if let window = entry.window, seen.insert(ObjectIdentifier(window)).inserted {
                windows.append(window)
            }
        }
        if let appWindows = NSApp?.windows {
            for window in appWindows where seen.insert(ObjectIdentifier(window)).inserted {
                windows.append(window)
            }
        }
        for window in windows {
            reconcile(window)
        }
        NotificationCenter.default.post(name: materialDidChangeNotification, object: nil)
    }
}

/// Container for solid-canvas windows (AI chat) that never swaps into Liquid Glass
/// when appearance or accessibility material settings change.
/// Paints its clipped backing layer with the opaque canvas color so borderless
/// transparent windows keep WindowServer hit-testing solid across the full rounded
/// shape (including the top/bottom corner-radius bands where SwiftUI-only fills
/// would otherwise become click-through).
final class SolidSurfaceContainerView: NSView {
    private(set) weak var hostedContent: NSView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackgroundColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackgroundColor()
    }

    func install(_ content: NSView, cornerRadius: CGFloat, circular: Bool) {
        let curve: CALayerCornerCurve = circular ? .circular : .continuous
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = curve
        layer?.masksToBounds = true
        updateBackgroundColor()
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        hostedContent = content
    }

    func updateCorners(radius: CGFloat, circular: Bool) {
        let curve: CALayerCornerCurve = circular ? .circular : .continuous
        layer?.cornerRadius = radius
        layer?.cornerCurve = curve
        layer?.masksToBounds = true
        updateBackgroundColor()
        if let hostedContent {
            hostedContent.wantsLayer = true
            hostedContent.layer?.cornerRadius = radius
            hostedContent.layer?.cornerCurve = curve
            hostedContent.layer?.masksToBounds = true
        }
    }

    private func updateBackgroundColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = SolidWindowPalette.windowBackgroundNSColor(isDark: isDark).cgColor
    }
}

/// Container for Raycast-style high-frost translucent workspaces (AI chat and Notepad).
/// Layers an active behind-window `.hudWindow` blur underneath a high-opacity neutral
/// wash so underlying desktop content melts into a soft frosted glow while preserving
/// high text contrast. Falls back to an opaque solid backing when Reduce Transparency
/// or Increase Contrast is enabled, and never swaps to clear Liquid Glass.
final class FrostedSurfaceContainerView: NSView {
    let effectView = NSVisualEffectView(frame: .zero)
    let washView = NSView(frame: .zero)
    private(set) weak var hostedContent: NSView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            WindowSurface.register(window)
        }
        reconcileAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        reconcileAppearance()
    }

    func install(_ content: NSView, cornerRadius: CGFloat, circular: Bool) {
        let curve: CALayerCornerCurve = circular ? .circular : .continuous
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = curve
        layer?.masksToBounds = true

        effectView.frame = bounds
        effectView.autoresizingMask = [.width, .height]
        effectView.material = SolidWindowPalette.frostedBackdropMaterial
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = cornerRadius
        effectView.layer?.cornerCurve = curve
        effectView.layer?.masksToBounds = true
        addSubview(effectView)

        washView.frame = bounds
        washView.autoresizingMask = [.width, .height]
        washView.wantsLayer = true
        washView.layer?.cornerRadius = cornerRadius
        washView.layer?.cornerCurve = curve
        washView.layer?.masksToBounds = true
        addSubview(washView)

        reconcileAppearance()

        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        hostedContent = content
    }

    func updateCorners(radius: CGFloat, circular: Bool) {
        let curve: CALayerCornerCurve = circular ? .circular : .continuous
        let roundedViews: [NSView?] = [self, effectView, washView, hostedContent]
        for view in roundedViews.compactMap({ $0 }) {
            view.wantsLayer = true
            view.layer?.cornerRadius = radius
            view.layer?.cornerCurve = curve
            view.layer?.masksToBounds = true
        }
        reconcileAppearance()
    }

    func reconcileAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let workspace = NSWorkspace.shared
        let opaque = workspace.accessibilityDisplayShouldReduceTransparency
            || workspace.accessibilityDisplayShouldIncreaseContrast
        effectView.isHidden = opaque
        let washColor = opaque
            ? SolidWindowPalette.windowBackgroundNSColor(isDark: isDark)
            : SolidWindowPalette.frostedWindowWashNSColor(isDark: isDark)
        washView.layer?.backgroundColor = washColor.cgColor
        layer?.backgroundColor = opaque ? washColor.cgColor : nil
    }
}

/// Container for pre-26 / Liquid-Glass-off surfaces so `window.contentView` is never a bare
/// `NSHostingView` (keeping modal overlays mounted above dynamic SwiftUI platform subviews)
/// and always paints the shared behind-window frosted blur + neutral wash (or opaque fallback),
/// preventing any `WindowSurface.glassContentView` window from ever degrading to transparent.
final class LegacySurfaceContainerView: NSView {
    let effectView = NSVisualEffectView(frame: .zero)
    let washView = NSView(frame: .zero)
    private(set) weak var hostedContent: NSView?
    var surfaceConfig = WindowSurfaceConfiguration(nativeCornerRadius: 0, legacyCornerRadius: 0, circular: false)

    var extraOverlaySubviews: [NSView] {
        subviews.filter { $0 !== effectView && $0 !== washView && $0 !== hostedContent }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            WindowSurface.register(window)
        }
        reconcileAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        reconcileAppearance()
    }

    func install(_ content: NSView, cornerRadius: CGFloat) {
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        effectView.frame = bounds
        effectView.autoresizingMask = [.width, .height]
        effectView.material = SolidWindowPalette.frostedBackdropMaterial
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = cornerRadius
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.masksToBounds = true
        addSubview(effectView)

        washView.frame = bounds
        washView.autoresizingMask = [.width, .height]
        washView.wantsLayer = true
        washView.layer?.cornerRadius = cornerRadius
        washView.layer?.cornerCurve = .continuous
        washView.layer?.masksToBounds = true
        addSubview(washView)

        reconcileAppearance()

        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        hostedContent = content
    }

    func updateCorners(radius: CGFloat, circular: Bool) {
        surfaceConfig.update(radius: radius, circular: circular, forNativeGlass: false)
        let curve: CALayerCornerCurve = circular ? .circular : .continuous
        let roundedViews: [NSView?] = [self, effectView, washView, hostedContent]
        for view in roundedViews.compactMap({ $0 }) {
            view.wantsLayer = true
            view.layer?.cornerRadius = radius
            view.layer?.cornerCurve = curve
            view.layer?.masksToBounds = true
        }
        reconcileAppearance()
    }

    func reconcileAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let workspace = NSWorkspace.shared
        let opaque = workspace.accessibilityDisplayShouldReduceTransparency
            || workspace.accessibilityDisplayShouldIncreaseContrast
        effectView.isHidden = opaque
        let washColor = opaque
            ? SolidWindowPalette.windowBackgroundNSColor(isDark: isDark)
            : SolidWindowPalette.frostedWindowWashNSColor(isDark: isDark)
        washView.layer?.backgroundColor = washColor.cgColor
        layer?.backgroundColor = opaque ? washColor.cgColor : nil
    }
}

/// System glass in a non-key window renders with the dimmer inactive
/// material. Child menu surfaces can never be key, so
/// next to the key shell they read as a darker material even over the same
/// backdrop. `matchesActiveAppearance` restores the highlight the system adds
/// to the active window's glass.
@available(macOS 26, *)
final class GlassSurfaceView: NSGlassEffectView {
    private let inactiveTint = InactiveGlassTintView(frame: .zero)
    private let wrapper = NSView(frame: .zero)
    private(set) weak var hostedContent: NSView?
    var surfaceConfig = WindowSurfaceConfiguration(nativeCornerRadius: 0, legacyCornerRadius: 0, circular: false)

    var overlayContainerView: NSView { wrapper }

    var extraOverlaySubviews: [NSView] {
        wrapper.subviews.filter { $0 !== inactiveTint && $0 !== hostedContent }
    }

    var matchesActiveAppearance = false {
        didSet {
            surfaceConfig.matchesActiveAppearance = matchesActiveAppearance
            inactiveTint.isHidden = !matchesActiveAppearance
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            WindowSurface.register(window)
        }
    }

    func updateCorners(radius: CGFloat, circular: Bool) {
        surfaceConfig.update(radius: radius, circular: circular, forNativeGlass: true)
        cornerRadius = radius
        let curve: CALayerCornerCurve = circular ? .circular : .continuous
        let layers: [NSView?] = [self, wrapper, hostedContent]
        for view in layers.compactMap({ $0 }) {
            view.layer?.cornerRadius = radius
            view.layer?.cornerCurve = curve
        }
        inactiveTint.cornerRadius = radius
    }

    func install(_ content: NSView, cornerRadius: CGFloat) {
        wrapper.frame = bounds
        wrapper.autoresizingMask = [.width, .height]
        wrapper.wantsLayer = true
        wrapper.layer?.cornerRadius = cornerRadius
        wrapper.layer?.cornerCurve = .continuous
        wrapper.layer?.masksToBounds = true
        inactiveTint.frame = wrapper.bounds
        inactiveTint.autoresizingMask = [.width, .height]
        inactiveTint.cornerRadius = cornerRadius
        inactiveTint.isHidden = !matchesActiveAppearance
        wrapper.addSubview(inactiveTint)
        content.frame = wrapper.bounds
        content.autoresizingMask = [.width, .height]
        wrapper.addSubview(content)
        hostedContent = content
        contentView = wrapper
    }
}

/// The measured lift between inactive and active light glass over a bright
/// backdrop. `.plusLighter` adds the layer instead of compositing it, which is
/// the only way to brighten the glass next to white without washing it out.
private struct AdditiveWhiteLift: View {
    var body: some View {
        Color.white.opacity(0.05).blendMode(.plusLighter)
    }
}

/// Hosts the additive fill without taking clicks from the button above it.
private final class PassiveHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Sits between the glass and its content and redraws what the active
/// material has over the inactive one: a uniform fill lift plus the specular
/// rim, which is strongest on the horizontal edges and faint on the sides.
/// The alphas are measured from screenshots of active vs inactive glass.
///
/// The light fill is additive rather than a translucent white layer. Over a
/// bright backdrop the inactive material is about 12 levels darker than the
/// active one; a normal white overlay saturates near white and adds nothing,
/// while an additive layer lifts one constant amount. Dark mode keeps the
/// alpha fill, which tracks the darker material.
private final class InactiveGlassTintView: NSView {
    var cornerRadius: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    private let lightFill = PassiveHostingView(rootView: AdditiveWhiteLift())

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        lightFill.frame = bounds
        lightFill.autoresizingMask = [.width, .height]
        addSubview(lightFill)
        updateFill()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Decoration only: never steal clicks from the button above it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func updateFill() {
        // The additive layer replaces the alpha fill over bright backdrops.
        lightFill.isHidden = isDark
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              bounds.width > 0, bounds.height > 0 else { return }
        let dark = isDark
        if dark {
            // Uniform difference between the active and inactive materials.
            ctx.setFillColor(white(0.05))
            ctx.fill(bounds)
        }
        // Rim bands: centre inset, width and edge alpha of each ring.
        let bands: [(inset: CGFloat, width: CGFloat, alpha: CGFloat)] = dark
            ? [(0.5, 1, 0.24), (1.5, 1, 0.055), (3.25, 2.5, 0.022)]
            : [(0.5, 1, 0.40), (1.5, 1, 0.085), (3.25, 2.5, 0.035)]
        for band in bands {
            let radius = max(0, cornerRadius - band.inset)
            let rect = bounds.insetBy(dx: band.inset, dy: band.inset)
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius,
                               transform: nil))
            ctx.setLineWidth(band.width)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            // Top and bottom edges carry the highlight; the vertical sides
            // fade towards the middle.
            let stops: [(location: CGFloat, scale: CGFloat)] =
                [(0, 1), (0.20, 0.45), (0.35, 0.10), (0.65, 0.10), (0.80, 0.45), (1, 1)]
            let colors = stops.map { white(band.alpha * $0.scale) }
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                         colors: colors as CFArray,
                                         locations: stops.map(\.location)) {
                ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: bounds.maxY),
                                       end: CGPoint(x: 0, y: bounds.minY), options: [])
            }
            ctx.restoreGState()
        }
    }

    private func white(_ alpha: CGFloat) -> CGColor {
        NSColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha).cgColor
    }
}

private struct WindowSurfaceBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    let scope: GlassScope
    @Environment(\.dsGlassOverride) private var glassOverride
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    private var usesNativeGlass: Bool {
        let _ = (reduceTransparency, contrast)
        return WindowSurface.usesNativeGlass(for: scope, override: glassOverride)
    }

    private var opaque: Bool { reduceTransparency || contrast == .increased }

    func body(content: Content) -> some View {
        // Keep `content`'s structural identity stable across live Liquid Glass /
        // accessibility toggles so hosted editors and scroll views are never rebuilt.
        // `LegacySurfaceContainerView` supplies the AppKit behind-window blur + neutral wash
        // (or opaque accessibility backing); SwiftUI adds the matching hairline edge stroke.
        content
            .overlay {
                if !usesNativeGlass {
                    shape.strokeBorder(
                        SolidWindowPalette.frostedWindowBorder(scheme, contrast: opaque ? .increased : contrast),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}

/// Solid surface palette for persistent workspaces (AI chat and Settings) where
/// the canvas stays opaque for legibility while floating chrome remains Liquid Glass.
/// All neutral surface tones use pure achromatic grays (R == G == B) so warm accent
/// colors (such as yellow, orange, and red) remain harmonious against the canvas.
enum SolidWindowPalette {
    private static func gray(_ level: UInt8, alpha: Double = 1) -> Color {
        let value = Double(level) / 255
        return Color(.sRGB, red: value, green: value, blue: value, opacity: alpha)
    }

    private static func srgb(_ hex: UInt32, alpha: Double = 1) -> Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }

    /// Primary window canvas for AI chat: soft off-white (#FCFCFC) in light mode, lifted neutral dark gray (#1C1C1C) in dark mode.
    static func windowBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x1C) : gray(0xFC)
    }

    /// AppKit counterpart for `SolidSurfaceContainerView`'s backing layer so WindowServer hit-testing covers the full rounded surface.
    static func windowBackgroundNSColor(isDark: Bool) -> NSColor {
        let value: CGFloat = CGFloat(isDark ? 0x1C : 0xFC) / 255
        return NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
    }

    /// Shared AppKit behind-window blur material for all frosted translucent surfaces
    /// (AI chat, Notepad, Settings sidebar, and every floating window when Liquid Glass is off).
    static let frostedBackdropMaterial: NSVisualEffectView.Material = .hudWindow

    /// Balanced neutral wash layered over `frostedBackdropMaterial` behind-window blur:
    /// lets the blurred backdrop's hue and luminance glow through cleanly (closer to Raycast's
    /// dark frosted translucency) while keeping foreground text high-contrast over bright or dark backdrops.
    static func frostedWindowWash(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x14, alpha: 0.48) : gray(0xFC, alpha: 0.56)
    }

    /// AppKit counterpart for `FrostedSurfaceContainerView`'s wash layer.
    static func frostedWindowWashNSColor(isDark: Bool) -> NSColor {
        let value: CGFloat = CGFloat(isDark ? 0x14 : 0xFC) / 255
        let alpha: CGFloat = isDark ? 0.48 : 0.56
        return NSColor(srgbRed: value, green: value, blue: value, alpha: alpha)
    }

    /// Crisp hairline border for frosted translucent windows so rounded edges stay defined over any wallpaper.
    static func frostedWindowBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return ThemeColor.kText.color(for: scheme).opacity(0.55)
        }
        return scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.09)
    }

    /// Precompose a tint over a known solid surface for accessibility modes.
    static func opaqueComposite(_ ink: Color, alpha: Double, over background: Color) -> Color {
        guard let base = NSColor(background).usingColorSpace(.sRGB),
              let tint = NSColor(ink).usingColorSpace(.sRGB) else { return background }
        return Color(.sRGB, red: base.redComponent + (tint.redComponent - base.redComponent) * alpha,
                     green: base.greenComponent + (tint.greenComponent - base.greenComponent) * alpha,
                     blue: base.blueComponent + (tint.blueComponent - base.blueComponent) * alpha)
    }

    /// Unified Settings canvas: pure white in light mode, pure neutral deep gray in dark mode.
    static func settingsWindowBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x17) : gray(0xFF)
    }

    /// Keep the dialog opaque even with Liquid Glass enabled. Its controls tint this surface locally.
    static func settingsDialogBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x2A) : gray(0xFF)
    }

    static func onboardingCanvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x0E) : .white
    }

    static func onboardingTitle(_ scheme: ColorScheme, contrast: ColorSchemeContrast) -> LinearGradient {
        let primary = scheme == .dark ? Color.white : gray(0x11)
        let accent = scheme == .dark ? gray(0xDF) : gray(0x39)
        return LinearGradient(colors: [primary, primary, contrast == .increased ? primary : accent],
                              startPoint: .leading, endPoint: .trailing)
    }

    static func onboardingDetail(_ scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        if contrast == .increased { return scheme == .dark ? .white : .black }
        return scheme == .dark ? gray(0xCC) : gray(0x50)
    }

    static var onboardingGlow: LinearGradient {
        LinearGradient(colors: [gray(0xC2), .white, gray(0xC2)], startPoint: .leading, endPoint: .trailing)
    }

    static func onboardingSpark(_ index: Int) -> Color {
        switch index % 5 {
        case 0: gray(0xCF)
        case 1: gray(0xE5)
        default: .white
        }
    }

    static func onboardingMark(_ scheme: ColorScheme) -> LinearGradient {
        let colors = scheme == .dark
            ? [gray(0xDA), .white, gray(0xD4), gray(0xF2), .white]
            : [gray(0x10), gray(0x40), gray(0x08), gray(0x22), gray(0x09)]
        return LinearGradient(colors: colors, startPoint: UnitPoint(x: 0.43, y: 0.2),
                              endPoint: UnitPoint(x: 0.58, y: 0.8))
    }

    static func onboardingShadow(_ scheme: ColorScheme) -> Color {
        .black.opacity(scheme == .dark ? 0.10 : 0.022)
    }

    static func onboardingPanel(_ scheme: ColorScheme) -> LinearGradient {
        let colors: [Color] = scheme == .dark
            ? [.white.opacity(0.08), .white.opacity(0.05), .white.opacity(0.07)]
            : [.white.opacity(0.28), .white.opacity(0.18), .white.opacity(0.24)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func onboardingRim(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.11) : .black.opacity(0.065)
    }

    static func keycapFace(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: scheme == .dark ? [gray(0x3C), gray(0x26)] : [.white, gray(0xEF)],
                       startPoint: .top, endPoint: .bottom)
    }

    static func keycapSide(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: scheme == .dark ? [gray(0x40), gray(0x1B)] : [gray(0xE6), gray(0xCE)],
                       startPoint: .top, endPoint: .bottom)
    }

    static func settingsDialogBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        if scheme == .dark && contrast == .standard { return gray(0x45) }
        return windowBorder(scheme, contrast: contrast)
    }

    /// AppKit backing color for the Settings detail pane.
    static func settingsWindowBackgroundNSColor(isDark: Bool) -> NSColor {
        let value: CGFloat = CGFloat(isDark ? 0x17 : 0xFF) / 255
        return NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
    }

    /// Opaque divider hairline for the clear Settings window so desktop pixels and window shadow never bleed through the 1pt split seam.
    static func settingsSplitDividerNSColor(isDark: Bool, increasedContrast: Bool) -> NSColor {
        let byte: Int = if increasedContrast {
            isDark ? 0x4E : 0xBC
        } else {
            isDark ? 0x2C : 0xEB
        }
        let value = CGFloat(byte) / 255
        return NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
    }

    static var settingsSplitDividerDynamicNSColor: NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            return settingsSplitDividerNSColor(isDark: isDark, increasedContrast: increasedContrast)
        }
    }

    /// Solid sidebar fallback for reduced transparency and increased contrast.
    static func sidebarBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x1C) : gray(0xFF)
    }

    /// Luminous wash over the behind-window sidebar blur so light mode stays airy off-white instead of heavy gray.
    static func sidebarFrostedWash(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x1C).opacity(0.64) : Color.white.opacity(0.64)
    }

    /// Keep the selection distinct yet gentle on the light frosted sidebar surface.
    static func sidebarSelected(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.06)
    }

    /// Subtle row hover fill subordinate to `sidebarSelected`.
    static func sidebarHover(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.035)
    }

    /// Secondary grouped section cards (cells) in Settings: whisper-light neutral gray on white in light mode, elevated neutral gray in dark mode.
    static func cardBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x21) : gray(0xF8)
    }

    /// Subtle hairline border for solid cards.
    static func cardBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return scheme == .dark ? gray(0x4E) : gray(0xBC)
        }
        return scheme == .dark ? gray(0x2C) : gray(0xEB)
    }

    /// Solid text/form input fill on gray surfaces (AI chat forms).
    static func inputBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x1F) : gray(0xFF)
    }

    /// Solid fallback for shared fields hosted outside Settings.
    static func settingsInputBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x19) : gray(0xFF)
    }

    /// Segmented control rounded-rect track on the Settings canvas.
    static func segmentedTrackBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x22) : gray(0xF3)
    }

    /// Segmented control rounded-rect track border.
    static func segmentedTrackBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return scheme == .dark ? gray(0x55) : gray(0xA5)
        }
        return scheme == .dark ? gray(0x30) : gray(0xE6)
    }

    /// Active segment thumb fill inside the solid segmented control.
    static func segmentedThumbBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x34) : gray(0xFF)
    }

    /// Subtle border around the active segment thumb inside the solid segmented control.
    static func segmentedThumbBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return scheme == .dark ? gray(0x66) : gray(0x9A)
        }
        return scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    /// Hairline border for solid text/form inputs.
    static func inputBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return scheme == .dark ? gray(0x57) : gray(0xA5)
        }
        return scheme == .dark ? gray(0x35) : gray(0xDE)
    }

    struct DitherPalette {
        let highlight: Color
        let primary: Color
        let deep: Color
        let isDark: Bool

        init(isDark: Bool) {
            self.isDark = isDark
            highlight = .gray
            primary = isDark ? .gray : .black
            deep = isDark ? .white : .gray
        }

        func color(at t: Double, opacity: Double) -> Color {
            let level = 0.5 + (isDark ? 0.5 : -0.5) * min(max(t, 0), 1)
            return Color(white: level).opacity(opacity)
        }
    }

    struct StarlightPalette {
        let baseStops: [Gradient.Stop]
        let auroraA: Color
        let auroraB: Color
        let sheenTint: Color
        let sparkTint: Color
    }

    static var starlightPalette: StarlightPalette {
        StarlightPalette(
            baseStops: [
                .init(color: gray(0x18), location: 0.00),
                .init(color: gray(0x27), location: 0.32),
                .init(color: gray(0x39), location: 0.68),
                .init(color: gray(0x50), location: 1.00),
            ],
            auroraA: gray(0x98), auroraB: gray(0xB0),
            sheenTint: gray(0xEF), sparkTint: .white
        )
    }

    /// Shared emphasis for actions and selections, with reversed contrast in Dark Mode.
    static func actionFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0xE6) : gray(0x26)
    }

    static func actionForeground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x1A) : .white
    }

    /// Solid fallback for neutral actions outside Settings.
    static func settingsButtonBackground(_ scheme: ColorScheme, hovered: Bool = false) -> Color {
        if scheme == .dark {
            return hovered ? gray(0x34) : gray(0x2C)
        }
        return hovered ? gray(0xF5) : gray(0xFF)
    }

    static let settingsButtonBorderWidth: CGFloat = 0.75

    static func settingsButtonBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        if contrast == .increased { return scheme == .dark ? gray(0x62) : gray(0x9A) }
        return scheme == .dark ? .white.opacity(0.10) : .black.opacity(0.07)
    }

    static func settingsCellBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast, hovered: Bool) -> Color {
        if contrast == .increased { return settingsButtonBorder(scheme, contrast: contrast) }
        return scheme == .dark ? .white.opacity(hovered ? 0.14 : 0.09) : .black.opacity(hovered ? 0.11 : 0.065)
    }

    static func settingsBadgeBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        if contrast == .increased { return settingsButtonBorder(scheme, contrast: contrast) }
        return scheme == .dark ? gray(0x38) : gray(0xDE)
    }

    /// Solid divider inside grouped cards and code blocks.
    static func separator(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x2C) : gray(0xEB)
    }

    static func agentAvatarBackdrop(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? windowBackground(.dark) : gray(0xFF)
    }

    /// Subtle hairline ring around the solid circular AI companion avatar.
    static func agentAvatarBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return scheme == .dark ? Color.white.opacity(0.28) : Color.black.opacity(0.22)
        }
        return scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
    }

    /// Keep assistant replies, typing dots, tool cards and notices distinct over both dark and light frosted backdrops.
    static func chatBubble(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }

    /// Header divider that blends with the translucent chat bubble.
    static func chatCardDivider(contrast: ColorSchemeContrast) -> ThemeColor {
        contrast == .increased ? .kBorderPrimary : .kBorder
    }

    /// Opaque base for sent messages, their brand tint and inline capability badges.
    static func userBubbleBase(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x24) : gray(0xF4)
    }

    /// Code block surface inside chat bubbles.
    static func chatCodeBlock(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x1B) : gray(0xEC)
    }

    /// Resting fill for interactive option rows inside solid assistant form bubbles.
    /// Unselected rows use the same crisp fill as form inputs so they never read as washed out;
    /// selected rows stay elevated in dark mode. Hover never changes this fill: only the border responds.
    static func chatFormOptionFill(_ scheme: ColorScheme, selected: Bool) -> Color {
        if selected {
            return scheme == .dark ? Color.white.opacity(0.09) : gray(0xFF)
        }
        return inputBackground(scheme)
    }

    /// Softened monochrome focus ring shared by focused inputs, active triggers, and selected controls.
    static func focusBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        let boost: Double = contrast == .increased ? 0.16 : 0
        let base: Double = scheme == .dark ? 0.34 : 0.28
        return (scheme == .dark ? Color.white : Color.black).opacity(min(1, base + boost))
    }

    /// Surface fill for Composer quote banners and attachment tiles across standard and reduce-transparency modes.
    static func composerSurfaceFill(
        _ scheme: ColorScheme,
        reduceTransparency: Bool,
        hovered: Bool = false,
        lighterFallback: Bool = false
    ) -> Color {
        if reduceTransparency {
            return scheme == .dark ? gray(0x38) : gray(lighterFallback ? 0xF0 : 0xEB)
        }
        if scheme == .dark {
            return Color.white.opacity(hovered ? 0.12 : 0.085)
        }
        return Color.black.opacity(hovered ? 0.08 : 0.05)
    }

    /// Hairline border for Composer quote banners and attachment tiles.
    static func composerSurfaceBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    /// Internal row divider for Composer quote banners.
    static func composerSurfaceDivider(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }

    /// Surface fill for sent file cards in chat bubbles.
    static func sentFileCardFill(_ scheme: ColorScheme, hovered: Bool) -> Color {
        if scheme == .dark {
            return gray(hovered ? 0x38 : 0x2E)
        }
        return gray(hovered ? 0xFA : 0xF4)
    }

    /// Surface fill for sent dog-eared pasted-text note cards in chat bubbles:
    /// crisp white paper lifted off the off-white chat canvas in light mode, elevated neutral gray in dark mode.
    static func sentNoteCardFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gray(0x30) : gray(0xFF)
    }

    // MARK: - Generated File Cards

    /// Soft lifted preview surface inside generated file cards (`backgroundPrimarySubtle` over `chatBubble`):
    /// gentle light gray in Light Mode and translucent lifted highlight in Dark Mode (never pitch-black).
    static func generatedFilePreviewFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : gray(0xEA)
    }

    /// Crisp inset stage surface inside social post and web snippet link cards:
    /// pure white over light bubbles, translucent lifted highlight over dark bubbles.
    static func linkPreviewStageFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : .white
    }

    /// Hairline border around inset link preview stages.
    static func linkPreviewStageBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }

    /// Brand accents for social platform badges and verified checkmarks inside link preview cards.
    static var linkPlatformWeiboAccent: Color { srgb(0xE64F33) }
    static var linkPlatformXiaohongshuAccent: Color { srgb(0xFC2945) }
    static var linkVerifiedXAccent: Color { srgb(0x1D9BF0) }
    static var linkVerifiedWeiboAccent: Color { srgb(0xFA8F14) }

    /// Inline code pill fill inside miniature Markdown previews.
    static func generatedFileInlineCodeFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)
    }

    /// Subtle code-block well inside miniature Markdown previews.
    static func generatedFileMarkdownCodeBlockFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.04)
    }

    /// Muted line-number gutter ink inside source-code previews.
    static func generatedFileCodeGutter(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? srgb(0x88909C) : srgb(0x76808C)
    }

    /// Subtle header shading and gridlines for CSV/TSV miniature table previews.
    static func generatedFileTableHeaderFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
    }

    static func generatedFileTableGridBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
    }

    /// Xcode-inspired syntax colors calibrated for light (`#EAEAEA`) and lifted dark (`#313131`) preview surfaces.
    enum CodePreviewTokenRole: Sendable, Hashable {
        case plain, comment, string, number, keyword, type, function, attribute, property, inserted, deleted, meta
    }

    static func codePreviewColor(for role: CodePreviewTokenRole, scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        switch role {
        case .plain: return dark ? srgb(0xECEEF2) : srgb(0x1C1F24)
        case .comment: return dark ? srgb(0x94A0AD) : srgb(0x636E7B)
        case .string: return dark ? srgb(0x8CE09A) : srgb(0x1A7F37)
        case .number: return dark ? srgb(0xE5D47A) : srgb(0x1C00CF)
        case .keyword: return dark ? srgb(0xFF7AB2) : srgb(0x9B2393)
        case .type: return dark ? srgb(0x6CE0FF) : srgb(0x0A5885)
        case .function: return dark ? srgb(0xC39BFF) : srgb(0x6639BA)
        case .attribute: return dark ? srgb(0xFFA657) : srgb(0x8A6300)
        case .property: return dark ? srgb(0x82CCF0) : srgb(0x0E639C)
        case .inserted: return dark ? srgb(0x75DC8A) : srgb(0x1A7F37)
        case .deleted: return dark ? srgb(0xFF8B82) : srgb(0xB3261E)
        case .meta: return dark ? srgb(0xC39BFF) : srgb(0x6639BA)
        }
    }

    /// Surface fill for non-key ReminderBanner action capsules.
    static func bannerButtonFill(_ scheme: ColorScheme, prominent: Bool, hovered: Bool) -> Color {
        if prominent {
            return scheme == .dark
                ? Color.white.opacity(hovered ? 0.98 : 0.90)
                : gray(hovered ? 0x2E : 0x1A, alpha: 0.92)
        }
        return scheme == .dark
            ? Color.white.opacity(hovered ? 0.14 : 0.08)
            : Color.black.opacity(hovered ? 0.09 : 0.055)
    }

    /// Hairline border for non-key ReminderBanner action capsules.
    static func bannerButtonBorder(_ scheme: ColorScheme, prominent: Bool) -> Color {
        prominent ? .clear : composerSurfaceBorder(scheme)
    }

    /// Subtle outer border for borderless solid windows so edges stay defined over similar desktops.
    static func windowBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            return ThemeColor.kText.color(for: scheme).opacity(0.55)
        }
        return scheme == .dark ? gray(0x2D) : gray(0xE6)
    }
}

private struct SolidWindowBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(SolidWindowPalette.windowBackground(scheme))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay {
                shape.strokeBorder(
                    SolidWindowPalette.windowBorder(scheme, contrast: contrast),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

private struct FrostedWindowBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .overlay {
                shape.strokeBorder(
                    SolidWindowPalette.frostedWindowBorder(scheme, contrast: contrast),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

extension View {
    /// Background for a view that fills its own `SurfacePanel`; the panel
    /// supplies native glass, so SwiftUI only draws the fallbacks.
    func windowSurfaceBackground<S: InsettableShape>(in shape: S, scope: GlassScope = .window) -> some View {
        modifier(WindowSurfaceBackground(shape: shape, scope: scope))
    }

    /// Opaque solid window background with a subtle edge stroke for persistent workspaces.
    func solidWindowBackground<S: InsettableShape>(in shape: S) -> some View {
        modifier(SolidWindowBackground(shape: shape))
    }

    /// Hairline rim paired with `WindowSurface.frostedContentView` for high-frost workspaces.
    func frostedWindowBackground<S: InsettableShape>(in shape: S) -> some View {
        modifier(FrostedWindowBackground(shape: shape))
    }
}

/// Clicks in a panel that never becomes key still reach SwiftUI controls.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A borderless panel sized to one surface. Only keyboard-driven subclasses
/// opt into key focus. Attached menus leave the owning text field focused.
class SurfacePanel: NSPanel {
    /// Matches this surface's glass to the active appearance of the window
    /// that owns its visual group while that window is key.
    var matchesActiveAppearance: Bool {
        get {
            if #available(macOS 26, *), let glass = contentView as? GlassSurfaceView {
                return glass.matchesActiveAppearance
            }
            if let legacy = contentView as? LegacySurfaceContainerView {
                return legacy.surfaceConfig.matchesActiveAppearance
            }
            return false
        }
        set {
            if #available(macOS 26, *), let glass = contentView as? GlassSurfaceView {
                glass.matchesActiveAppearance = newValue
            } else if let legacy = contentView as? LegacySurfaceContainerView {
                legacy.surfaceConfig.matchesActiveAppearance = newValue
            }
        }
    }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    /// Keeps AppKit's key-window visual appearance locked on for non-activating
    /// standalone HUD panels without ever making the panel key or stealing focus.
    /// On macOS 26, `NSGlassEffectView` turns off Liquid Glass edge refraction
    /// (`inputRefractionOpacity = 0`), hides its specular rim (`CASDFLayer @2`),
    /// and dims the glass face unless its owning window reports `hasKeyAppearance`.
    var locksKeyAppearance = false {
        didSet { applyLockedKeyAppearance() }
    }

    private static let acquireKeyAppearanceSelector = NSSelectorFromString("acquireKeyAppearance")
    private static let resignKeyAppearanceSelector = NSSelectorFromString("resignKeyAppearance")
    private static let windowChangedKeyStateSelector = NSSelectorFromString("_windowChangedKeyState")

    func applyLockedKeyAppearance() {
        guard locksKeyAppearance else { return }
        if responds(to: Self.acquireKeyAppearanceSelector) {
            _ = perform(Self.acquireKeyAppearanceSelector)
        }
        if let contentView, contentView.responds(to: Self.windowChangedKeyStateSelector) {
            _ = contentView.perform(Self.windowChangedKeyStateSelector)
        }
    }

    @objc func resignKeyAppearance() {
        guard !locksKeyAppearance else { return }
        typealias ResignIMP = @convention(c) (AnyObject, Selector) -> Void
        if let method = class_getInstanceMethod(NSPanel.self, Self.resignKeyAppearanceSelector) {
            let imp = unsafeBitCast(method_getImplementation(method), to: ResignIMP.self)
            imp(self, Self.resignKeyAppearanceSelector)
        }
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        applyLockedKeyAppearance()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Installs `view` on native glass, or as an opaque surface when `glass` is false.
    final func setSurface<V: View>(_ view: V, size: NSSize, cornerRadius: CGFloat,
                                   circular: Bool = false, glass: Bool = true, scope: GlassScope = .window,
                                   makeHost: @MainActor (V) -> NSHostingView<V> = { FirstMouseHostingView(rootView: $0) }) {
        setContentSize(size)
        let host = makeHost(view)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        if glass {
            contentView = WindowSurface.glassContentView(host, cornerRadius: cornerRadius, scope: scope)
            if let surface = contentView, circular || !WindowSurface.usesNativeGlass(for: scope) {
                WindowSurface.updateCorners(of: surface, radius: cornerRadius, circular: circular)
            }
        } else {
            let curve: CALayerCornerCurve = circular ? .circular : .continuous
            if cornerRadius > 0 {
                host.wantsLayer = true
                host.layer?.cornerRadius = cornerRadius
                host.layer?.cornerCurve = curve
                host.layer?.masksToBounds = true
            }
            contentView = host
            if !WindowSurface.usesNativeGlass, cornerRadius > 0 {
                WindowSurface.updateCorners(of: host, radius: cornerRadius, circular: circular)
            }
        }
        applyLockedKeyAppearance()
        invalidateShadow()
    }

    /// The size SwiftUI wants for `view` within `width`.
    static func fittingSize<V: View>(of view: V, maxWidth: CGFloat) -> NSSize {
        let size = NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        // Hosting a measured view can round glyph widths up by a point (notably
        // the toast's checkmark). Leave room so text cannot wrap after sizing.
        return NSSize(width: min(maxWidth, ceil(size.width) + 1), height: ceil(size.height))
    }

    func remove() {
        parent?.removeChildWindow(self)
        orderOut(nil)
        contentView = nil
    }
}

/// Window frames cannot use SwiftUI springs, so this steps a damped spring on
/// the display link and reports the progress (which may overshoot 1).
@MainActor
final class SurfaceSpring: NSObject {
    @MainActor private final class Target: NSObject {
        weak var spring: SurfaceSpring?

        @objc func tick(_ link: CADisplayLink) {
            guard let spring else { link.invalidate(); return }
            spring.step(link)
        }
    }

    isolated deinit { link?.invalidate() }

    private var link: CADisplayLink?
    private var startTime: CFTimeInterval?
    private var from = 0.0
    private var target = 0.0
    private var response = 0.28
    private var damping = 0.78
    private(set) var value = 0.0
    var onStep: (Double) -> Void = { _ in }

    func set(_ value: Double) {
        stop()
        self.value = value
        target = value
        onStep(value)
    }

    func animate(to target: Double, response: Double, damping: Double, in window: NSWindow) {
        guard response.isFinite, response > 0 else { set(target); return }
        guard target != self.target || link != nil else { return }
        stop()
        from = value
        self.target = target
        self.response = response
        self.damping = damping
        let proxy = Target()
        proxy.spring = self
        let link = window.displayLink(target: proxy, selector: #selector(Target.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        startTime = nil
    }

    private func step(_ link: CADisplayLink) {
        guard link === self.link else { return }
        let now = link.targetTimestamp
        let start = startTime ?? link.timestamp
        startTime = start
        let t = max(0, now - start)
        let omega = 2 * Double.pi / response
        let progress: Double
        if damping >= 1 {
            progress = 1 - exp(-omega * t) * (1 + omega * t)
        } else {
            let decay = damping * omega
            let wd = omega * (1 - damping * damping).squareRoot()
            progress = 1 - exp(-decay * t) * (cos(wd * t) + decay / wd * sin(wd * t))
        }
        // Settled once the remaining motion is below a hundredth of a point.
        let settled = t > 2 || (t > response && abs(1 - progress) * abs(target - from) * 150 < 0.01)
        value = settled ? target : from + (target - from) * progress
        if settled { stop() }
        onStep(value)
    }
}

/// Fade in without disturbing the window's measured frame.
@MainActor
final class WindowEntranceAnimator: NSObject {
    @MainActor private final class Target: NSObject {
        weak var animator: WindowEntranceAnimator?

        @objc func tick(_ link: CADisplayLink) {
            guard let animator else { link.invalidate(); return }
            animator.step(link)
        }
    }

    isolated deinit { link?.invalidate() }

    private weak var window: NSWindow?
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval?
    private var targetAlpha: CGFloat = 1
    private var reduceMotion = false

    func start(window: NSWindow, targetAlpha: CGFloat, reduceMotion: Bool) {
        stop()
        self.window = window
        self.targetAlpha = targetAlpha
        self.reduceMotion = reduceMotion
        window.alphaValue = 0

        let proxy = Target()
        proxy.animator = self
        let link = window.displayLink(target: proxy, selector: #selector(Target.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        startTime = nil
        window = nil
    }

    private func step(_ link: CADisplayLink) {
        guard let window, window.isVisible else {
            stop()
            return
        }
        let start = startTime ?? link.timestamp
        startTime = start
        let duration = reduceMotion ? 0.15 : 0.16
        let progress = min(1, max(0, link.targetTimestamp - start) / duration)
        window.alphaValue = targetAlpha * CGFloat(1 - pow(1 - progress, reduceMotion ? 2 : 3))
        if progress >= 1 { stop() }
    }
}
