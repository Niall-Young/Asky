import Contracts
import SwiftUI
import Theme
import ToolService
import Translation

struct QuickActionsSettingsView: View {
    @Bindable var app: AppModel
    @State private var editor: QuickAction?
    @State private var pendingDelete: QuickAction?
    @State private var languages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "it", "pt", "ru", "ar"]

    private var settings: QuickActionSettings { app.preferences.quickActions }

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsTab.quickActions.title)
        } content: {
            SettingsForm {
                Section {
                    Toggle(isOn: $app.preferences.quickActions.enabled) {
                        VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                            Text(L10n.text("启用快速操作", table: .quickActions))
                            Text(L10n.text("仅在执行操作时读取选中文本", table: .quickActions))
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    }
                }
                Section(L10n.text("快速操作", table: .quickActions)) {
                    ForEach($app.preferences.quickActions.actions) { $item in
                        row($item)
                    }
                    HStack {
                        SettingsButton(L10n.text("添加快速操作", table: .quickActions), systemImage: "plus") {
                            editor = QuickAction()
                        }
                    }
                    .settingsDialog(isPresented: editor != nil) {
                        if let editor {
                            QuickActionEditor(app: app, draft: editor, close: { self.editor = nil }).id(editor.id)
                        }
                    }
                    .appDialog(L10n.text("删除快速操作？", table: .quickActions), isPresented: Binding(
                        get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
                    ), message: pendingDelete?.title ?? "", buttons: [L10n.text("删除"), L10n.text("取消")],
                    destructive: true) { response in
                        if response == 0, let id = pendingDelete?.id {
                            app.preferences.quickActions.actions.removeAll { $0.id == id && $0.preset == nil }
                        }
                        pendingDelete = nil
                    }
                }
                Section(L10n.text("模型")) {
                    QuickActionModelPicker(app: app, selection: $app.preferences.quickActions.profileID,
                                           defaultTitle: L10n.text("当前模型", table: .quickActions))
                    if let config = defaultConfiguration {
                        let control = ModelHTTPConnection.reasoningControl(endpoint: config.baseURL, model: config.modelName)
                        if let effort = control.resolvedEffort(settings.effort ?? config.reasoningEffort) {
                            LabeledContent(L10n.text("思考强度")) {
                                SettingsChoice(selection: Binding(get: { effort }, set: { app.preferences.quickActions.effort = $0 }),
                                               options: control.supportedEfforts.map { ($0, $0.localizedTitle) })
                            }
                        }
                    } else {
                        SettingsButton(L10n.text("模型配置")) { app.settingsRouter.navigate(to: .tab(.model)) }
                    }
                }
                Section(L10n.text("翻译", table: .quickActions)) {
                    if #available(macOS 26, *) {
                        Toggle(L10n.text("使用 Apple 翻译", table: .quickActions), isOn: $app.preferences.quickActions.useAppleTranslation)
                    } else if settings.useAppleTranslation {
                        SettingsButton(L10n.text("使用 AI 模型", table: .quickActions)) {
                            app.preferences.quickActions.useAppleTranslation = false
                        }
                    }
                    LabeledContent(L10n.text("翻译为", table: .quickActions)) {
                        SettingsChoice(selection: $app.preferences.quickActions.language,
                                       options: languageOptions, searchable: true)
                    }
                }
            }
        }
        .onChange(of: settings.profileID) { _, _ in app.preferences.quickActions.effort = nil }
        .task(id: settings.useAppleTranslation) {
            if #available(macOS 26, *), settings.useAppleTranslation {
                let supported = await Self.appleLanguages()
                guard !Task.isCancelled else { return }
                languages = supported.map(\.minimalIdentifier)
            } else {
                languages = Locale.LanguageCode.isoLanguageCodes.map(\.identifier).filter { $0.count == 2 }
                    + ["zh-Hans", "zh-Hant"]
            }
        }
    }

    @available(macOS 26, *)
    private nonisolated static func appleLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    private var defaultConfiguration: ModelConfiguration? {
        if settings.profileID.isEmpty { return app.modelConfiguration }
        return app.modelProfileCatalog.profiles.first { $0.id == settings.profileID }?.configuration
    }

    private var languageOptions: [(String, String)] {
        let codes = Set(languages + [settings.language]).subtracting([""])
        return [("", L10n.text("跟随系统"))] + codes.map {
            ($0, Locale.current.localizedString(forIdentifier: $0) ?? $0)
        }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }

    private func row(_ binding: Binding<QuickAction>) -> some View {
        let item = binding.wrappedValue
        return HStack(spacing: 10) {
            LauncherFunctionIcon(kind: .quickAction(item.preset))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).lineLimit(1)
                if !item.alias.isEmpty { Text(item.alias).foregroundStyle(ThemeColor.kTextSubtle).font(.caption).lineLimit(1) }
                if let error = app.quickActionHotKeyErrors[item.id] {
                    Text(error).foregroundStyle(ThemeColor.kTextNegative).font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.preset == nil {
                SettingsButton("", role: .destructive, systemImage: "trash") { pendingDelete = item }
                    .help(L10n.text("删除")).accessibilityLabel(L10n.text("删除"))
            }
            SettingsButton("", systemImage: "pencil") {
                var draft = item
                draft.prompt = item.instructions
                editor = draft
            }
            .help(L10n.text("编辑")).accessibilityLabel(L10n.text("编辑"))
            HotKeyRecorder(label: item.shortcut?.label ?? "", allowsPlainKey: false,
                           placeholder: L10n.text("快捷键"), onClear: { binding.shortcut.wrappedValue = nil },
                           onRecordingChange: { app.onHotKeyRecordingChange?($0) }) { code, modifiers, label in
                if let message = app.shortcutCoordinator.conflictMessage(for: .quickAction(item.id), code: code, modifiers: modifiers) {
                    return .rejected(message)
                }
                guard app.onHotKeyProbe?(code, modifiers) != false else {
                    return .rejected(L10n.text("组合键已被占用，请换一个"))
                }
                binding.shortcut.wrappedValue = .init(code: code, modifiers: modifiers, label: label)
                return .accepted
            }
            SettingsChoice(selection: binding.replace, options: [(false, L10n.text("预览")), (true, L10n.text("替换", table: .quickActions))])
                .disabled(item.preset == .summarize)
            Toggle(item.title, isOn: binding.enabled).toggleStyle(.checkbox).labelsHidden()
        }
    }
}

