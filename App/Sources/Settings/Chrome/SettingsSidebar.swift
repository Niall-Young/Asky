import SwiftUI
import Theme
import ToolService

/// Grouped navigation and global search (⌘F).
struct SettingsSidebar: View {
    nonisolated private static let maxFadeHeight: CGFloat = 64

    @Bindable var app: AppModel
    let subpageChrome: SettingsSubpageChrome
    let updateChrome: () -> Void

    @State private var plugins: [InstalledPlugin] = []
    @State private var hoveredTab: SettingsTab?
    @State private var hoveredSearchID: String?
    @State private var bottomFadeHeight: CGFloat = 0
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

    var body: some View {
        @Bindable var routerBinding = app.settingsRouter
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                SettingsTitlebarDragArea()
                Text(NSLocalizedString("Settings", comment: ""))
                    .font(.system(size: SettingsMetrics.pageTitleSize, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .padding(.horizontal, 18)
                    .allowsHitTesting(false)
            }
            .frame(height: SettingsMetrics.headerHeight)

            SettingsSearchField(
                query: $routerBinding.searchQuery,
                focus: $searchFocused,
                placeholder: "搜索设置…",
                identifier: "settings-global-search",
                width: nil
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .onSubmit {
                if let first = searchResults.first { openResult(first) }
            }
            .onExitCommand {
                if !router.searchQuery.isEmpty {
                    router.searchQuery = ""
                }
                searchFocused = false
            }

            GeometryReader { bounds in
                let compact = bounds.size.height < 566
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
                        .padding(.bottom, 14)
                        .onGeometryChange(for: CGFloat.self) { content in
                            guard let viewport = content.bounds(of: .scrollView) else { return 0 }
                            return min(Self.maxFadeHeight, max(0, content.size.height - viewport.maxY))
                        } action: { height in
                            bottomFadeHeight = height
                        }
                    }
                    .mask {
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black.opacity(0.8), location: 0.35),
                                    .init(color: .black.opacity(0.2), location: 0.75),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .top, endPoint: .bottom
                            )
                            .frame(height: bottomFadeHeight)
                        }
                    }
                    .id(isSearching)
                }
            }
        }
        .background {
            if reduceTransparency || contrast == .increased {
                SolidWindowPalette.sidebarBackground(scheme)
            } else {
                ZStack {
                    LegacyBackdropBlur(scheme: scheme, material: .popover)
                    SolidWindowPalette.sidebarFrostedWash(scheme)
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

    private func sidebarGroup(_ group: SettingsSidebarGroup, isFirst: Bool, compact: Bool,
                              proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: compact ? 0 : 2) {
            Text(group.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .padding(.horizontal, 10)
                .padding(.top, isFirst ? 2 : (compact ? 8 : 14))
                .padding(.bottom, compact ? 2 : 4)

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
                                // Keep the newly selected row above the fade, leaving visible rows in place.
                                if let viewport = row.bounds(of: .scrollView),
                                   viewport.maxY < row.size.height + Self.maxFadeHeight {
                                    let travel = max(1, viewport.height - row.size.height)
                                    let anchor = UnitPoint(x: 0.5, y: max(0, 1 - Self.maxFadeHeight / travel))
                                    proxy.scrollTo(tab, anchor: anchor)
                                } else {
                                    proxy.scrollTo(tab)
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
