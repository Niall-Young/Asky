import Contracts
import SwiftUI
import Theme
import ToolService
import Translation

struct QuickActionsSettingsView: View {
    @Bindable var app: AppModel
    @FocusState private var focusedAlias: String?
    @State private var anchor = AppDialogWeakViewBox()
    @State private var languages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "it", "pt", "ru", "ar"]

    private var settings: QuickActionSettings { app.preferences.quickActions }

    var body: some View {
        SettingsPageScaffold(tab: .quickActions) {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用快速操作", table: .quickActions),
                           isOn: $app.preferences.quickActions.enabled)
                }
                SettingsSection(L10n.text("快速操作", table: .quickActions)) {
                    SettingsListAddRow {
                        app.onOpenLauncherForm?(.quickAction(QuickActionForm(nil)))
                    }
                    ForEach(settings.actions) { item in
                        row(item)
                            .commandLinkMenu(app, .quickAction, item.id)
                    }
                }
                SettingsSection(L10n.text("模型")) {
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        QuickActionModelPicker(app: app, selection: $app.preferences.quickActions.modelChoice,
                                               defaultTitle: L10n.text("当前 AI 对话模型", table: .quickActions))
                        if defaultConfiguration == nil {
                            SettingsButton(L10n.text("模型配置")) { app.settingsRouter.navigate(to: .tab(.model)) }
                        }
                    }
                    if let config = defaultConfiguration,
                       let effort = config.resolvedEffort(settings.effort ?? config.reasoningEffort) {
                        LabeledContent(L10n.text("思考强度")) {
                            SettingsChoice(selection: Binding(get: { effort }, set: { app.preferences.quickActions.effort = $0 }),
                                           options: config.availableEfforts.map { ($0, $0.localizedTitle) })
                        }
                    }
                }
                if settings.actions.contains(where: { $0.preset == .translate }) {
                    translationSettings
                }
            }
        }
        .background(AppDialogViewReader(box: anchor))
        .onChange(of: settings.modelChoice) { _, _ in app.preferences.quickActions.effort = nil }
    }

    private func confirmDelete(_ item: QuickAction) {
        guard let window = anchor.view?.window else { return }
        let alert = AppDialog.make()
        alert.messageText = L10n.text("删除快速操作？", table: .quickActions)
        alert.informativeText = item.title
        alert.addButton(withTitle: L10n.text("删除"))
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        Task {
            guard await AppDialog.present(alert, for: window) == .alertFirstButtonReturn,
                  settings.actions.contains(item) else { return }
            app.preferences.quickActions.delete(item.id)
            app.settingsToast.showSuccess(L10n.text("已删除"))
        }
    }

    private var translationSettings: some View {
        SettingsSection(L10n.text("翻译", table: .quickActions)) {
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
        app.configuration(for: settings.modelChoice)
    }

    private var languageOptions: [(String, String)] {
        let codes = Set(languages + [settings.language]).subtracting([""])
        return [("", L10n.text("跟随系统"))] + codes.map {
            ($0, Locale.current.localizedString(forIdentifier: $0) ?? $0)
        }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }

    private func row(_ item: QuickAction) -> some View {
        let edit: () -> Void = { app.onOpenLauncherForm?(.quickAction(QuickActionForm(item))) }
        let record = SettingsRecordActions(edit: edit, delete: { confirmDelete(item) })
        return SettingsCommandRow(title: item.title, record: record, editing: focusedAlias == item.id) {
            LauncherFunctionIcon(kind: .quickAction(item.preset))
                .settingsListIcon()
            Text(item.title).lineLimit(1).settingsRowTitle()
        } controls: {
            SettingsAliasField(
                placeholder: L10n.text("别名"), accessibilityLabel: item.title + " " + L10n.text("别名"),
                identifier: "quick-action-alias-" + item.id, initialValue: item.alias,
                width: SettingsMetrics.aliasInputWidth, focus: $focusedAlias, focusValue: item.id
            ) { raw in
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard value.count <= 512 else { return .failure(.invalid(L10n.text("输入内容过长", table: .quickActions))) }
                if !value.isEmpty, let problem = app.commandCoordinator.quickActionAliasProblem(value, excluding: item.id) {
                    return .failure(.invalid(problem))
                }
                app.preferences.quickActions.update(item.id) { $0.alias = value }
                return .success(value)
            }
            HotKeyRecorder(label: item.shortcut?.label ?? "", allowsPlainKey: false,
                           onClear: { app.preferences.quickActions.update(item.id) { $0.shortcut = nil } },
                           onRecordingChange: { app.onHotKeyRecordingChange?($0) }) { code, modifiers, label in
                let result = app.shortcutCoordinator.validateHotKey(.quickAction(item.id), code: code, modifiers: modifiers)
                guard result == .accepted else { return result }
                app.preferences.quickActions.update(item.id) {
                    $0.shortcut = .init(code: code, modifiers: modifiers, label: label)
                }
                return .accepted
            }
            .help(app.quickActionHotKeyErrors[item.id] ?? L10n.text("快捷键"))
        }
    }
}

struct QuickActionModelPicker: View {
    let app: AppModel
    @Binding var selection: ModelChoiceID
    let defaultTitle: String
    var launcher = false

    var body: some View {
        let catalog = app.modelProfileCatalog
        let choices = catalog.modelChoices(localCatalogs: app.localCatalogs)
        let current = Binding<ModelChoiceID>(get: {
            if selection.modelName == nil,
               let profile = catalog.profiles.first(where: { $0.id == selection.profileID }) {
                return profile.choiceID
            }
            return selection
        }, set: { selection = $0 })
        let items = options(choices, selected: current.wrappedValue)
        Group {
            if launcher {
                LauncherSelectField(title: L10n.text("模型"), selection: current,
                                    options: items, searchable: choices.count > 8)
            } else {
                LabeledContent(L10n.text("模型")) {
                    SettingsChoice(selection: current, options: items, searchable: choices.count > 8)
                }
            }
        }
        .task(id: catalog.profiles.compactMap(\.configuration.localProvider)) {
            await app.loadConfiguredLocalModels()
        }
    }

    private func options(_ choices: [ModelProfile], selected: ModelChoiceID) -> [(ModelChoiceID, String)] {
        var values = [(ModelChoiceID(profileID: "", modelName: nil), defaultTitle)]
        if !selected.profileID.isEmpty && !choices.contains(where: { $0.choiceID == selected }) {
            values.append((selected, L10n.text("尚未配置模型")))
        }
        return values + choices.map { ($0.choiceID, $0.menuDetails) }
    }
}
