import AppKit
import Contracts
import SwiftUI
import Theme

@MainActor @Observable
final class QuickActionForm {
    let original: QuickAction?
    var draft: QuickAction
    var error: String?

    init(_ action: QuickAction?) {
        original = action
        draft = action ?? QuickAction()
        draft.prompt = draft.instructions
    }

    var canSubmit: Bool {
        draft.isValid && (draft.preset == .translate || !draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func submit(_ model: LauncherModel) {
        guard case .quickAction(let current) = model.activeForm, current === self, canSubmit else { return }
        let app = model.app
        var draft = self.draft
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.alias = draft.alias.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.prompt = draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft.name.count <= 512, draft.alias.count <= 512, draft.prompt.count <= 65_536 else {
            error = L10n.text("输入内容过长", table: .quickActions)
            return
        }
        if !draft.alias.isEmpty, let problem = app.commandCoordinator.quickActionAliasProblem(draft.alias, excluding: draft.id) {
            error = problem
            return
        }
        if draft.prompt == draft.preset?.prompt { draft.prompt = "" }
        if let index = app.preferences.quickActions.actions.firstIndex(where: { $0.id == draft.id }) {
            app.preferences.quickActions.actions[index] = draft
        } else {
            app.preferences.quickActions.actions.append(draft)
        }
        model.closeForm()
    }
}

struct QuickActionEditor: View {
    let model: LauncherModel
    @Bindable var form: QuickActionForm
    @Environment(\.colorScheme) private var scheme
    private enum Field { case prompt, name, alias }
    @FocusState private var field: Field?

    var body: some View {
        LauncherFormLayout(
            icon: .quickAction(form.draft.preset),
            title: form.original?.title ?? L10n.text("添加快速操作", table: .quickActions),
            singleColumn: form.draft.preset == .translate, canSubmit: form.canSubmit, error: form.error,
            cancel: model.closeForm, submit: { form.submit(model) }
        ) {
            if form.draft.preset == .translate {
                LauncherSingleColumn {
                    LauncherField(L10n.text("别名")) {
                        LauncherFieldInput(title: L10n.text("别名"), prompt: L10n.text("添加别名"),
                                           text: $form.draft.alias, focus: $field, index: .alias)
                    }
                    options
                }
            } else {
                LauncherEditorColumns {
                    HStack {
                        Text(L10n.text("自定义提示词"))
                        Spacer()
                        if let preset = form.draft.preset {
                            Button(L10n.text("恢复默认")) { form.draft.prompt = preset.prompt }
                                .buttonStyle(.pressless)
                                .foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    }
                    .frame(minHeight: 18)
                    SettingsMultilineTextEditor(
                        text: $form.draft.prompt,
                        isFocused: Binding(
                            get: { field == .prompt },
                            set: { focused in
                                if focused { field = .prompt }
                                else if field == .prompt { field = nil }
                            }
                        ),
                        placeholder: "",
                        accessibilityLabel: L10n.text("自定义提示词"),
                        scrollsContent: true,
                        minHeight: 0,
                        textInsets: NSSize(width: 8, height: 8)
                    )
                    .frame(maxWidth: .infinity, minHeight: 100, maxHeight: .infinity)
                    .settingsInputChrome(scheme: scheme, focused: field == .prompt)
                } details: {
                    details
                }
            }
        }
        .labeledContentStyle(OptionRowStyle())
        .onAppear { field = form.draft.preset == .translate ? .alias : .prompt }
    }

    private struct OptionRowStyle: LabeledContentStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 0) {
                configuration.label.layoutPriority(1)
                Spacer(minLength: 8)
                configuration.content
            }
        }
    }

    @ViewBuilder private var details: some View {
        if form.draft.preset == nil {
            LauncherEditorField(title: L10n.text("名称"), prompt: L10n.text("名称"),
                                text: $form.draft.name, focus: $field, index: .name)
        }
        LauncherEditorField(title: L10n.text("别名"), prompt: L10n.text("添加别名"),
                            text: $form.draft.alias, focus: $field, index: .alias)
        options
    }

    @ViewBuilder private var options: some View {
        if form.draft.preset != .translate || !model.app.preferences.quickActions.useAppleTranslation {
            QuickActionModelPicker(app: model.app, selection: $form.draft.modelChoice,
                                   defaultTitle: model.app.preferences.quickActions.profileID.isEmpty
                                       ? L10n.text("当前 AI 对话模型", table: .quickActions)
                                       : L10n.text("默认模型", table: .quickActions))
        }
        if form.draft.preset != .summarize {
            LabeledContent(L10n.text("快速操作", table: .quickActions)) {
                SettingsChoice(selection: $form.draft.replace, options: [(false, L10n.text("预览")), (true, L10n.text("替换", table: .quickActions))])
            }
        }
    }
}
