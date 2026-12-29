import AppKit
import SwiftUI

/// The app and regression harness share the same AppKit window and sidebar chrome.
@MainActor
enum SettingsWindow {
    static let initialSize = SettingsMetrics.windowInitialSize
    static let minimumSize = SettingsMetrics.windowMinimumSize

    struct ZoomState {
        private var savedPreZoomFrame: NSRect?

        mutating func toggle(frame: NSRect, in available: NSRect, standardHeight: CGFloat) -> NSRect {
            var target = frame
            if frame.height < available.height {
                // Capture every expansion so moving or resizing the normal window sets a new baseline.
                savedPreZoomFrame = frame
                target.origin.y = available.minY
                target.size.height = available.height
            } else {
                if let savedPreZoomFrame {
                    // Expansion preserves x within bounds. Keep any horizontal drag made since then.
                    target.origin.y = savedPreZoomFrame.origin.y
                    target.size.height = min(savedPreZoomFrame.height, available.height)
                } else {
                    // Match NSWindow.center() on the current display, including whole-point rounding.
                    target.size.height = min(standardHeight, available.height)
                    target.origin.x = floor(available.midX - target.width / 2)
                    target.origin.y = floor(available.minY + (available.height - target.height) * 0.75)
                }
                savedPreZoomFrame = nil
                target.origin.y = max(available.minY, min(target.origin.y, available.maxY - target.height))
            }
            target.origin.x = max(available.minX, min(target.origin.x, available.maxX - target.width))
            return target
        }
    }

    static func make(app: AppModel) -> NSWindow {
        app.permissionSettings.prewarmIfNeeded()
        let controller = SettingsContainerController(app: app)
        let window = SettingsMainWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.onFocusSearch = { [weak app] in
            app?.settingsRouter.focusGlobalSearch()
        }
        window.animationBehavior = .none
        // Leave the sidebar open to the backdrop and let the titled window clip both panes.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentViewController = controller
        window.delegate = controller
        window.contentMinSize = minimumSize
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.collectionBehavior = [.moveToActiveSpace, .primary, .fullScreenNone, .fullScreenDisallowsTiling]
        // Give the native buttons enough titlebar height to center them in the header.
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar(identifier: "Settings")
        window.titlebarSeparatorStyle = .none
        NotificationCenter.default.addObserver(window, selector: #selector(SettingsMainWindow.screenParametersChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        window.refreshSizeLimits()
        window.setContentSize(NSSize(width: initialSize.width, height: window.standardHeight))
        controller.panes.updateChrome()
        return window
    }
}

/// Only Settings has native window controls. Onboarding shares the editing behavior.
@MainActor
private final class SettingsMainWindow: SettingsEditingWindow {
    private var zoomState = SettingsWindow.ZoomState()

    private var availableFrame: NSRect? {
        (screen ?? NSScreen.main)?.visibleFrame
    }

    @objc func screenParametersChanged(_ notification: Notification) {
        refreshSizeLimits()
    }

    var standardHeight: CGFloat {
        let preferred = SettingsWindow.initialSize.height
        // On short displays leave room for a distinct zoomed state, down to the minimum.
        return maxSize.height > preferred ? preferred : max(minSize.height, maxSize.height - 24)
    }

    func refreshSizeLimits() {
        let height = max(SettingsWindow.minimumSize.height, availableFrame?.height ?? .greatestFiniteMagnitude)
        let maximum = NSSize(width: SettingsMetrics.windowWidth, height: height)
        if contentMaxSize != maximum { contentMaxSize = maximum }
    }

    override func zoom(_ sender: Any?) {
        guard let available = availableFrame else { return }
        let target = zoomState.toggle(frame: frame, in: available, standardHeight: standardHeight)
        setFrame(target, display: isVisible, animate: isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    // AppKit may lay out the titlebar again after a resize or appearance change.
    override func update() {
        super.update()
        alignWindowButtons()
    }

    func alignWindowButtons() {
        guard let close = standardWindowButton(.closeButton) else { return }
        close.superview?.layoutSubtreeIfNeeded()
        let red = close.convert(close.bounds, to: nil)
        let dx = SettingsMetrics.sidebarContentInset - red.minX
        let dy = frame.height - SettingsMetrics.headerHeight / 2 - red.midY
        guard dx != 0 || dy != 0 else { return }
        // Move the group together, preserving the system's spacing and hover tracking.
        for type: ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = standardWindowButton(type), let bar = button.superview else { continue }
            let rect = button.convert(button.bounds, to: nil).offsetBy(dx: dx, dy: dy)
            button.setFrameOrigin(bar.convert(rect, from: nil).origin)
        }
    }
}

/// Owns the live Settings window lifecycle. Settings behaves like a regular app window:
/// it stays open when clicking elsewhere and is reachable from the Dock while open.
@MainActor
final class SettingsWindowController {
    private let app: AppModel
    private var observers: [NSObjectProtocol] = []
    private(set) var window: NSWindow?
    private var lastFrame: NSRect?
    /// Reports whether Settings is open (visible or minimized), driving the Dock icon.
    var onOpenChange: ((Bool) -> Void)?

