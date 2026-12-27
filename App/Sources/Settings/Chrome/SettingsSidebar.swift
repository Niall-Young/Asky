import SwiftUI
import Theme
import ToolService

/// Reading the preferences struct observes every toggle. Keep that dependency
/// outside the sidebar so editing a command cannot rebuild all destinations.
private struct SettingsChromeObserver: View {
    let app: AppModel
    let updateChrome: () -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: app.settingsRouter.selectedPlugin?.id) { _, _ in updateChrome() }
            .onChange(of: app.settingsRouter.selectedTab) { _, _ in updateChrome() }
            .onChange(of: app.settingsRouter.extensionPath) { _, _ in updateChrome() }
            .onChange(of: app.settingsRouter.dataAndMCPPath) { _, _ in updateChrome() }
            .onChange(of: app.preferences.appearance) { _, _ in updateChrome() }
    }
}

/// Grouped navigation and global search (⌘F).
struct SettingsSidebar: View {
    private static let searchBottomPadding: CGFloat = 10
    private static let headerInset = SettingsMetrics.headerHeight + SettingsMetrics.controlHeight + searchBottomPadding

    @Bindable var app: AppModel
    let subpageChrome: SettingsSubpageChrome
    let updateChrome: () -> Void

    @State private var plugins: [InstalledPlugin] = []
    @State private var indicatorTarget = ScrollIndicatorTarget()
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var router: SettingsRouter { app.settingsRouter }

    private var isSearching: Bool {
        !router.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchResults: [SettingsSearchItem] {
        SettingsSearchIndex.search(router.searchQuery, app: app, plugins: plugins)
    }

    private var usesTransparency: Bool { !reduceTransparency && contrast == .standard }

    var body: some View {
        #if ASKY_UI_STRESS
        let _ = UIBodyCounts.sidebar += 1
        #endif
        GeometryReader { bounds in
            let compact = bounds.size.height - Self.headerInset < 566
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if isSearching {
                            searchResultsList
                        } else {
                            ForEach(Array(SettingsSidebarGroup.allCases.enumerated()), id: \.element) { index, group in
                                sidebarGroup(group, isFirst: index == 0, compact: compact, proxy: proxy)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, Self.headerInset)
                    .padding(.bottom, 14)
                    .background(ScrollIndicatorProbe(target: indicatorTarget))
                    .settingsScrollContent()
                }
                .mask { headerFade }
                .settingsScrollIndicator(topInset: Self.headerInset, target: indicatorTarget)
                .id(isSearching)
            }
        }
        .overlay(alignment: .top) { header }
        .background {
            if !usesTransparency {
                SolidWindowPalette.sidebarBackground(scheme)
            } else {
                ZStack(alignment: .bottom) {
                    LegacyBackdropBlur(scheme: scheme)
                    SolidWindowPalette.frostedWindowWash(scheme)
                    EllipticalGradient(
                        colors: [SettingsPalette.brandTint(scheme).opacity(scheme == .dark ? 0.18 : 0.13), .clear],
                        center: .bottom, startRadiusFraction: 0, endRadiusFraction: 1
                    )
                    .frame(height: 112)
                }
                .allowsHitTesting(false)
            }
        }
        .task(id: isSearching) {
            guard isSearching else { plugins = []; return }
            let installed = await app.tools.plugins.installed()
            if !Task.isCancelled { plugins = installed }
        }
        .onChange(of: app.uiPlugins.map(\.id), initial: true) { _, ids in
            if let id = router.selectedPlugin?.id, !ids.contains(id) { router.selectTab(.extensions) }
        }
        .onChange(of: router.focusSearchNonce) { _, _ in
            searchFocused = true
        }
        .background { SettingsChromeObserver(app: app, updateChrome: updateChrome) }
    }

