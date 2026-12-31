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
    #if DEBUG
    static var onSearchFrame: ((CGRect) -> Void)?
    #endif
    private static let searchBottomPadding: CGFloat = 16
    static let searchBottom = SettingsMetrics.headerHeight + SettingsMetrics.controlHeight
    static let headerInset = searchBottom + searchBottomPadding

    @Bindable var app: AppModel
    let subpageChrome: SettingsSubpageChrome
    let updateChrome: () -> Void

    @State private var plugins: [InstalledPlugin] = []
    @State private var hoveredTab: String?
    @State private var fade = ScrollEdgeFade()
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
                    .padding(.horizontal, SettingsMetrics.sidebarListInset)
                    .padding(.top, Self.headerInset)
                    .padding(.bottom, 14)
                    .background(ScrollIndicatorProbe(target: indicatorTarget))
                    .settingsScrollContent(fade: $fade, header: Self.headerInset)
                }
                .scrollEdgeFade(fade)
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
            // The native titlebar buttons sit above this draggable area.
            Color.clear.frame(height: SettingsMetrics.headerHeight).allowsHitTesting(false)

            SettingsSearchField(
                query: $routerBinding.searchQuery,
                focus: $searchFocused,
                placeholder: L10n.text("搜索设置…"),
                identifier: "settings-global-search",
                surface: .settings
            )
            #if DEBUG
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Self.onSearchFrame?($0) }
            #endif
            .padding(.horizontal, SettingsMetrics.sidebarSearchInset)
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

    private func sidebarGroup(_ group: SettingsSidebarGroup, isFirst: Bool, compact: Bool,
                              proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: compact ? 0 : 2) {
            Text(group.title)
                .font(Font(DSTypography.Token.sectionHeader.font))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .padding(.horizontal, SettingsMetrics.sidebarRowInset)
                .padding(.top, isFirst ? 2 : (compact ? 8 : 14))
                .padding(.bottom, compact ? 2 : 4)

            ForEach(group.tabs) { tab in
                let selected = router.isSidebarTabSelected(tab)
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
        let isHovered = hoveredTab == id && !isSelected
        return Button {
            searchFocused = false
            select()
        } label: {
            SettingsIconLabel(spacing: SettingsMetrics.sidebarIconSpacing) {
                SettingsSidebarIcon(tab: icon)
                Text(title)
                    .settingsRowTitle()
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(Font(DSTypography.Token.body.font))
            .foregroundStyle(isSelected ? ThemeColor.kText : ThemeColor.kTextSubtle)
            .padding(.horizontal, SettingsMetrics.sidebarRowInset)
            .padding(.vertical, 4)
            .frame(minHeight: compact ? 29 : 33)
            .background(
                isSelected
                    ? SolidWindowPalette.sidebarSelected(scheme)
                    : (isHovered ? SolidWindowPalette.sidebarHover(scheme) : Color.clear),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { hovering in
            if hovering {
                hoveredTab = id
            } else if hoveredTab == id {
                hoveredTab = nil
            }
        }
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
                .font(Font(DSTypography.Token.body.font))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, SettingsMetrics.sidebarRowInset)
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
                                        .font(Font(DSTypography.Token.body.font))
                                        .settingsRowTitle()
                                        .foregroundStyle(ThemeColor.kText)
                                        .lineLimit(2)
                                        .truncationMode(.middle)
                                    Text(item.breadcrumb)
                                        .font(Font(DSTypography.Token.caption.font))
                                        .foregroundStyle(SettingsTextStyle.helper)
                                        .lineLimit(2)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, SettingsMetrics.sidebarRowInset)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressless)
                    }
                    .accessibilityIdentifier("settings-search-result-\(item.id)")
                }
            }
            .padding(.top, 4)
        }
    }
}

struct SettingsSidebarIcon: View {
    let tab: SettingsTab
    var size: CGFloat = SettingsMetrics.sidebarIconSize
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
        let usesHeader = size > 16
        let icon = Image(usesHeader ? tab.headerIconAsset : tab.sidebarIconAsset)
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

        if usesHeader {
            // The full-size exports include the white canvas outside the tile.
            icon.clipShape(RoundedRectangle(cornerRadius: size / 4, style: .circular))
        } else {
            icon
        }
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
