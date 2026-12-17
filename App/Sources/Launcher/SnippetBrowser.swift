import Contracts
import SwiftUI
import Theme
import ToolService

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
                    PluginDetail(text: snippet.content, metadata: metadata(snippet)).id(snippet.id)
                }
            }
        }
        .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
    }

    private var list: some View {
        PluginList(model: model, rows: model.snippetRows, columns: layout?.gridColumns ?? 1, subtitle: { item in
            layout?.subtitle.flatMap { value($0, item) }
        }) { snippet in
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

    private var layout: SystemPlugin.SnippetInterface? { model.app.systemPlugins.snippets?.interface }

    private func value(_ source: String, _ snippet: Snippet) -> String? {
        switch source {
        case "name": snippet.name
        case "keyword": snippet.hasKeyword ? snippet.normalizedKeyword : nil
        case "shortcut": model.app.preferences.snippetHotKeys[snippet.id]?.label
        case "length": String(snippet.content.count)
        case "updated": snippet.updatedAt.formatted(.dateTime.year().month().day().hour().minute())
        default: snippet.attributes?[source]
        }
    }

    func metadata(_ snippet: Snippet) -> [PluginPage.Metadata] {
        let defaults: [PluginPage.Metadata] = [
            .init(label: "名称", source: "name"), .init(label: "关键词", source: "keyword"),
            .init(label: "快捷键", source: "shortcut", keycap: true), .init(label: "字符数", source: "length"),
            .init(label: "修改时间", source: "updated")
        ]
        return (layout?.metadata ?? defaults).compactMap { entry in
            guard model.app.showsSnippetField(entry.visibleWhen), let source = entry.source, let text = value(source, snippet), !text.isEmpty else { return nil }
            let label = !["name","keyword","shortcut"].contains(source) ? L10n.text(entry.label, table: .snippets) : L10n.text(entry.label)
            return .init(label: label, value: text, keycap: entry.keycap ?? false)
        }
    }
}