    init(app: AppModel) {
        self.app = app
    }

    var isVisible: Bool { window?.isVisible == true }
    var isOpen: Bool { window.map { $0.isVisible || $0.isMiniaturized } ?? false }

    private func makeAndStoreWindow() -> NSWindow {
        let made = SettingsWindow.make(app: app)
        made.level = .normal
        made.isReleasedWhenClosed = false
        if var lastFrame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(lastFrame) }) {
            lastFrame.size.width = made.frame.width
            made.setFrame(lastFrame, display: false)
        } else {
            made.center()
        }
        installObservers(for: made)
        window = made
        return made
    }

    /// Pre-creates the offscreen Settings window during idle time without ordering it front.
    func prewarmIfNeeded() {
        guard window == nil else { return }
        let made = makeAndStoreWindow()
        made.contentView?.layoutSubtreeIfNeeded()
    }

    @discardableResult
    func show(presentation: WindowPresentation) -> NSWindow {
        let created = window == nil
        let target: NSWindow
        if let existing = window {
            target = existing
            if app.preferences.appearance == "system" {
                AppAppearance.apply(app.preferences.appearance)
            }
            refreshAppearanceIfLoaded()
        } else {
            target = makeAndStoreWindow()
        }
        WindowDiagnostics.shared.record("open-settings", window: target, includeEvent: true,
                                        includeStack: true, extra: [("created", created ? "1" : "0")])
        // Opening Settings normally promotes the app to .regular. Keep test processes offscreen.
        guard WindowPresentation.prepareForPresentation() else { return target }
        onOpenChange?(true)
        presentation.show(target)
        return target
    }

    func close() {
        guard let window, window.isVisible || window.isMiniaturized else { return }
        window.close()
    }

    func refreshAppearanceIfLoaded() {
        guard let controller = window?.contentViewController as? SettingsContainerController else { return }
        controller.panes.updateChrome()
    }

    private func clearObservers() {
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func releaseClosedWindow(_ closing: NSWindow) {
        guard window === closing else { return }
        lastFrame = closing.frame
        clearObservers()
        window = nil
    }

    private func installObservers(for window: NSWindow) {
        clearObservers()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.app.settingsToast.dismissNonLoading()
                    self.onOpenChange?(false)
                    if let window {
                        self.releaseClosedWindow(window)
                    }
                }
            },
            center.addObserver(forName: WindowSurface.materialDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshAppearanceIfLoaded() }
            },
        ]
    }
}

/// Hosts both panes and mounts the toast overlay only while active.
@MainActor
private final class SettingsContainerController: NSViewController, NSWindowDelegate {
    func windowDidResize(_ notification: Notification) {
        (notification.object as? SettingsMainWindow)?.alignWindowButtons()
    }

    func windowDidChangeScreen(_ notification: Notification) {
        (notification.object as? SettingsMainWindow)?.refreshSizeLimits()
    }

    private static let toastDetachDelay: Duration = .milliseconds(350)

    private let app: AppModel
    let panes: SettingsSplitViewController
    private var toastOverlay: ToastActionHostingView<SettingsToastOverlay>?
    private var toastDetachTask: Task<Void, Never>?

    init(app: AppModel) {
        self.app = app
        panes = SettingsSplitViewController(app: app)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        addChild(panes)
        panes.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panes.view)
        NSLayoutConstraint.activate([
            panes.view.topAnchor.constraint(equalTo: view.topAnchor),
            panes.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            panes.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panes.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        observeToastState()
    }

    private func observeToastState() {
        let hasToast = withObservationTracking {
            app.settingsToast.current != nil
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeToastState()
            }
        }
        syncToastOverlay(hasToast: hasToast)
    }

    private func syncToastOverlay(hasToast: Bool) {
        if hasToast {
            toastDetachTask?.cancel()
            toastDetachTask = nil
            if toastOverlay == nil {
                let overlay = ToastActionHostingView(rootView: SettingsToastOverlay(model: app.settingsToast))
                overlay.sizingOptions = [.intrinsicContentSize]
                overlay.safeAreaRegions = []
                overlay.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(overlay)
                NSLayoutConstraint.activate([
                    overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                    overlay.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor),
                ])
                toastOverlay = overlay
            } else if let overlay = toastOverlay, view.subviews.last !== overlay {
                // A dialog may have mounted while a previous toast was fading out.
                view.addSubview(overlay, positioned: .above, relativeTo: nil)
            }
        } else if toastOverlay != nil {
            toastDetachTask?.cancel()
            toastDetachTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.toastDetachDelay)
                guard !Task.isCancelled, let self, self.app.settingsToast.current == nil else { return }
                self.toastOverlay?.removeFromSuperview()
                self.toastOverlay = nil
                self.toastDetachTask = nil
            }
        }
    }
}

