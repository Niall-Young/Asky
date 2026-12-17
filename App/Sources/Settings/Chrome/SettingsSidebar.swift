import SwiftUI
import Theme
import ToolService

/// Grouped navigation and global search (⌘F).
struct SettingsSidebar: View {
    nonisolated private static let maxFadeHeight: CGFloat = 64

    private static let searchBottomPadding: CGFloat = 10
    private static let headerInset = SettingsMetrics.headerHeight + SettingsMetrics.controlHeight + searchBottomPadding

    @Bindable var app: AppModel
    let subpageChrome: SettingsSubpageChrome
    let updateChrome: () -> Void

    @State private var plugins: [InstalledPlugin] = []
    @State private var hoveredTab: SettingsTab?
    @State private var hoveredSearchID: String?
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
        GeometryReader { bounds in
            let compact = bounds.size.height - Self.headerInset < 566
            ScrollViewReader { proxy in
                SearchResultsScrollView(topFade: 0, bottomFade: Self.maxFadeHeight) {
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
                    .settingsScrollContent()
                }
                .mask { headerFade }
                .settingsScrollIndicator(topInset: Self.headerInset)
                .id(isSearching)
            }
        }
        .overlay(alignment: .top) { header }
        .background {
            if !usesTransparency {
                SolidWindowPalette.sidebarBackground(scheme)
            } else {
                ZStack(alignment: .bottom) {
                    LegacyBackdropBlur(scheme: scheme, material: .popover)
                    SolidWindowPalette.sidebarFrostedWash(scheme)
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
        .onChange(of: router.selectedTab.plugin.map(app.systemPlugins.installed)) { _, installed in
            if installed == false { router.selectTab(router.selectedTab) }
        }
        .onChange(of: router.selectedTab) { _, _ in
            updateChrome()
        }
        .onChange(of: router.extensionPath) { _, _ in updateChrome() }
        .onChange(of: router.dataAndMCPPath) { _, _ in updateChrome() }
        .onChange(of: router.focusSearchNonce) { _, _ in
            searchFocused = true
        }
        .onChange(of: app.preferences.appearance) { _, _ in updateChrome() }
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
            .environment(\.settingsInputFill, usesTransparency
                         ? SolidWindowPalette.settingsInputBackground(scheme).opacity(0.55) : nil)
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

            ForEach(group.tabs.filter { $0.plugin.map(app.systemPlugins.installed) ?? true }) { tab in
                let isSelected = router.selectedTab == tab
                let isHovered = hoveredTab == tab && !isSelected
                Button {
                    searchFocused = false
                    if isSelected { subpageChrome.popToRoot() }
                    router.selectTab(tab)
                } label: {
                    HStack(spacing: 9) {
                        sidebarIcon(tab.iconAsset, size: 16)
                        Text(tab.title)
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
                            : (isHovered ? SolidWindowPalette.sidebarHover(scheme) : Color.clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .sidebarHeaderBlur(inset: Self.headerInset)
                .onHover { hovering in
                    if hovering {
                        hoveredTab = tab
                    } else if hoveredTab == tab {
                        hoveredTab = nil
                    }
                }
                .accessibilityLabel(tab.title)
                .accessibilityIdentifier("settings-sidebar-\(tab.rawValue)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .id(tab)
                .background {
                    if isSelected {
                        GeometryReader { row in
                            Color.clear.onAppear {
                                // Keep the selection between the pinned header and the bottom fade.
                                guard let viewport = row.bounds(of: .scrollView) else { return }
                                let travel = max(1, viewport.height - row.size.height)
                                if viewport.minY + Self.headerInset > 0 {
                                    proxy.scrollTo(tab, anchor: UnitPoint(x: 0.5, y: Self.headerInset / travel))
                                } else if viewport.maxY < row.size.height + Self.maxFadeHeight {
                                    let anchor = UnitPoint(x: 0.5, y: max(0, 1 - Self.maxFadeHeight / travel))
                                    proxy.scrollTo(tab, anchor: anchor)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func sidebarIcon(_ asset: String, size: CGFloat) -> some View {
        Image(asset)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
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
                    let isHovered = hoveredSearchID == item.id
                    Button {
                        openResult(item)
                    } label: {
                        HStack(alignment: .center, spacing: 9) {
                            sidebarIcon(item.iconAsset, size: 15)
                                .foregroundStyle(ThemeColor.kIconSubtle)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.system(size: 13.5))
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
                        .background(
                            isHovered ? SolidWindowPalette.sidebarHover(scheme) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressless)
                    .sidebarHeaderBlur(inset: Self.headerInset)
                    .onHover { hovering in
                        if hovering {
                            hoveredSearchID = item.id
                        } else if hoveredSearchID == item.id {
                            hoveredSearchID = nil
                        }
                    }
                    .accessibilityIdentifier("settings-search-result-\(item.id)")
                }
            }
            .padding(.top, 4)
        }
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
