import AppKit
import SwiftUI
import Theme
import ToolService

/// Preference anchor contributed by the bottom-left circular menu trigger so the
/// shell can render the morphing glass menu above results and forms without clipping.
struct LauncherAppMenuAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Reserves the bottom-left 36 × 36 circular trigger slot inside any action bar.
struct LauncherAppMenuTriggerPlaceholder: View {
    static let size: CGFloat = 36

    var body: some View {
        Color.clear
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(true)
            .anchorPreference(key: LauncherAppMenuAnchorKey.self, value: .bounds) { $0 }
    }
}

/// Actions invoked by the shared bottom-left app menu across Launcher, Clipboard,
/// forms, and Quick Preview windows.
struct LauncherAppMenuActions {
    let settingsShortcut: String
    let openSettings: @MainActor () -> Void
    let openAbout: @MainActor () -> Void
    let openChangelog: @MainActor () -> Void
    let openURL: @MainActor (URL) -> Void
    let quit: @MainActor () -> Void

    init(
        settingsShortcut: String,
        openSettings: @escaping @MainActor () -> Void,
        openAbout: @escaping @MainActor () -> Void,
        openChangelog: (@MainActor () -> Void)? = nil,
        openURL: @escaping @MainActor (URL) -> Void,
        quit: @escaping @MainActor () -> Void
    ) {
        self.settingsShortcut = settingsShortcut
        self.openSettings = openSettings
        self.openAbout = openAbout
        self.openChangelog = openChangelog ?? { openURL(LauncherAppMenuCatalog.changelogURL) }
        self.openURL = openURL
        self.quit = quit
    }

    @MainActor
    static func standard(
        app: AppModel,
        beforeOpen: @escaping @MainActor () -> Void = {},
        openChangelog: (@MainActor () -> Void)? = nil
    ) -> Self {
        Self(
            settingsShortcut: app.preferences.shortcut(.settings).label,
            openSettings: {
                beforeOpen()
                app.openSettings()
            },
            openAbout: {
                beforeOpen()
                app.openSettings(.tab(.about))
            },
            openChangelog: {
                if let openChangelog {
                    openChangelog()
                } else if let appOpenChangelog = app.onOpenChangelog {
                    beforeOpen()
                    appOpenChangelog()
                } else {
                    beforeOpen()
                    _ = ToolService.openLauncherURL(LauncherAppMenuCatalog.changelogURL)
                }
            },
            openURL: { url in
                beforeOpen()
                _ = ToolService.openLauncherURL(url)
            },
            quit: {
                NSApp.terminate(nil)
            }
        )
    }
}

enum LauncherAppMenuGroup: Hashable {
    case app
    case community
    case quit
}

struct LauncherAppMenuItem: Identifiable {
    let id: String
    let title: String
    let icon: LauncherActionIcon
    let group: LauncherAppMenuGroup
    var shortcut: String? = nil
    var destructive = false
    var searchKeywords: [String] = []
    let action: @MainActor () -> Void
}

@MainActor
enum LauncherAppMenuCatalog {
    static let latestReleaseURL = ToolService.appRepositoryURL.appendingPathComponent("releases/latest")
    static let feedbackURL = ToolService.appRepositoryURL.appendingPathComponent("issues")
    static let changelogURL = ToolService.appRepositoryURL.appendingPathComponent("releases")
    static let repositoryURL = ToolService.appRepositoryURL
    static let xProfileURL = URL(string: "https://x.com/NiallxYoung")!
    static let contactAuthorURL = URL(string: "mailto:niallyoung2002@gmail.com")!