private struct QuickActionModelPicker: View {
    let app: AppModel
    @Binding var selection: String
    let defaultTitle: String

    var body: some View {
        LabeledContent(L10n.text("模型")) {
            SettingsChoice(selection: $selection, options: options)
        }
    }

    private var options: [(String, String)] {
        let profiles = app.modelProfileCatalog.profiles
        var values = [("", defaultTitle)]
        if !selection.isEmpty && !profiles.contains(where: { $0.id == selection }) {
            values.append((selection, L10n.text("尚未配置模型")))
        }
        return values + profiles.map { ($0.id, $0.configuration.modelName + " · " + $0.providerDisplayName) }
    }
}

private struct QuickActionEditor: View {
    let app: AppModel
    @State var draft: QuickAction
    let close: () -> Void
    @State private var error: String?
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    private var isNew: Bool { !app.preferences.quickActions.actions.contains { $0.id == draft.id } }

    var body: some View {
        SettingsDialogScaffold(
            title: isNew ? L10n.text("添加快速操作", table: .quickActions) : draft.title,
            width: SettingsMetrics.dialogWidthStandard, primaryTitle: L10n.text("保存"),
            primaryDisabled: !draft.isValid || (draft.preset != .translate && draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
            primaryAction: save, cancelTitle: L10n.text("取消"), close: close
        ) {
            VStack(alignment: .leading, spacing: 12) {
                SettingsDialogCard {
                    if draft.preset == nil {
                        SettingsDialogCardRow { SettingsTextField(L10n.text("名称"), text: $draft.name) }
                        SettingsDialogCardDivider()
                    }
                    SettingsDialogCardRow { SettingsTextField(L10n.text("别名"), text: $draft.alias, prompt: Text(L10n.text("添加别名"))) }
                    if draft.preset != .translate || !app.preferences.quickActions.useAppleTranslation {
                        SettingsDialogCardDivider()
                        SettingsDialogCardRow {
                            QuickActionModelPicker(app: app, selection: $draft.profileID, defaultTitle: L10n.text("默认模型", table: .quickActions))
                        }
                    }
                    if draft.preset != .summarize {
                        SettingsDialogCardDivider()
                        SettingsDialogCardRow {
                            LabeledContent(L10n.text("快速操作", table: .quickActions)) {
                                SettingsChoice(selection: $draft.replace, options: [(false, L10n.text("预览")), (true, L10n.text("替换", table: .quickActions))])
                            }
                        }
                    }
                }
                if draft.preset != .translate {
                    HStack {
                        Text(L10n.text("自定义提示词"))
                        Spacer()
                        if let preset = draft.preset {
                            SettingsButton(L10n.text("恢复默认")) { draft.prompt = preset.prompt }
                        }
                    }
                    TextEditor(text: $draft.prompt)
                        .font(.body).scrollContentBackground(.hidden).padding(8).frame(height: 118)
                        .focused($focused).settingsInputChrome(scheme: scheme, focused: focused, cornerRadius: 10)
                        .accessibilityLabel(L10n.text("自定义提示词"))
                }
                if let error { Text(error).foregroundStyle(ThemeColor.kTextNegative) }
            }
        }
    }

    private func save() {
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
        close()
    }
}
