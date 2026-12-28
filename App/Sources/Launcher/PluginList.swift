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

struct LauncherListDetail<ListContent: View, Detail: View>: View {
    @ViewBuilder let list: ListContent
    @ViewBuilder let detail: Detail

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: 272)
            Rectangle().fill(ThemeColor.kBorder).frame(width: 1)
                .padding(.top, 12).padding(.bottom, LauncherLayout.actionBarHeight + 12)
            detail
        }
    }
}

struct PluginList<Row: PluginListRow, Menu: View>: View {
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
        ScrollViewReader { proxy in
            LauncherScrollView(footerHeight: LauncherLayout.actionBarHeight, origin: "plugin-list-origin") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns),
                          spacing: LauncherLayout.rowSpacing) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                        if columns == 1, let group = item.listGroup, index == 0 || rows[index - 1].listGroup != group {
                            Text(group)
                                .font(LauncherTypography.sectionHeader)
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
                                .padding(.top, 6)
                                .padding(.bottom, 4)
                                .frame(height: LauncherLayout.sectionHeaderHeight, alignment: .bottom)
                        }
                        row(item, at: index).id(item.id)
                    }
                }
                .padding(.horizontal, LauncherLayout.listHorizontalPadding)
                .padding(.top, LauncherLayout.listTopPadding)
                .padding(.bottom, LauncherLayout.listBottomPadding + LauncherLayout.actionBarHeight)
            }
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
            .onChange(of: query) { _, _ in
                pointerSelection = nil
                proxy.scrollTo("plugin-list-origin", anchor: .top)
            }
        }
    }

    private func row(_ item: Row, at index: Int) -> some View {
        let selected = selection == index
        let stacked = columns > 1 && item.listIcon != nil
        let boxSymbol = item.listIcon == nil ? iconBox?(item) : nil
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 3))
            : AnyLayout(HStackLayout(spacing: boxSymbol == nil ? nil : LauncherLayout.iconSpacing))
        return layout {
            if let icon = item.listIcon {
                Image(mingCute: icon.symbol, size: 16)
                    .frame(width: 16, height: 16)
                    .foregroundStyle(ThemeColor.kIcon)
                    .accessibilityHidden(true)
            } else if let boxSymbol {
                LauncherListGlyph(symbol: boxSymbol, failed: failed?(item) == true)
            }
            Text(item.listTitle)
                .font(LauncherTypography.rowTitle)
                .foregroundStyle(ThemeColor.kText)
                .truncationMode(.middle)
            if let subtitle = subtitle?(item) ?? item.listSubtitle {
                if !stacked { Spacer() }
                Text(subtitle)
                    .font(LauncherTypography.rowSubtitle)
                    .truncationMode(.middle)
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
        }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: stacked ? .center : .leading)
            .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
            .frame(height: columns > 1 ? 70 : LauncherLayout.rowHeight)
            .background(selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) :
                            hoveredID == item.id ? AnyShapeStyle(ThemeColor.kBackgroundHover) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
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
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("plugin-list-" + item.id)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
            .accessibilityAction { selection = index; submit() }
    }
}