/// Keep a solid backing behind animating controls without painting under the sidebar.
private final class SettingsDetailBackgroundView: NSView {
    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.isOpaque = true
        layer?.backgroundColor = SolidWindowPalette.settingsWindowBackgroundNSColor(isDark: isDark).cgColor
    }
}

/// Paints an opaque 1pt hairline divider so the clear Settings window never exposes a translucent gap between panes.
private final class SettingsSplitView: NSSplitView {
    override var dividerColor: NSColor {
        SolidWindowPalette.settingsSplitDividerDynamicNSColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        for subview in subviews {
            subview.needsDisplay = true
        }
    }
}

@MainActor
private final class SettingsSplitViewController: NSSplitViewController {
    private let app: AppModel
    private let subpageChrome = SettingsSubpageChrome()
    private var subpageTitle: String?

    init(app: AppModel) {
        self.app = app
        super.init(nibName: nil, bundle: nil)
        let customSplitView = SettingsSplitView()
        customSplitView.isVertical = true
        customSplitView.dividerStyle = .thin
        splitView = customSplitView
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        subpageChrome.onTitleChange = { [weak self] title in
            self?.subpageTitle = title
            self?.updateChrome()
        }
        app.settingsRouter.onNavigationChange = { [weak self] in
            self?.updateChrome()
        }

        let sidebar = NSHostingController(rootView: SettingsSidebar(app: app, subpageChrome: subpageChrome) { [weak self] in
            self?.updateChrome()
        })
        sidebar.safeAreaRegions = []
        // The split item fixes both width limits. Avoid fitting all sidebar rows on navigation.
        sidebar.sizingOptions = []
        let sidebarItem = NSSplitViewItem(viewController: sidebar)
        sidebarItem.minimumThickness = SettingsMetrics.sidebarWidth
        sidebarItem.maximumThickness = SettingsMetrics.sidebarWidth
        sidebarItem.canCollapse = false
        sidebarItem.canCollapseFromWindowResize = false
        sidebarItem.holdingPriority = .defaultHigh
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.titlebarSeparatorStyle = .none
        if #available(macOS 26, *) {
            sidebarItem.automaticallyAdjustsSafeAreaInsets = false
        }
        addSplitViewItem(sidebarItem)

        let detail = SettingsDetailViewController(app: app, subpageChrome: subpageChrome)
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = SettingsMetrics.detailMinimumWidth
        detailItem.allowsFullHeightLayout = true
        detailItem.titlebarSeparatorStyle = .none
        if #available(macOS 26, *) {
            detailItem.automaticallyAdjustsSafeAreaInsets = false
        }
        addSplitViewItem(detailItem)
    }

    func updateChrome() {
        guard let window = view.window else { return }
        // Only Agent owns a local path. Other pages can leave animated headers
        // mounted briefly after a new destination has become active.
        let router = app.settingsRouter
        let displayTitle = router.selectedTab == .agent ? (subpageTitle ?? router.activePageTitle) : router.activePageTitle
        let fullTitle = "\(displayTitle) — \(NSLocalizedString("Asky 设置", comment: ""))"
        if window.title != fullTitle {
            window.title = fullTitle
        }
        let desiredAppearance = AppAppearance.windowAppearance(for: app.preferences.appearance)
        if window.appearance != desiredAppearance {
            window.appearance = desiredAppearance
        }
        (window as? SettingsMainWindow)?.alignWindowButtons()
    }
}

/// Hosts the full-height right Settings pane including its 52pt sliding page header.
@MainActor
private final class SettingsDetailViewController: NSViewController {
    private let hosting: NSHostingController<AnyView>

    init(app: AppModel, subpageChrome: SettingsSubpageChrome) {
        hosting = NSHostingController(rootView: AnyView(SettingsView(app: app).environment(subpageChrome)))
        hosting.safeAreaRegions = []
        // The detail host fills its pane on all four edges, independent of the current page.
        hosting.sizingOptions = []
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = SettingsDetailBackgroundView()
        addChild(hosting)
        let content = hosting.view
        content.translatesAutoresizingMaskIntoConstraints = false
        content.clipsToBounds = true
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: view.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }
}
