import Contracts
import SwiftUI
import Theme
import ToolService

struct SnippetBrowser: View {
    @Bindable var model: LauncherModel

    var body: some View {
        Group {
            if model.snippetRows.isEmpty {
                SearchEmptyState(title: L10n.text(model.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.selectedTags.isEmpty
                                                   ? "暂无文本片段" : "没有匹配的文本片段", table: .launcher),
                                 symbol: .snippets)
                .padding(.bottom, LauncherLayout.actionBarHeight)
            } else {
                LauncherListDetail {
                    list
                } detail: {
                    if let snippet = model.selectedSnippet {
                        PluginDetail(text: snippet.content, metadata: metadata(snippet),
                                     chipSources: [SnippetCommand.categoryField],
                                     tagSources: ["keyword"]).id(snippet.id)
                    }
                }
            }
        }
        .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
    }

    private var list: some View {
        PluginList(selection: $model.selection, query: model.inputText, submit: { model.submit(.executeSelection) },
                   rows: model.snippetRows, iconBox: { _ in Snippet.listGlyph }) { snippet in
            ForEach(model.snippetOperations, id: \.self) { operation in
                let action = operation.action
                Button {
                    guard let position = model.snippetRows.firstIndex(where: { $0.id == snippet.id }) else { return }
                    model.selection = position
                    model.performSnippetOperation(operation)
                } label: { Text(action.localizedTitle) }
            }
        }
    }

    private func value(_ source: String, _ snippet: Snippet) -> String? {
        switch source {
        case "name": snippet.name
        case "keyword": snippet.listSubtitle
        case "shortcut": model.app.preferences.snippetHotKeys[snippet.id]?.label
        case "length": String(snippet.content.count)
        case "updated": snippet.updatedAt.formatted(.dateTime.year().month().day().hour().minute())
        default: snippet.attributes?[source]
        }
    }

    func metadata(_ snippet: Snippet) -> [PluginPage.Metadata] {
        let defaults: [PluginPage.Metadata] = [
            .init(label: "名称", source: "name"), .init(label: "别名", source: "keyword"),
            .init(label: "分类", source: "extra.category"),
            .init(label: "快捷键", source: "shortcut", keycap: true), .init(label: "字符数", source: "length"),
            .init(label: "修改时间", source: "updated")
        ]
        return defaults.compactMap { entry in
            guard let source = entry.source, let text = value(source, snippet), !text.isEmpty else { return nil }
            let label = !["name","keyword","shortcut"].contains(source) ? L10n.text(entry.label, table: .snippets) : L10n.text(entry.label)
            return .init(label: label, value: text, source: source, keycap: entry.keycap ?? false)
        }
    }
}
