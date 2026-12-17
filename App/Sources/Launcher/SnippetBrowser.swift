import Contracts
import SwiftUI
import Theme

struct SnippetBrowser: View {
    let model: LauncherModel

    var body: some View {
        HStack(spacing: 0) {
            if model.snippetRows.isEmpty {
                SearchEmptyState(title: L10n.text(model.inputText.isEmpty ? "暂无文本片段" : "没有匹配的文本片段", table: .launcher))
            } else {
                list.frame(width: 272)
                Rectangle().fill(ThemeColor.kBorder).frame(width: 1)
                    .padding(.top, 12).padding(.bottom, LauncherLayout.actionBarHeight + 12)
                if let snippet = model.selectedSnippet {
                    detail(snippet).id(snippet.id).padding(.bottom, LauncherLayout.actionBarHeight)
                }
            }
        }
        .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
    }

    private var list: some View {
        PluginList(model: model, rows: model.snippetRows) { snippet in
            ForEach(model.snippetOperations, id: \.self) { operation in
                let action = operation.action
                Button(role: action.isNegative ? .destructive : nil) {
                    guard let position = model.snippetRows.firstIndex(where: { $0.id == snippet.id }) else { return }
                    model.selection = position
                    model.performSnippetOperation(operation)
                } label: { Text(action.localizedTitle) }
            }
        }
    }

    private func detail(_ snippet: Snippet) -> some View {
        VStack(spacing: 20) {
            LauncherScrollView(topInset: GlassWindowLayout.contentInset, continuousText: true) {
                Text(snippet.content).textStyle(.resultPrimary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, GlassWindowLayout.contentInset)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(ThemeColor.kBorder).frame(height: 1).padding(.horizontal, GlassWindowLayout.contentInset)
            PreviewInformation(
                .init(L10n.text("名称")) { Text(snippet.name) },
                snippet.hasKeyword ? .init(L10n.text("关键词")) { Text(snippet.normalizedKeyword) } : nil,
                model.app.preferences.snippetHotKeys[snippet.id].map { shortcut in
                    .init(L10n.text("快捷键")) { LauncherActionKeyCap(value: shortcut.label) }
                },
                .init(L10n.text("字符数", table: .snippets)) { Text(String(snippet.content.count)) },
                .init(L10n.text("修改时间", table: .snippets)) {
                    Text(snippet.updatedAt, format: .dateTime.year().month().day().hour().minute())
                }
            )
            .lineLimit(1)
        }
        .padding(.vertical, GlassWindowLayout.contentInset).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
