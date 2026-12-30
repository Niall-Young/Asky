#if DEBUG
import SwiftUI
import Theme
import Contracts

private struct SampleHover<Row: HoverableLauncherRow>: View {
    let row: Row
    @Environment(\.launcherSampleHover) private var enabled

    var body: some View { row.trackingHover(enabled: enabled) }
}

extension HoverableLauncherRow {
    func sampleHover() -> some View { SampleHover(row: self) }
}

struct DSLauncherWindowSample: View {
    @Bindable var samples: DSLauncherSamples
    var showActions = false
    private var primary: LauncherAction? {
        let rows = samples.results
        guard rows.indices.contains(samples.command) else { return nil }
        let item = rows[samples.command]
        return LauncherAction(title: item.title, icon: "magnifyingglass", actionIcon: .command(.searchCommand(item.kind)),
                              shortcut: LocalShortcutAction.execute.defaultShortcut.label, kind: .result(.open))
    }

    private var expanded: Bool { !samples.compact || showActions }

    var body: some View {
        LauncherGalleryWindow(samples: samples, height: expanded ? DSLauncherSizing.expanded : DSLauncherSizing.search,
                              showActions: showActions, supportsActions: expanded) {
            VStack(spacing: DSSpacing.none) {
                LauncherSampleBar(query: $samples.query, move: samples.move)
                    .onChange(of: samples.query) { samples.command = 0 }
                if expanded {
                    if samples.results.isEmpty {
                        SearchEmptyState(title: "没有匹配的结果")
                    } else {
                        LauncherScrollView(footerHeight: LauncherLayout.actionBarHeight) {
                            DSLauncherCommandList {
                                ForEach(Array(samples.results.enumerated()), id: \.element.id) { index, item in
                                    if index == 0 && samples.query.isEmpty {
                                        DSLauncherSectionHeader(title: L10n.text("常用推荐", table: .launcher))
                                    } else if index == (samples.query.isEmpty ? 1 : 0) {
                                        DSLauncherSectionHeader(title: L10n.text("搜索指令"), isFirst: index == 0)
                                    }
                                    ResultRow(result: item.result, selected: samples.command == index,
                                              keyword: nil, commandTag: item.alias)
                                        .sampleHover()
                                        .onTapGesture { samples.command = index }
                                }
                            }
                            .padding(.horizontal, LauncherLayout.listHorizontalPadding)
                            .padding(.bottom, LauncherLayout.listBottomPadding + LauncherLayout.actionBarHeight)
                        }
                        .overlay(alignment: .bottom) {
                            DSLauncherFooter(primary: primary, secondary: .menu,
                                             shortcut: LocalShortcutAction.launcherMore.defaultShortcut.label,
                                             perform: { _ in })
                        }
                    }
                }
            }
        }
        if !showActions {
            DSSegmentedControl(selection: $samples.compact, options: [(false, "展开"), (true, "紧凑")])
        }
    }
}

struct LauncherSampleBar: View {
    @Binding var query: String
    var scope: String?
    let move: (Int) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        DSLauncherCommandBar {
            if scope != nil { LauncherBackButton { query = "" } }
            else { DSLauncherMark() }
        } input: {
            LauncherSearchField(text: $query, fontSize: LauncherLayout.inputFontSize,
                                textColor: NSColor(ThemeColor.kText.color(for: scheme)),
                                placeholder: scope ?? L10n.text("搜索或输入你的任务"),
                                placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: scheme)),
                                backspaceOnEmpty: { false }, move: move, submit: { _ in }, automaticallyFocus: false)
        } trailing: {
            EmptyView()
        }
    }
}

struct DSLauncherSearchSample: View {
    @Bindable var samples: DSLauncherSamples
    private let items = [("新建窗口", "⌘ N"), ("打开…", "⌘ O"), ("关闭窗口", "⌘ W")]

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            let visible = items.filter { samples.menuQuery.isEmpty || $0.0.localizedCaseInsensitiveContains(samples.menuQuery) }
            LauncherSampleBar(query: $samples.menuQuery, scope: "搜索菜单项") { delta in
                samples.menuIndex = MenuSelectionNavigation.clampedIndex(current: samples.menuIndex,
                                                                          count: visible.count, delta: delta) ?? 0
            }
            .onChange(of: samples.menuQuery) { samples.menuIndex = 0 }
            DSLauncherCommandList {
                ForEach(visible.indices, id: \.self) { index in
                    let item = visible[index]
                    MenuItemResultRow(applicationPath: nil, title: item.0, menuPath: "文件",
                                      showsPath: true, shortcutBadge: item.1, selected: samples.menuIndex == index)
                        .sampleHover()
                        .onTapGesture { samples.menuIndex = index }
                }
            }
            .padding(.horizontal, LauncherLayout.listHorizontalPadding)
        }
    }
}
#endif
