import AppKit
import SwiftUI
import Theme

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "advanced", search, clipboard, windows, model, hotkey, aliases, keywords, terminal
    case mcp, data, sources, permissions, plugins, about, author

    var id: String { rawValue }
    var title: String {
        switch self {
        case .search: NSLocalizedString("搜索与导航", comment: "")
        case .clipboard: NSLocalizedString("剪贴板", comment: "")
        case .windows: NSLocalizedString("窗口管理", comment: "")
        case .general: NSLocalizedString("基础设置", comment: "")
        case .model: NSLocalizedString("模型配置", comment: "")
        case .mcp: "MCP"
        case .data: NSLocalizedString("智能体", comment: "")
        case .hotkey: NSLocalizedString("触发快捷键", comment: "")
        case .aliases: NSLocalizedString("别名与快捷指令", comment: "")
        case .keywords: NSLocalizedString("指令", comment: "")
        case .terminal: NSLocalizedString("终端", comment: "")
        case .sources: NSLocalizedString("数据来源", comment: "")
        case .permissions: NSLocalizedString("系统权限", comment: "")
        case .plugins: NSLocalizedString("插件", comment: "")
        case .about: NSLocalizedString("关于 Asky", comment: "")
        case .author: NSLocalizedString("关于作者", comment: "")
        }
    }
    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .clipboard: "doc.on.clipboard"
        case .windows: "macwindow.on.rectangle"
        case .general: "gearshape"
        case .model: "sparkles"
        case .mcp: "link"
        case .data: "brain"
        case .hotkey: "keyboard"
        case .aliases: "command"
        case .keywords: "command.square"
        case .terminal: "terminal"
        case .sources: "square.stack.3d.up"
        case .permissions: "hand.raised.fill"
        case .plugins: "puzzlepiece.extension"
        case .about: "info.circle"
        case .author: "person.crop.circle"
        }
    }
    var iconAsset: String {
        "Settings-" + rawValue
    }
    var color: Color {
        switch self {
        case .general, .hotkey, .about, .author: .gray
        case .model, .mcp, .data: .purple
        case .aliases, .keywords, .terminal: .orange
        case .sources, .search, .clipboard, .windows: .blue
        case .permissions: .green
        case .plugins: .teal
        }
    }
    static func resolve(_ id: String) -> Self { Self(rawValue: id) ?? .general }
}

/// The app and regression harness share the same AppKit window and sidebar chrome.
@MainActor
enum SettingsWindow {
    static let initialSize = NSSize(width: 900, height: 700)
    static let minimumSize = NSSize(width: 820, height: 560)

    static func make(app: AppModel) -> NSWindow {
        let controller = SettingsContainerController(app: app)
        let window = SettingsEditingWindow(contentRect: NSRect(origin: .zero, size: initialSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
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
        made.center()
        installObservers(for: made)
        window = made
        return made
    }

    /// Pre-creates the offscreen Settings window during idle time without ordering it front,
    /// keeping `isVisible == false` and outside-click dismissal inactive.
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

    private func installObservers(for window: NSWindow) {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.app.settingsToast.dismissNonLoading()
                    self?.onOpenChange?(false)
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
            // macOS 14/15 titled NSThemeFrame owns its native ~10pt window corner clipping.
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

        let sidebar = NSHostingController(rootView: SettingsSidebar(app: app, subpageChrome: subpageChrome) { [weak self] in
            self?.updateChrome()
        })
        sidebar.safeAreaRegions = []
        let sidebarItem = NSSplitViewItem(viewController: sidebar)
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 220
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
        detailItem.minimumThickness = 540
        detailItem.allowsFullHeightLayout = true
        detailItem.titlebarSeparatorStyle = .none
        if #available(macOS 26, *) {
            detailItem.automaticallyAdjustsSafeAreaInsets = false
        }
        addSplitViewItem(detailItem)
    }

    func updateChrome() {
        guard let window = view.window else { return }
        let displayTitle = subpageTitle ?? SettingsPage.resolve(app.settingsTab).title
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

private struct SettingsSidebar: View {
    @Bindable var app: AppModel
    let subpageChrome: SettingsSubpageChrome
    let updateChrome: () -> Void
    @State private var hoveredPage: SettingsPage?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                SettingsTitlebarDragArea()
                Text(NSLocalizedString("Settings", comment: ""))
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .padding(.horizontal, 20)
                    .allowsHitTesting(false)
            }
            .frame(height: 52)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sidebarGroup("通用", pages: [.general, .search, .clipboard, .windows, .hotkey, .permissions], isFirst: true)
                    sidebarGroup("智能配置", pages: [.model, .data, .sources, .mcp])
                    sidebarGroup("Tools", pages: [.aliases, .keywords, .terminal, .plugins])
                    sidebarGroup("Others", pages: [.about, .author])
                }
                .padding(.horizontal, 10).padding(.top, 0).padding(.bottom, 12)
            }
        }
        .background(SolidWindowPalette.sidebarBackground(scheme).ignoresSafeArea())
        .onChange(of: app.settingsTab) { _, _ in
            subpageChrome.popToRoot()
            updateChrome()
        }
        .onChange(of: app.preferences.appearance) { _, _ in updateChrome() }
    }

    private func sidebarGroup(_ title: String, pages: [SettingsPage], isFirst: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(NSLocalizedString(title, comment: ""))
                .font(.system(size: 14)).foregroundStyle(ThemeColor.kTextSubtlest)
                .padding(.horizontal, 10)
                .padding(.top, isFirst ? 8 : 18)
                .padding(.bottom, 4)
            ForEach(pages) { page in
                let isSelected = app.settingsTab == page.rawValue
                let isHovered = hoveredPage == page && !isSelected
                Button {
                    if isSelected {
                        subpageChrome.popToRoot()
                    } else {
                        app.settingsTab = page.rawValue
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(page.iconAsset)
                            .renderingMode(.template).resizable().frame(width: 16, height: 16)
                        Text(page.title).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? ThemeColor.kText : ThemeColor.kTextSubtle)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .frame(minHeight: 32)
                    .background(
                        isSelected
                            ? SolidWindowPalette.sidebarSelected(scheme)
                            : (isHovered ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(SettingsSidebarButtonStyle())
                .onHover { hovering in
                    if hovering {
                        hoveredPage = page
                    } else if hoveredPage == page {
                        hoveredPage = nil
                    }
                }
                .accessibilityLabel(page.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

/// PlainButtonStyle dims its label while pressed on macOS; keep sidebar items static on click.
private struct SettingsSidebarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
