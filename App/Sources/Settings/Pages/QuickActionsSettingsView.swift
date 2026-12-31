import Contracts
import SwiftUI
import ToolService
import Translation

struct QuickActionsSettingsView: View {
    @Bindable var app: AppModel
    @State private var anchor = AppDialogWeakViewBox()
    @State private var languages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "it", "pt", "ru", "ar"]

    private var settings: QuickActionSettings { app.preferences.quickActions }

    var body: some View {
        LauncherCatalogPage(app: app, tab: .quickActions, commands: [],
                            extraChords: settings.actions.compactMap { $0.shortcut?.label }) {
            DSFormCardBlock {
                FeatureSwitchRow(title: L10n.text("启用快速操作", table: .quickActions),
                                 isOn: $app.preferences.quickActions.enabled)
            }
            LauncherCatalogSection(title: L10n.text("快速操作", table: .quickActions)) {
                DSAddActionCell(title: L10n.text("添加快速操作", table: .quickActions)) {
                    app.onOpenLauncherForm?(.quickAction(QuickActionForm(nil)))
                }
            } content: {
                ForEach(settings.actions) { item in
                    row(item).commandLinkMenu(app, .quickAction, item.id)
                }
            }
            DSFormCardBlock {
                DSCell(title: L10n.text("模型")) {
                    HStack(spacing: DSSpacing.sm) {
                        QuickActionModelPicker(app: app, selection: $app.preferences.quickActions.modelChoice,
                                               defaultTitle: L10n.text("当前 AI 对话模型", table: .quickActions))
                        if defaultConfiguration == nil {
                            DSButton(title: L10n.text("模型配置")) { app.settingsRouter.navigate(to: .tab(.model)) }
                        }
                    }
                }
                if let config = defaultConfiguration,
                   let effort = config.resolvedEffort(settings.effort ?? config.reasoningEffort) {
                    DSCell(title: L10n.text("思考强度")) {
                        DSSelect(selection: Binding(get: { effort }, set: { app.preferences.quickActions.effort = $0 }),
                                 options: config.availableEfforts.map { ($0, $0.localizedTitle) })
                    }
                }
            }
            if settings.actions.contains(where: { $0.preset == .translate }) {
                translationSettings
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
        alert.addDeliberateButton(L10n.text("删除"), risk: .deletionWithWarning)
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        Task {
            guard await AppDialog.present(alert, for: window) == .alertFirstButtonReturn,
                  settings.actions.contains(item) else { return }
            app.preferences.quickActions.delete(item.id)
            app.preferences.disabledRecords.remove(.quickAction(item.id))
            app.settingsToast.showSuccess(L10n.text("已删除"))
        }
    }

    private var translationSettings: some View {
        DSFormCardBlock(heading: L10n.text("翻译", table: .quickActions)) {
            if #available(macOS 26, *) {
                FeatureSwitchRow(title: L10n.text("使用 Apple 翻译", table: .quickActions), isOn: $app.preferences.quickActions.useAppleTranslation)
            } else if settings.useAppleTranslation {
                DSCell(title: L10n.text("使用 Apple 翻译", table: .quickActions)) {
                    DSButton(title: L10n.text("使用 AI 模型", table: .quickActions)) {
                        app.preferences.quickActions.useAppleTranslation = false
                    }
                }
            }
            DSCell(title: L10n.text("翻译为", table: .quickActions)) {
                FeatureChoice(selection: $app.preferences.quickActions.language,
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
        let record = SettingsRecordActions(edit: edit, enabled: app.recordEnabled(.quickAction(item.id)), delete: { confirmDelete(item) })
        let shortcut = LauncherCatalogShortcut(label: item.shortcut?.label ?? "",
            error: app.quickActionHotKeyErrors[item.id],
            clear: { app.preferences.quickActions.update(item.id) { $0.shortcut = nil } },
            apply: { code, modifiers, label in
                guard settings.actions.contains(where: { $0.id == item.id }) else { return .rejected("") }
                let result = app.shortcutCoordinator.validateHotKey(.quickAction(item.id), code: code, modifiers: modifiers)
                guard result == .accepted else { return result }
                app.preferences.quickActions.update(item.id) {
                    $0.shortcut = .init(code: code, modifiers: modifiers, label: label)
                }
                return .accepted
            })
        return LauncherCatalogRow(app: app, title: item.title, icon: .quickAction(item.preset),
            aliasID: "quick-action-alias-" + item.id, alias: item.alias, save: { raw in
                guard settings.actions.contains(where: { $0.id == item.id }) else { return .success("") }
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard value.count <= 512 else { return .failure(.invalid(L10n.text("输入内容过长", table: .quickActions))) }
                if !value.isEmpty, let problem = app.commandCoordinator.quickActionAliasProblem(value, excluding: item.id) {
                    return .failure(.invalid(problem))
                }
                app.preferences.quickActions.update(item.id) { $0.alias = value }
                return .success(value)
            }, shortcut: shortcut, record: record) {
                LauncherFunctionIcon(kind: .quickAction(item.preset))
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
                FeatureChoice(selection: current, options: items, searchable: choices.count > 8)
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
