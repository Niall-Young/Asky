import SwiftUI
import Theme
import ToolService

struct PluginContentView: View {
    @Bindable var model: LauncherModel
    let session: PluginUISession
    let page: PluginPage

    var body: some View {
        Group {
            if page.type == "detail" {
                PluginDetail(title: page.title, text: page.text ?? "", metadata: page.metadata ?? [], markdown: true)
            } else if session.rows.isEmpty {
                SearchEmptyState(title: page.empty ?? L10n.text("没有匹配结果", table: .plugins), symbol: .plugin)
                    .padding(.bottom, LauncherLayout.actionBarHeight)
            } else {
                HStack(spacing: 0) {
                    let split = session.rows.contains { $0.detail != nil || $0.metadata != nil }
                    PluginList(selection: $model.selection, query: model.inputText, submit: { model.submit(.executeSelection) },
                               rows: session.rows, columns: page.type == "grid" ? page.columns ?? 4 : 1) { row in
                        let actions = (row.actions ?? []) + (page.actions ?? [])
                        ForEach(actions.indices, id: \.self) { index in
                            if let title = actions[index].section {
                                if actions.firstIndex(where: { $0.section == title }) == index {
                                    Menu(title) {
                                        ForEach(actions.indices.filter { actions[$0].section == title }, id: \.self) { i in
                                            button(row, actions[i], i)
                                        }
                                    }
                                }
                            } else { button(row, actions[index], index) }
                        }
                    }
                    .frame(width: split ? 272 : nil)
                    if split {
                        Divider().padding(.bottom, LauncherLayout.actionBarHeight)
                        if session.rows.indices.contains(model.selection) {
                            let item = session.rows[model.selection]
                            PluginDetail(text: item.detail ?? "", metadata: item.metadata ?? [], markdown: true).id(item.id)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
    }

    private func button(_ row: PluginPage.Item, _ action: PluginPage.Action, _ index: Int) -> some View {
        Button(action.title) {
            guard let position = session.rows.firstIndex(where: { $0.id == row.id }) else { return }
            model.selection = position
            session.invoke(index)
        }
    }
}

struct PluginFormView: View {
    let model: LauncherModel
    @Bindable var session: PluginUISession
    let page: PluginPage
    var body: some View {
        LauncherFormLayout(canSubmit: !session.actions.isEmpty, error: session.validation,
                           cancel: model.leaveCommand, submit: { session.invoke(0) }) {
            PluginFields(nodes: page.fields ?? [], focused: $session.focusedField, binding: { field in
                Binding(get: { session.values[field.id] ?? field.defaultValue },
                        set: { session.change(field, to: $0) })
            }, submit: { session.invoke(0) })
        }
    }
}

struct PluginDetail: View {
    var title: String? = nil
    let text: String
    var metadata: [PluginPage.Metadata] = []
    var metadataLineLimit = 1
    var monospaced = false
    var markdown = false
    /// Metadata sources rendered as tag pills instead of plain text.
    var chipSources: Set<String> = []
    var tagSources: Set<String> = []

    private var content: Text {
        if markdown, let formatted = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(formatted)
        }
        return Text(verbatim: text)
    }

    var body: some View {
        PreviewDetailPane(showsMetadata: !metadata.isEmpty) {
            let overlap = metadata.isEmpty ? LauncherLayout.actionBarHeight + GlassWindowLayout.contentInset : 0
            LauncherScrollView(topInset: GlassWindowLayout.contentInset,
                               footerHeight: metadata.isEmpty ? LauncherLayout.actionBarHeight : 0,
                               continuousText: true) {
                // Measure title and body as one scroll document.
                VStack(alignment: .leading, spacing: 0) {
                    if let title, !title.isEmpty {
                        Text(verbatim: title).font(.headline).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, GlassWindowLayout.contentInset)
                            .padding(.bottom, 8)
                    }
                    Group {
                        if monospaced { content.font(.system(size: 13, design: .monospaced)) }
                        else { content.textStyle(.resultPrimary) }
                    }
                        .textSelection(.enabled)
                        .environment(\.openURL, OpenURLAction { _ in .discarded })
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                }
                .padding(.bottom, overlap)
            }
            .padding(.bottom, -overlap)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } metadata: {
            let rows = metadata.map { entry in
                PreviewInformation.Row(entry.label) {
                    if entry.keycap == true { LauncherActionKeyCap(value: entry.value ?? "") }
                    else if let source = entry.source, chipSources.contains(source) {
                        LauncherTagChip(text: entry.value ?? "")
                    } else if let source = entry.source, tagSources.contains(source) {
                        LauncherCommandTag(text: entry.value ?? "")
                    } else { Text(verbatim: entry.value ?? "") }
                }
            }
            PreviewInformation(rows: rows).lineLimit(metadataLineLimit)
        }
        .padding(.bottom, LauncherLayout.actionBarHeight)
    }
}