    static func items(actions: LauncherAppMenuActions) -> [LauncherAppMenuItem] {
        let installedVersion = ToolService.currentAppVersion
        let communityKeyword = NSLocalizedString("社区", comment: "")
        return [
            LauncherAppMenuItem(
                id: "latest-release",
                title: NSLocalizedString("了解最新版本", comment: ""),
                icon: .glyph("tag"),
                group: .app,
                searchKeywords: ["release", "latest", "version", installedVersion, "v\(installedVersion)", "asky", "版本"]
            ) { actions.openURL(Self.latestReleaseURL) },
            LauncherAppMenuItem(
                id: "feedback",
                title: NSLocalizedString("反馈问题", comment: ""),
                icon: .glyph("bubble.left"),
                group: .app,
                searchKeywords: ["feedback", "issue", "bug", "report"]
            ) { actions.openURL(Self.feedbackURL) },
            LauncherAppMenuItem(
                id: "changelog",
                title: NSLocalizedString("更新日志", comment: ""),
                icon: .glyph("doc.text"),
                group: .app,
                searchKeywords: ["changelog", "releases", "release notes", "更新"]
            ) { actions.openChangelog() },
            LauncherAppMenuItem(
                id: "about",
                title: NSLocalizedString("关于 Asky", comment: ""),
                icon: .glyph("info.circle"),
                group: .app,
                searchKeywords: ["about", "asky", "version", installedVersion]
            ) { actions.openAbout() },
            LauncherAppMenuItem(
                id: "settings",
                title: NSLocalizedString("设置", comment: ""),
                icon: .glyph("gearshape"),
                group: .app,
                shortcut: actions.settingsShortcut,
                searchKeywords: ["settings", "preferences", "偏好"]
            ) { actions.openSettings() },
            LauncherAppMenuItem(
                id: "github",
                title: NSLocalizedString("前往 GitHub 仓库", comment: ""),
                icon: .asset("GitHubMark"),
                group: .community,
                searchKeywords: ["github", "repo", "repository", "open source", "community", communityKeyword]
            ) { actions.openURL(Self.repositoryURL) },
            LauncherAppMenuItem(
                id: "x",
                title: NSLocalizedString("关注 X", comment: ""),
                icon: .glyph("social-x"),
                group: .community,
                searchKeywords: ["x", "twitter", "follow", "community", communityKeyword]
            ) { actions.openURL(Self.xProfileURL) },
            LauncherAppMenuItem(
                id: "contact",
                title: NSLocalizedString("联系作者", comment: ""),
                icon: .glyph("at"),
                group: .community,
                searchKeywords: ["contact", "author", "email", "mail", "community", communityKeyword]
            ) { actions.openURL(Self.contactAuthorURL) },
            LauncherAppMenuItem(
                id: "quit",
                title: NSLocalizedString("退出 Asky", comment: ""),
                icon: .glyph("power"),
                group: .quit,
                destructive: true,
                searchKeywords: ["quit", "exit", "asky"]
            ) { actions.quit() },
        ]
    }

    static func filteredItems(query: String, actions: LauncherAppMenuActions) -> [LauncherAppMenuItem] {
        let all = items(actions: actions)
        let search = ActionMenuSearch(query)
        guard !search.tokens.isEmpty else { return all }
        return all.filter { search.matches([$0.title] + $0.searchKeywords) }
    }

    static func listHeight(for items: [LauncherAppMenuItem]) -> CGFloat {
        let verticalPadding: CGFloat = 14 // top 8 + bottom 6
        guard !items.isEmpty else { return verticalPadding + MoreActionsLayout.emptyRowHeight }
        var total = verticalPadding + CGFloat(items.count) * 36
        for idx in 1..<items.count {
            total += items[idx - 1].group != items[idx].group
                ? (12 + SettingsChoiceLayout.dividerHeight)
                : 4
        }
        return total
    }

    static func menuHeight(for items: [LauncherAppMenuItem], availableHeight: CGFloat) -> CGFloat {
        MoreActionsLayout.height(listHeight: listHeight(for: items), available: availableHeight)
    }
}

/// Circular bottom-left menu button (same `line.2.horizontal` icon as the AI chat header)
/// that morphs smoothly upward into a searchable glass menu matching the right-side More menu.
struct LauncherAppMenuOverlay: View {
    let anchor: Anchor<CGRect>
    @Binding var isPresented: Bool
    let actions: LauncherAppMenuActions
    var onWillOpen: () -> Void = {}
    var onMenuFrameChange: (CGRect) -> Void = { _ in }

    @State private var searchQuery = ""

    var body: some View {
        GeometryReader { geometry in
            let rect = geometry[anchor]
            let availableHeight = max(LauncherAppMenuTriggerPlaceholder.size, rect.maxY - 12)
            let availableWidth = max(LauncherAppMenuTriggerPlaceholder.size, geometry.size.width - rect.minX * 2)
            let menuWidth = max(LauncherAppMenuTriggerPlaceholder.size, MoreActionsLayout.width(available: availableWidth))
            let filteredItems = LauncherAppMenuCatalog.filteredItems(query: searchQuery, actions: actions)
            let listHeight = LauncherAppMenuCatalog.listHeight(for: filteredItems)
            let menuHeight = LauncherAppMenuCatalog.menuHeight(for: filteredItems, availableHeight: availableHeight)
            let hitRect = CGRect(
                x: rect.minX,
                y: geometry.size.height - rect.maxY,
                width: menuWidth,
                height: menuHeight
            )
            let surfaceWidth = isPresented ? menuWidth : rect.width
            let surfaceHeight = isPresented ? menuHeight : rect.height
            LauncherMorphingAppMenu(
                isPresented: $isPresented,
                searchQuery: $searchQuery,
                items: filteredItems,
                menuWidth: menuWidth,
                menuHeight: menuHeight,
                listHeight: listHeight,
                onWillOpen: onWillOpen
            )
            .frame(width: surfaceWidth, height: surfaceHeight, alignment: .bottomLeading)
            .position(
                x: rect.minX + surfaceWidth / 2,
                y: rect.maxY - surfaceHeight / 2
            )
            .onChange(of: hitRect, initial: true) { _, frame in
                onMenuFrameChange(frame)
            }
        }
    }
}

