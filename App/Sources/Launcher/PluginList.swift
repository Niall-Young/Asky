import Contracts
import SwiftUI
import Theme
import ToolService

protocol PluginListRow: Identifiable where ID == String {
    var listIcon: PluginIcon? { get }
    var listTitle: String { get }
    var listSubtitle: String? { get }
    var listGroup: String? { get }
}

extension Snippet: PluginListRow {
    static let listGlyph = "news"

    var listIcon: PluginIcon? { nil }
    var listTitle: String { name }
    var listSubtitle: String? { hasKeyword ? normalizedKeyword : nil }
    var listGroup: String? { nil }
}

extension PluginPage.Item: PluginListRow {
    var listIcon: PluginIcon? { icon }
    var listTitle: String { title }
    var listSubtitle: String? { subtitle }
    var listGroup: String? { section }
}

struct LauncherListGlyph: View {
    let symbol: String
    var failed = false

    var body: some View {
        Image(mingCute: symbol, size: 18)
            .foregroundStyle(failed ? ThemeColor.kTextNegative : ThemeColor.kIconSubtle)
            .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
    }
}

typealias LauncherListDetail<ListContent: View, Detail: View> = DSLauncherListDetail<ListContent, Detail>

struct PluginList<Row: PluginListRow, Menu: View>: View {
    @Environment(LauncherModel.self) private var launcher: LauncherModel?
    @Binding var selection: Int
    let query: String
    let submit: () -> Void
    let rows: [Row]
    var columns = 1
    var subtitle: ((Row) -> String?)? = nil
    /// Clipboard-style leading artwork: a neutral box holding one MingCute glyph.
    var iconBox: ((Row) -> String?)? = nil
    var failed: ((Row) -> Bool)? = nil
    @ViewBuilder let menu: (Row) -> Menu
    @State private var hoveredID: String?
    @State private var pointerSelection: Int?

    var body: some View {
        let search = LauncherListSearch.plugin(query: query, tags: launcher?.selectedTags ?? [])
        ScrollViewReader { proxy in
            LauncherScrollView(footerHeight: LauncherLayout.actionBarHeight, origin: "plugin-list-origin", search: search) {
                DSLauncherGrid(columns: columns) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                        if columns == 1, let group = item.listGroup, index == 0 || rows[index - 1].listGroup != group {
                            DSLauncherSectionHeader(title: group, isFirst: index == 0)
                        }
                        row(item, at: index).id(item.id)
                    }
                }
                .padding(.horizontal, LauncherLayout.listHorizontalPadding)
                .padding(.top, columns == 1 && rows.first?.listGroup != nil ? 0 : LauncherLayout.listTopPadding)
                .padding(.bottom, LauncherLayout.listBottomPadding + LauncherLayout.actionBarHeight)
            }
            .onChange(of: search) { pointerSelection = nil }
            .onChange(of: selection, initial: true) { previous, index in
                // A fresh list already starts at the top. A deferred origin scroll can undo
                // the first user scroll while SwiftUI finishes laying out the new page.
                if previous == 0 && index == 0 { return }
                let fromPointer = pointerSelection == index
                pointerSelection = nil
                if fromPointer { return }
                if index == 0 { proxy.scrollTo("plugin-list-origin", anchor: .top) }
                else if rows.indices.contains(index) { proxy.scrollTo(rows[index].id, anchor: .center) }
            }
        }
    }

    private func row(_ item: Row, at index: Int) -> some View {
        let selected = selection == index
        let stacked = columns > 1 && item.listIcon != nil
        let boxSymbol = item.listIcon == nil ? iconBox?(item) : nil
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 3))
            : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            if let icon = item.listIcon {
                Image(mingCute: icon.symbol, size: stacked ? 16 : 18)
                    .frame(width: stacked ? LauncherIconTile.size : LauncherLayout.rowIconSize,
                           height: stacked ? LauncherIconTile.size : LauncherLayout.rowIconSize)
                    .foregroundStyle(ThemeColor.kIcon)
                    .accessibilityHidden(true)
                    .padding(.trailing, stacked ? 0 : LauncherLayout.rowIconSpacing)
            } else if let boxSymbol {
                LauncherListGlyph(symbol: boxSymbol, failed: failed?(item) == true)
                    .padding(.trailing, LauncherLayout.rowIconSpacing)
            }
            Text(item.listTitle)
                .font(LauncherTypography.rowTitle)
                .foregroundStyle(ThemeColor.kText)
                .truncationMode(.middle)
            if let subtitle = subtitle?(item) ?? item.listSubtitle {
                if !stacked { Spacer(minLength: DSLauncherSizing.accessoryInset) }
                Text(subtitle)
                    .font(LauncherTypography.rowSubtitle)
                    .truncationMode(.middle)
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
        }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: stacked ? .center : .leading)
            .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
            .frame(height: columns > 1 ? DSLauncherSizing.gridRow : LauncherLayout.rowHeight)
            .background { DSLauncherSelectionBackground(selected: selected, hovered: hoveredID == item.id) }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hoveredID = item.id } else if hoveredID == item.id { hoveredID = nil }
            }
            .onTapGesture {
                if selection != index {
                    pointerSelection = index
                    selection = index
                }
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if selection != index {
                    pointerSelection = index
                    selection = index
                }
                submit()
            })
            .contextMenu {
                menu(item)
            }
            .overlay {
                if let launcher {
                    LauncherSecondaryClick {
                        guard !launcher.hasStaleResults,
                              rows.indices.contains(index), rows[index].id == item.id else { return }
                        if selection != index {
                            pointerSelection = index
                            selection = index
                        }
                        launcher.openActionsMenu(fromRow: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("plugin-list-" + item.id)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
            .accessibilityAction { selection = index; submit() }
    }
}
