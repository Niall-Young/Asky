#if DEBUG
import SwiftUI
import Contracts
import ToolService

struct DSLauncherDetailSample: View {
    @Bindable var samples: DSLauncherSamples
    @State private var query = ""
    @State private var iconName = ""
    private struct Tile: PluginListRow {
        let listTitle: String
        let listIcon: PluginIcon?
        var listSubtitle: String? { nil }
        var listGroup: String? { nil }
        var id: String { listTitle }
    }

    private let tiles: [Tile] = [
        Tile(listTitle: "链接", listIcon: .link), Tile(listTitle: "浏览器", listIcon: .globe),
        Tile(listTitle: "搜索", listIcon: .search), Tile(listTitle: "书签", listIcon: .bookmark),
        Tile(listTitle: "收藏", listIcon: .star), Tile(listTitle: "日历", listIcon: .calendar),
        Tile(listTitle: "文件夹", listIcon: .folder), Tile(listTitle: "剪贴板", listIcon: .clipboard)
    ]

    private var contacts: [SearchResult] {
        ["林知远", "陈予安", "杨清", "沈心语", "周嘉言"].enumerated().compactMap { index, name in
            guard query.isEmpty || name.contains(query) else { return nil }
            var result = SearchResult(source: .contact, target: TargetRef(kind: "contact", identifier: String(index)),
                                      title: name, actions: [.open])
            result.contact = .init(phoneFields: [.init("+1 202 555 010\(index)")],
                                   emailFields: [.init("design\(index)@example.com")],
                                   organization: "Asky", thumbnailImageData: nil)
            return result
        }
    }

    var body: some View {
        let rows = contacts
        let selected = rows.indices.contains(samples.document) ? rows[samples.document] : nil
        LauncherGalleryWindow(samples: samples, contact: selected) {
            VStack(spacing: DSSpacing.none) {
                LauncherSampleBar(query: $query, scope: "搜索联系人") { delta in
                    samples.document = MenuSelectionNavigation.clampedIndex(current: samples.document,
                                                                            count: rows.count, delta: delta) ?? 0
                }
                .onChange(of: query) { samples.document = 0 }
                if let selected, let info = selected.contact {
                    DSLauncherListDetail {
                        LauncherScrollView(footerHeight: LauncherLayout.actionBarHeight) {
                            DSLauncherCommandList {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                    ResultRow(result: row, selected: samples.document == index, keyword: nil, compact: true)
                                        .sampleHover()
                                        .onTapGesture { samples.document = index }
                                }
                            }
                            .padding(.horizontal, LauncherLayout.listHorizontalPadding)
                            .padding(.top, LauncherLayout.listTopPadding)
                        }
                    } detail: {
                        ContactPreview(title: selected.title, contact: info)
                            .padding(.bottom, LauncherLayout.actionBarHeight)
                    }
                    .overlay(alignment: .bottom) {
                        DSLauncherFooter(primary: .init(title: "在通讯录中打开", icon: "arrow.up.right",
                                                        actionIcon: .application(bundleID: "com.apple.AddressBook"),
                                                        shortcut: LocalShortcutAction.execute.defaultShortcut.label,
                                                        kind: .result(.open)),
                                         secondary: .menu, shortcut: LocalShortcutAction.launcherMore.defaultShortcut.label,
                                         perform: { _ in })
                    }
                } else {
                    SearchEmptyState(title: "没有匹配的结果")
                }
            }
        }
        HStack(spacing: DSSpacing.lg) {
            PluginList(selection: $samples.tile, query: "", submit: {}, rows: tiles, columns: 4) { _ in EmptyView() }
                .frame(height: 2 * DSLauncherSizing.gridRow + DSSpacing.lg + LauncherLayout.actionBarHeight)
            DSIconInput(text: $iconName, placeholder: L10n.text("名称"), variant: .launcher,
                        picker: DSIconPicker(symbols: QuicklinkIconCatalog.symbols, selection: $samples.symbol))
        }
    }
}

struct DSLauncherAnswersSample: View {
    @Bindable var samples: DSLauncherSamples
    @Environment(\.colorScheme) private var scheme
    @State private var hovered: Int?

    var body: some View {
        let formula = "1,280 * 0.85"
        let pairs = [
            DSLauncherAnswerPair(source: formula, sourceLabel: "算式", target: "1,088", targetLabel: "结果",
                                 expression: AnswerPairView.formattedExpression(formula, in: scheme), compact: true),
            DSLauncherAnswerPair(source: "42 km", sourceLabel: "千米", target: "26.098 mi", targetLabel: "英里"),
            DSLauncherAnswerPair(source: "23:30", sourceLabel: "伦敦  UTC", target: "07:30", targetLabel: "上海  UTC+8",
                                 detail: "次日  +8 h")
        ]
        VStack(spacing: DSSpacing.none) {
            ForEach(pairs.indices, id: \.self) { index in
                pair(pairs[index], index)
            }
        }
        .padding(.horizontal, DSSpacing.sm)
    }

    private func pair(_ value: DSLauncherAnswerPair, _ index: Int) -> some View {
        var card = value
        card.selected = samples.answer == index
        card.hovered = hovered == index
        return card.onTapGesture { samples.answer = index }
            .onHover { inside in
                if inside { hovered = index } else if hovered == index { hovered = nil }
            }
    }
}
#endif