private struct LauncherMorphingAppMenu: View {
    @Binding var isPresented: Bool
    @Binding var searchQuery: String
    let items: [LauncherAppMenuItem]
    let menuWidth: CGFloat
    let menuHeight: CGFloat
    let listHeight: CGFloat
    let onWillOpen: () -> Void

    @State private var selectedIndex = 0
    @State private var scrollRevision = 0
    @State private var menuAnchor = AppMenuAnchor()
    @State private var hoverGate = PointerHoverGate()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    static let triggerSize: CGFloat = LauncherAppMenuTriggerPlaceholder.size
    static let cornerRadius: CGFloat = 18

    private var menuPivot: UnitPoint {
        UnitPoint(
            x: (Self.triggerSize / 2) / max(menuWidth, Self.triggerSize),
            y: 1 - (Self.triggerSize / 2) / max(menuHeight, Self.triggerSize)
        )
    }

    private var useNativeLiquidGlass: Bool {
        if #available(macOS 26, *) {
            return SurfaceCompatibility.supportsLiquidGlass && !reduceTransparency && contrast != .increased
        }
        return false
    }

    private func morphAnimation(isShowing: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return isShowing ? SettingsChoiceLayout.openAnimation : SettingsChoiceLayout.closeAnimation
    }

    private var menuTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.72, anchor: menuPivot).combined(with: .opacity),
            removal: .scale(scale: 0.76, anchor: menuPivot).combined(with: .opacity)
        )
    }

    var body: some View {
        let menuShape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        let triggerShape = Circle()
        let targetWidth = isPresented ? menuWidth : Self.triggerSize
        let targetHeight = isPresented ? menuHeight : Self.triggerSize
        let surfaceShape = RoundedRectangle(
            cornerRadius: isPresented ? Self.cornerRadius : Self.triggerSize / 2,
            style: .continuous
        )
        Group {
            if #available(macOS 26, *), useNativeLiquidGlass {
                GlassEffectContainer {
                    surfaceShape
                        .fill(.clear)
                        .frame(width: targetWidth, height: targetHeight)
                        .glassEffect(.regular, in: surfaceShape)
                        .glassHoverFeedback(in: surfaceShape, illumination: !isPresented)
                        .overlay(alignment: .bottomLeading) {
                            ZStack(alignment: .bottomLeading) {
                                if isPresented {
                                    menuContent
                                        .actionArrowCursor()
                                        .transition(.opacity)
                                } else {
                                    trigger
                                        .transition(.opacity)
                                }
                            }
                            .frame(width: targetWidth, height: targetHeight, alignment: .bottomLeading)
                            .clipShape(surfaceShape)
                        }
                        .glassEffect(.identity)
                }
            } else {
                ZStack(alignment: .bottomLeading) {
                    trigger
                        .nativeGlassBackground(in: triggerShape)
                        .glassHoverFeedback(in: triggerShape, illumination: !isPresented)
                        .opacity(isPresented ? 0 : 1)
                        .allowsHitTesting(!isPresented)
                        .accessibilityHidden(isPresented)

                    ZStack(alignment: .bottomLeading) {
                        if isPresented {
                            menuContent
                                .actionArrowCursor()
                                .nativeGlassBackground(in: menuShape)
                                .legacyFloatingShadow(radius: 18, y: 8)
                                .transition(menuTransition)
                        }
                    }
                    .allowsHitTesting(isPresented)
                    .zIndex(1)
                }
            }
        }
        .animation(morphAnimation(isShowing: isPresented), value: isPresented)
        .frame(width: targetWidth, height: targetHeight, alignment: .bottomLeading)
        .onChange(of: isPresented, initial: true) { _, presented in
            searchQuery = ""
            selectedIndex = 0
            if presented { hoverGate.reset() }
        }
        .onChange(of: searchQuery) { _, _ in
            selectedIndex = 0
            hoverGate.reset()
        }
        .background {
            ChatLocalEventMonitor(
                enabled: isPresented,
                surface: .popover,
                contentView: { menuAnchor.view },
                dismiss: { setPresented(false) },
                onKeyDown: handleKeyDown
            )
            .allowsHitTesting(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
            if let owner = menuAnchor.view?.window, event.object as? NSWindow === owner {
                setPresented(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if let owner = menuAnchor.view?.window, event.object as? NSWindow === owner {
                setPresented(false)
            }
        }
        .onDisappear { isPresented = false }
    }

    private func setPresented(_ value: Bool) {
        guard isPresented != value else { return }
        if value {
            onWillOpen()
        }
        withAnimation(morphAnimation(isShowing: value)) {
            isPresented = value
        }
    }

    private var trigger: some View {
        Button {
            selectedIndex = 0
            setPresented(true)
        } label: {
            Image(mingCute: "line.2.horizontal", size: 20)
                .foregroundStyle(ThemeColor.kIcon.color(for: scheme))
                .frame(width: Self.triggerSize, height: Self.triggerSize)
                .contentShape(Circle())
        }
        .buttonStyle(.pressless)
        .focusable(false)
        .help(NSLocalizedString("菜单", comment: ""))
        .accessibilityLabel(NSLocalizedString("菜单", comment: ""))
        .accessibilityIdentifier("launcher-app-menu-button")
    }

    private var menuContent: some View {
        SearchableActionsMenu(
            query: $searchQuery,
            isPresented: isPresented,
            height: menuHeight,
            listHeight: listHeight,
            scrollRevision: scrollRevision,
            highlightedRow: { items.indices.contains(selectedIndex) ? selectedIndex : nil },
            lastID: items.indices.last,
            identifier: "launcher-app-menu"
        ) {
            menuRows
        }
        .frame(width: menuWidth, height: menuHeight, alignment: .top)
        .background(AppMenuReader(anchor: menuAnchor).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launcher-app-menu-list")
    }

    private var menuRows: some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                MoreActionsEmptyRow()
                    .accessibilityIdentifier("launcher-app-menu-empty")
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        if items[index - 1].group != item.group {
                            SettingsChoiceMenuDivider()
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                        } else {
                            Color.clear.frame(height: 4)
                        }
                    }
                    Button { activate(item) } label: {
                        MoreActionRowLabel(
                            icon: item.icon,
                            title: item.title,
                            shortcut: item.shortcut?.isEmpty == true ? nil : item.shortcut,
                            minimumGap: 0
                        )
                        .foregroundStyle(item.destructive ? ThemeColor.kTextNegative : ThemeColor.kText)
                    }
                    .buttonStyle(.pressless)
                    .focusable(false)
                    .background(
                        selectedIndex == index ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                    .onHover { if $0, hoverGate.allowsHover() { selectedIndex = index } }
                    .accessibilityAddTraits(selectedIndex == index ? .isSelected : [])
                    .id(MoreActionsRowID(index))
                    .accessibilityIdentifier("launcher-app-menu-\(item.id)")
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(width: menuWidth, alignment: .top)
        .foregroundStyle(ThemeColor.kText)
    }

    private func activate(_ item: LauncherAppMenuItem) {
        setPresented(false)
        DispatchQueue.main.async {
            item.action()
        }
    }

    private func moveFocus(by step: Int) {
        guard !items.isEmpty else { return }
        let next = max(0, min(selectedIndex + step, items.count - 1))
        if next != selectedIndex {
            selectedIndex = next
            scrollRevision &+= 1
        }
    }

    private func isSearchEditingShortcut(_ event: NSEvent) -> Bool {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if let key, ["a", "c", "v", "x", "z"].contains(key) { return true }
        return [51, 117, 123, 124].contains(event.keyCode)
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard isPresented else { return false }
        guard let view = menuAnchor.view, event.window === view.window else {
            setPresented(false)
            return false
        }
        if (view.window?.firstResponder as? NSTextView)?.hasMarkedText() == true {
            return false
        }
        if event.modifierFlags.contains(.command) {
            if isSearchEditingShortcut(event) { return false }
            setPresented(false)
            return false
        }
        switch event.keyCode {
        case 53:
            setPresented(false)
            return true
        case 125:
            moveFocus(by: 1)
            return true
        case 126:
            moveFocus(by: -1)
            return true
        case 48:
            moveFocus(by: event.modifierFlags.contains(.shift) ? -1 : 1)
            return true
        case 36, 76:
            if items.indices.contains(selectedIndex) {
                activate(items[selectedIndex])
            }
            return true
        default:
            return false
        }
    }
}

@MainActor
private final class AppMenuAnchor {
    weak var view: NSView?
}

private struct AppMenuReader: NSViewRepresentable {
    let anchor: AppMenuAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}
