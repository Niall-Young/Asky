import SwiftUI
import Theme

/// Reorganized 8-tab Settings sidebar with top global search (`⌘F`).
struct SettingsSidebar: View {
    @Bindable var app: AppModel
    let subpageChrome: SettingsSubpageChrome
    let updateChrome: () -> Void

    @State private var hoveredTab: SettingsTab?
    @State private var hoveredSearchID: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var router: SettingsRouter { app.settingsRouter }

    private var isSearching: Bool {
        !router.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchResults: [SettingsSearchItem] {
        SettingsSearchIndex.search(router.searchQuery, app: app)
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
            .onExitCommand {
                if !router.searchQuery.isEmpty {
                    router.searchQuery = ""
                }
                searchFocused = false
            }

            ScrollView {
                if isSearching {
                    searchResultsList
                        .padding(.horizontal, 10)
                        .padding(.bottom, 14)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(SettingsSidebarGroup.allCases.enumerated()), id: \.element) { index, group in
                            sidebarGroup(group, isFirst: index == 0)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 14)
                }
            }
        }
        .background(SolidWindowPalette.sidebarBackground(scheme).ignoresSafeArea())
        .onChange(of: router.selectedTab) { _, _ in
            subpageChrome.popToRoot()
            updateChrome()
        }
        .onChange(of: router.extensionPath) { _, _ in updateChrome() }
        .onChange(of: router.dataAndMCPPath) { _, _ in updateChrome() }
        .onChange(of: router.focusSearchNonce) { _, _ in
            searchFocused = true
        }
        .onChange(of: app.preferences.appearance) { _, _ in updateChrome() }
    }

    private func sidebarGroup(_ group: SettingsSidebarGroup, isFirst: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(group.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .padding(.horizontal, 10)
                .padding(.top, isFirst ? 6 : 16)
                .padding(.bottom, 4)

            ForEach(group.tabs) { tab in
                let isSelected = router.selectedTab == tab
                let isHovered = hoveredTab == tab && !isSelected
                Button {
                    if isSelected {
                        subpageChrome.popToRoot()
                        router.popActiveTabToRoot()
                    } else {
                        router.selectTab(tab)
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(tab.iconAsset)
                            .renderingMode(.template)
                            .resizable()
                            .frame(width: 16, height: 16)
                        Text(tab.title)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: SettingsMetrics.rowTitleSize, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? ThemeColor.kText : ThemeColor.kTextSubtle)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(minHeight: 34)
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
                .accessibilityLabel(tab.title)
                .accessibilityIdentifier("settings-sidebar-\(tab.rawValue)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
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
                        router.navigate(to: item.destination)
                        router.searchQuery = ""
                        searchFocused = false
                    } label: {
                        HStack(alignment: .center, spacing: 9) {
                            Image(item.iconAsset)
                                .renderingMode(.template)
                                .resizable()
                                .frame(width: 15, height: 15)
                                .foregroundStyle(ThemeColor.kIconSubtle)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(ThemeColor.kText)
                                    .lineLimit(1)
                                Text(item.breadcrumb)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(ThemeColor.kTextSubtlest)
                                    .lineLimit(1)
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
