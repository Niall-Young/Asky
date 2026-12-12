import AppKit
import SwiftUI
import Theme

/// The app and regression harness share the same AppKit window and sidebar chrome.
@MainActor
enum SettingsWindow {
    static let initialSize = SettingsMetrics.windowInitialSize
    static let minimumSize = SettingsMetrics.windowMinimumSize

    static func make(app: AppModel) -> NSWindow {
        let controller = SettingsContainerController(app: app)
        let window = SettingsEditingWindow(contentRect: NSRect(origin: .zero, size: initialSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.onFocusSearch = { [weak app] in
            app?.settingsRouter.focusGlobalSearch()
        }
        window.animationBehavior = .none
        window.isOpaque = true
        window.backgroundColor = SolidWindowPalette.settingsWindowBackgroundDynamicNSColor
        window.contentViewController = controller
        window.contentMinSize = minimumSize
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        hideStandardWindowButtons(on: window)
        window.setContentSize(initialSize)
        controller.panes.updateChrome()
        return window
    }

    static func hideStandardWindowButtons(on window: NSWindow) {
        for buttonType: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(buttonType)?.isHidden = true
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
        made.collectionBehavior = [.moveToActiveSpace, .primary]
        made.isReleasedWhenClosed = false
        if let lastFrame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(lastFrame) }) {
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
        controller.updateSurfaceChrome()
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

/// Owns the opaque AppKit backing view outside NSSplitView so the window stays
/// opaque (avoiding WindowServer partial dirty-rect compositing glitches over
/// continuously animating controls) and mounts the toast overlay only while active.
@MainActor
private final class SettingsContainerController: NSViewController {
    private static let toastDetachDelay: Duration = .milliseconds(350)

    private let app: AppModel
    let panes: SettingsSplitViewController
    private var rootSurfaceView: SettingsWindowRootView?
    private var toastOverlay: SettingsToastHostingView<SettingsToastOverlay>?
    private var toastDetachTask: Task<Void, Never>?

    init(app: AppModel) {
        self.app = app
        panes = SettingsSplitViewController(app: app)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let surface = SettingsWindowRootView()
        rootSurfaceView = surface
        view = surface
        updateSurfaceChrome()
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

    func updateSurfaceChrome() {
        if #available(macOS 26, *), !SurfaceCompatibility.useLegacyMaterial {
            view.layer?.cornerRadius = LauncherLayout.shellCornerRadius
            view.layer?.masksToBounds = true
        } else {
            view.layer?.cornerRadius = 0
            view.layer?.masksToBounds = false
        }
        rootSurfaceView?.updateBackgroundColor()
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
                let overlay = SettingsToastHostingView(rootView: SettingsToastOverlay(model: app.settingsToast))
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

private final class SettingsWindowRootView: NSView {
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
        updateBackgroundColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        updateBackgroundColor()
    }

    override func updateLayer() {
        updateBackgroundColor()
    }

    func updateBackgroundColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.isOpaque = true
        layer?.backgroundColor = SolidWindowPalette.settingsWindowBackgroundNSColor(isDark: isDark).cgColor
    }
}

private final class SettingsToastHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class SettingsSplitViewController: NSSplitViewController {
    private let app: AppModel
    private let subpageChrome = SettingsSubpageChrome()
    private var subpageTitle: String?

    init(app: AppModel) {
        self.app = app
        super.init(nibName: nil, bundle: nil)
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
        subpageChrome.onClose = { [weak self] in
            self?.view.window?.performClose(nil)
        }
        app.settingsRouter.onNavigationChange = { [weak self] in
            self?.updateChrome()
        }

        let sidebar = NSHostingController(rootView: SettingsSidebar(app: app, subpageChrome: subpageChrome) { [weak self] in
            self?.updateChrome()
        })
        sidebar.safeAreaRegions = []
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
        SettingsWindow.hideStandardWindowButtons(on: window)
    }
}

/// Hosts the full-height right Settings pane including its 52pt sliding page header.
@MainActor
private final class SettingsDetailViewController: NSViewController {
    private let hosting: NSHostingController<AnyView>

    init(app: AppModel, subpageChrome: SettingsSubpageChrome) {
        hosting = NSHostingController(rootView: AnyView(SettingsView(app: app).environment(subpageChrome)))
        hosting.safeAreaRegions = []
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView()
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
