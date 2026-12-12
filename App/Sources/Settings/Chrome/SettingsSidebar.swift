import SwiftUI
import Theme
import ToolService

/// Grouped navigation and global search (⌘F).
struct SettingsSidebar: View {
    @Bindable var app: AppModel
    let subpageChrome: SettingsSubpageChrome
    let updateChrome: () -> Void

    @State private var plugins: [InstalledPlugin] = []
    @State private var hoveredTab: SettingsTab?
    @State private var hoveredSearchID: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme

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
                        if isSearching {
                            searchResultsList
                                .padding(.horizontal, 10)
                                .padding(.bottom, 14)
                        } else {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(SettingsSidebarGroup.allCases.enumerated()), id: \.element) { index, group in
                                    sidebarGroup(group, isFirst: index == 0, compact: compact)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.bottom, 14)
                        }
                    }
                    .id(isSearching)
                    .onChange(of: isSearching ? nil : router.selectedTab, initial: true) { _, tab in
                        if let tab { proxy.scrollTo(tab) }
                    }
                }
            }
        }
        .background(SolidWindowPalette.sidebarBackground(scheme).ignoresSafeArea())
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

    private func sidebarGroup(_ group: SettingsSidebarGroup, isFirst: Bool, compact: Bool) -> some View {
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
                        SettingsTile(tab: tab)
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
                            : (isHovered ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear),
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
                .id(tab)
                .accessibilityLabel(tab.title)
                .accessibilityIdentifier("settings-sidebar-\(tab.rawValue)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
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
                    let isHovered = hoveredSearchID == item.id
                    Button {
                        openResult(item)
                    } label: {
                        HStack(alignment: .center, spacing: 9) {
                            SettingsTile(asset: item.iconAsset)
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
                            isHovered ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear,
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

/// The same glyph identifies a page in navigation, search and backup selection.
struct SettingsTile: View {
    let asset: String

    init(asset: String) { self.asset = asset }
    init(tab: SettingsTab) { asset = tab.iconAsset }

    private var tint: Color {
        switch asset {
        case "Settings-data", "Settings-mcp", "Settings-model", "MingCute-chat_2": ToolIconPalette.purple
        case "Settings-snippets": .brown
        case "Settings-terminal", "MingCute-lock": .gray
        case "Settings-windows", "Settings-sources": ToolIconPalette.teal
        case "Settings-plugins": ToolIconPalette.green
        case "Settings-systemActions", "Calculator": ToolIconPalette.orange
        case "Settings-clipboard", "Settings-hotkey": ToolIconPalette.indigo
        case "MingCute-layers": ToolIconPalette.pink
        case "Settings-advanced", "Settings-about", "Settings-keywords": .gray
        default: ToolIconPalette.blue
        }
    }

    var body: some View {
        Image(asset)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 16, height: 16)
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }
}