    private var header: some View {
        @Bindable var routerBinding = app.settingsRouter
        return VStack(spacing: 0) {
            Text(NSLocalizedString("Settings", comment: ""))
                .font(.system(size: SettingsMetrics.pageTitleSize, weight: .medium))
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: SettingsMetrics.headerHeight)
                .allowsHitTesting(false)

            SettingsSearchField(
                query: $routerBinding.searchQuery,
                focus: $searchFocused,
                placeholder: L10n.text("搜索设置…"),
                identifier: "settings-global-search",
                surface: .settings
            )
            .padding(.horizontal, 12)
            .padding(.bottom, Self.searchBottomPadding)
            .onSubmit {
                if let first = searchResults.first { openResult(first) }
            }
            .onExitCommand {
                if !router.searchQuery.isEmpty {
                    router.searchQuery = ""
                }
                searchFocused = false
            }
        }
        .background { SettingsTitlebarDragArea() }
    }

    private var headerFade: some View {
        VStack(spacing: 0) {
            if usesTransparency {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.12), location: 0.3),
                    .init(color: .black.opacity(0.22), location: 0.8),
                    .init(color: .black.opacity(0.32), location: 0.9),
                    .init(color: .black, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .frame(height: Self.headerInset)
            } else {
                Color.clear.frame(height: Self.headerInset)
            }
            Color.black
        }
    }

    private func sidebarGroup(_ group: SettingsSidebarGroup, isFirst: Bool, compact: Bool,
                              proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: compact ? 0 : 2) {
            Text(group.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .padding(.horizontal, 10)
                .padding(.top, isFirst ? 2 : (compact ? 8 : 14))
                .padding(.bottom, compact ? 2 : 4)
                .sidebarHeaderBlur(inset: Self.headerInset)

            ForEach(group.tabs) { tab in
                let selected = router.selectedTab == tab && router.selectedPlugin == nil
                sidebarRow(id: tab.rawValue, title: tab.title, icon: tab,
                           isSelected: selected, compact: compact, proxy: proxy) {
                    if selected { subpageChrome.popToRoot() }
                    router.selectTab(tab)
                }
            }
            if group == .features {
                ForEach(app.uiPlugins) { plugin in
                    sidebarRow(id: "plugin-" + plugin.id, title: plugin.manifest.name, icon: .extensions,
                               isSelected: router.selectedPlugin?.id == plugin.id, compact: compact, proxy: proxy) {
                        router.navigate(to: .pluginSettings(id: plugin.id, title: plugin.manifest.name))
                    }
                }
            }
        }
    }

    private func sidebarRow(id: String, title: String, icon: SettingsTab, isSelected: Bool,
                            compact: Bool, proxy: ScrollViewProxy, select: @escaping () -> Void) -> some View {
        Button {
            searchFocused = false
            select()
        } label: {
            SettingsSidebarLabel(title: title, icon: icon, isSelected: isSelected, compact: compact)
        }
        .buttonStyle(.pressless)
        .sidebarHeaderBlur(inset: Self.headerInset)
        .accessibilityLabel(title)
        .accessibilityIdentifier("settings-sidebar-\(id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .id(id)
        .background {
            if isSelected {
                GeometryReader { row in
                    Color.clear.onAppear {
                        // Keep the selection visible below the pinned header.
                        guard let viewport = row.bounds(of: .scrollView) else { return }
                        if viewport.minY + Self.headerInset > 0 {
                            let travel = max(1, viewport.height - row.size.height)
                            proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: Self.headerInset / travel))
                        } else if viewport.maxY < row.size.height {
                            proxy.scrollTo(id, anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    private func openResult(_ item: SettingsSearchItem) {
        searchFocused = false
        router.searchQuery = ""
        router.navigate(to: item.destination)
    }

    @ViewBuilder
    private var searchResultsList: some View {
        let results = searchResults
        if results.isEmpty {
            Text(NSLocalizedString("未找到匹配的设置", comment: ""))
                .font(.system(size: 13))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .accessibilityIdentifier("settings-global-search-empty")
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(results) { item in
                    SearchResultHover {
                        Button {
                            openResult(item)
                        } label: {
                            SettingsIconLabel(spacing: 9) {
                                SettingsSidebarIcon.searchResult(item.iconAsset)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.system(size: 13.5))
                                        .settingsRowTitle()
                                        .foregroundStyle(ThemeColor.kText)
                                        .lineLimit(2)
                                        .truncationMode(.middle)
                                    Text(item.breadcrumb)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(ThemeColor.kTextSubtlest)
                                        .lineLimit(2)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressless)
                    }
                    .sidebarHeaderBlur(inset: Self.headerInset)
                    .accessibilityIdentifier("settings-search-result-\(item.id)")
                }
            }
            .padding(.top, 4)
        }
    }
}

/// Hover never invalidates sibling destinations. Selection changes only alter
/// the inputs of the old and new labels.
private struct SettingsSidebarLabel: View {
    let title: String
    let icon: SettingsTab
    let isSelected: Bool
    let compact: Bool
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SettingsIconLabel(spacing: 9) {
            SettingsSidebarIcon(tab: icon)
            Text(title)
                .settingsRowTitle()
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: SettingsMetrics.rowTitleSize, weight: isSelected ? .medium : .regular))
        .foregroundStyle(isSelected ? ThemeColor.kText : ThemeColor.kTextSubtle)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(minHeight: compact ? 29 : 33)
        .background(
            isSelected
                ? SolidWindowPalette.sidebarSelected(scheme)
                : (hovered ? SolidWindowPalette.sidebarHover(scheme) : Color.clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

struct SettingsSidebarIcon: View {
    let tab: SettingsTab
    var size: CGFloat = 16
    @Environment(\.colorScheme) private var scheme

    // Search entries can represent a different feature from the page they open.
    private static let tabsByGlyph = Dictionary(uniqueKeysWithValues: SettingsTab.allCases.map { ($0.iconAsset, $0) })

    @ViewBuilder
    static func searchResult(_ glyph: String) -> some View {
        if let tab = tabsByGlyph[glyph] {
            SettingsSidebarIcon(tab: tab, size: 15)
        } else {
            Image(glyph)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 15, height: 15)
                .foregroundStyle(ThemeColor.kIconSubtle)
                .accessibilityHidden(true)
        }
    }

    var body: some View {
        // Use the full Figma export above the sidebar artwork’s native 16 pt size.
        Image(size > 16 ? tab.headerIconAsset : tab.sidebarIconAsset)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .overlay {
                if scheme == .dark, tab.iconNeedsDarkSurfaceRim {
                    RoundedRectangle(cornerRadius: size / 4, style: .circular)
                        .strokeBorder(.white.opacity(0.22), lineWidth: min(1, 0.65 * size / 16))
                }
            }
            .accessibilityHidden(true)
    }
}

private struct SearchResultHover<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .background(hovered ? SolidWindowPalette.sidebarHover(scheme) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { hovered = $0 }
    }
}

private extension View {
    /// Keep the list crisp until a row moves behind the pinned controls.
    func sidebarHeaderBlur(inset: CGFloat) -> some View {
        visualEffect { content, geometry in
            let y = geometry.frame(in: .scrollView).midY
            return content.blur(radius: min(2.5, max(0, (inset - y) / 10)))
        }
    }
}
