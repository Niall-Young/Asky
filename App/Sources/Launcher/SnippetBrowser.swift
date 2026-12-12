import Contracts
import SwiftUI
import Theme

struct SnippetBrowser: View {
    let model: LauncherModel
    @State private var hoveredID: String?

    var body: some View {
        HStack(spacing: 0) {
            if model.snippetRows.isEmpty {
                Text(L10n.text(model.inputText.isEmpty ? "暂无文本片段" : "没有匹配的文本片段", table: .launcher))
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list.frame(width: 272)
                Rectangle().fill(ThemeColor.kBorder).frame(width: 1)
                    .padding(.top, 12).padding(.bottom, LauncherLayout.actionBarHeight + 12)
                if let snippet = model.selectedSnippet {
                    detail(snippet).id(snippet.id).padding(.bottom, LauncherLayout.actionBarHeight)
                }
            }
        }
        .mask {
            GeometryReader { geometry in
                let fade = LauncherLayout.actionBarHeight / max(1, geometry.size.height)
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: max(0, 1 - fade - 0.06)),
                    .init(color: .clear, location: max(0, 1 - fade * 0.35)),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: LauncherLayout.rowSpacing) {
                    ForEach(Array(model.snippetRows.enumerated()), id: \.element.id) { index, snippet in
                        if model.snippetRows.first?.isPinned == true,
                           index == 0 || model.snippetRows[index - 1].isPinned != snippet.isPinned {
                            Text(snippet.isPinned ? L10n.text("已置顶", table: .snippets) : L10n.text("文本片段"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .frame(height: LauncherLayout.sectionHeaderHeight)
                                .accessibilityAddTraits(.isHeader)
                        }
                        row(snippet, at: index).id(snippet.id)
                    }
                }
                .padding(.horizontal, LauncherLayout.listHorizontalPadding)
                .padding(.top, LauncherLayout.listTopPadding)
                .padding(.bottom, LauncherLayout.listBottomPadding + LauncherLayout.actionBarHeight)
                .overlay(alignment: .top) { Color.clear.frame(height: 0).id("snippet-origin") }
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.selection, initial: true) { _, index in
                if index == 0 { proxy.scrollTo("snippet-origin", anchor: .top) }
                else if let snippet = model.selectedSnippet { proxy.scrollTo(snippet.id, anchor: .center) }
            }
            .onChange(of: model.inputText) { _, _ in proxy.scrollTo("snippet-origin", anchor: .top) }
        }
    }

    private func row(_ snippet: Snippet, at index: Int) -> some View {
        let selected = model.selection == index
        return HStack(spacing: 12) {
            LauncherFunctionIcon(kind: .snippets)
                .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
            Text(snippet.name).font(.system(size: 14)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if snippet.hasKeyword {
                Text(snippet.normalizedKeyword).font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextSubtle).lineLimit(1).frame(maxWidth: 82, alignment: .trailing)
            }
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .frame(height: LauncherLayout.rowHeight)
        .background(hoveredID == snippet.id ? AnyShapeStyle(ThemeColor.kInteractionHover) :
                        selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredID = snippet.id } else if hoveredID == snippet.id { hoveredID = nil }
        }
        .onTapGesture { model.selection = index }
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.selection = index; model.submit(.executeSelection) })
        .contextMenu {
            ForEach(SnippetOperation.allCases, id: \.self) { operation in
                let action = operation.action(pinned: snippet.isPinned)
                Button(role: action.isNegative ? .destructive : nil) {
                    guard let position = model.snippetRows.firstIndex(where: { $0.id == snippet.id }) else { return }
                    model.selection = position
                    model.performSnippetOperation(operation)
                } label: { Text(action.localizedTitle) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
        .accessibilityAction { model.selection = index; model.submit(.executeSelection) }
    }

    private func detail(_ snippet: Snippet) -> some View {
        VStack(spacing: 20) {
            ScrollView {
                Text(snippet.content).textStyle(.resultPrimary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 24)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(ThemeColor.kBorder).frame(height: 1).padding(.horizontal, 24)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
                GridRow {
                    Text(L10n.text("名称"))
                    Text(snippet.name).frame(maxWidth: .infinity, alignment: .trailing).gridColumnAlignment(.trailing)
                }
                if snippet.hasKeyword { GridRow { Text(L10n.text("关键词")); Text(snippet.normalizedKeyword) } }
                if let shortcut = model.app.preferences.snippetHotKeys[snippet.id] {
                    GridRow { Text(L10n.text("快捷键")); LauncherActionKeyCap(value: shortcut.label) }
                }
                GridRow { Text(L10n.text("字符数", table: .snippets)); Text(String(snippet.content.count)) }
                GridRow {
                    Text(L10n.text("修改时间", table: .snippets))
                    Text(snippet.updatedAt, format: .dateTime.year().month().day().hour().minute())
                }
            }
            .font(.system(size: 14)).lineLimit(1).foregroundStyle(ThemeColor.kTextSubtlest)
            .padding(.horizontal, 24)
        }
        .padding(.vertical, 24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
