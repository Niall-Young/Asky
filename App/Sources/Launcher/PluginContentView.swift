import SwiftUI
import Theme
import ToolService

struct PluginContentView: View {
    let model: LauncherModel
    let session: PluginUISession
    let page: PluginPage

    var body: some View {
        Group {
            if page.type == "detail" {
                detail(page.text ?? "")
            } else if session.rows.isEmpty {
                SearchEmptyState(title: page.empty ?? L10n.text("没有匹配结果", table: .plugins))
            } else {
                HStack(spacing: 0) {
                    let split = session.rows.contains { $0.detail != nil }
                    PluginList(model: model, rows: session.rows) { row in
                        ForEach(Array(((row.actions ?? []) + (page.actions ?? [])).enumerated()), id: \.offset) { index, action in
                            Button(action.title) {
                                guard let position = session.rows.firstIndex(where: { $0.id == row.id }) else { return }
                                model.selection = position
                                session.invoke(index)
                            }
                        }
                    }
                    .frame(width: split ? 272 : nil)
                    if split {
                        Divider().padding(.bottom, LauncherLayout.actionBarHeight)
                        if session.rows.indices.contains(model.selection) {
                            detail(session.rows[model.selection].detail ?? "").id(model.selection)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
    }

    private func detail(_ text: String) -> some View {
        LauncherScrollView(topInset: GlassWindowLayout.contentInset, continuousText: true) {
            Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                .textStyle(.resultPrimary).textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { _ in .discarded })
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, GlassWindowLayout.contentInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, LauncherLayout.actionBarHeight)
    }
}

struct PluginFormView: View {
    let model: LauncherModel
    @Bindable var session: PluginUISession
    let page: PluginPage
    @FocusState private var focus: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LauncherFormLayout(icon: .plugin, title: page.title ?? session.command.command.title,
                           canSubmit: !session.actions.isEmpty, error: session.validation,
                           cancel: model.leaveCommand, submit: { session.invoke(0) }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(page.fields ?? []) { field in
                        let value = Binding(get: { session.values[field.id, default: ""] },
                                            set: { session.values[field.id] = $0 })
                        HStack(alignment: .firstTextBaseline) {
                            Text(field.label).frame(width: 120, alignment: .trailing)
                            control(field, value: value).focused($focus, equals: field.id)
                                .accessibilityLabel(field.label)
                        }
                    }
                }.padding(GlassWindowLayout.contentInset)
            }
        }.onAppear { focus = page.fields?.first?.id }
    }

    @ViewBuilder private func control(_ field: PluginPage.Field, value: Binding<String>) -> some View {
        switch field.type {
        case "toggle":
            Toggle(field.label, isOn: Binding(get: { value.wrappedValue == "true" },
                                               set: { value.wrappedValue = String($0) })).labelsHidden()
        case "select":
            SettingsChoice(selection: value, options: (field.options ?? []).map { ($0, $0) })
        case "editor":
            VStack(alignment: .leading) {
                TextEditor(text: value).frame(minHeight: 110)
                if let tokens = field.tokens {
                    HStack {
                        ForEach(tokens, id: \.self) { token in
                            Button(token) {
                                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, focus == field.id {
                                    editor.insertText(token, replacementRange: editor.selectedRange())
                                } else { value.wrappedValue += token }
                            }.buttonStyle(.pressless)
                        }
                    }
                }
            }
        default:
            TextField(field.label, text: value).labelsHidden()
                .textFieldStyle(.plain)
                .settingsInputSurface(scheme: scheme, focused: focus == field.id)
        }
    }
}
