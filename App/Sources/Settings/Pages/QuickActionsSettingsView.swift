import Contracts
import SwiftUI
import Theme
import ToolService
import Translation

struct QuickActionsSettingsView: View {
    @Bindable var app: AppModel
    @FocusState private var focusedAlias: String?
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
                            .commandLinkMenu(app, .quickAction, item.id)
                    }
                    HStack {
                        SettingsButton(L10n.text("添加快速操作", table: .quickActions), systemImage: "plus") {
                            app.onEditQuickAction?(nil)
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
                        if let effort = config.resolvedEffort(settings.effort ?? config.reasoningEffort) {
                            LabeledContent(L10n.text("思考强度")) {
                                SettingsChoice(selection: Binding(get: { effort }, set: { app.preferences.quickActions.effort = $0 }),
                                               options: config.availableEfforts.map { ($0, $0.localizedTitle) })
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
        var actions: [SettingsMoreMenuItem] = [
            .action(L10n.text("编辑"), icon: "edit-3") { app.onEditQuickAction?(item) },
            .action(L10n.text("清除快捷键", table: .windowManagement), icon: "delete-3", disabled: item.shortcut == nil) {
                binding.shortcut.wrappedValue = nil
            }
        ]
        if item.preset == nil {
            actions.append(.divider)
            actions.append(.action(L10n.text("删除"), icon: "trash", destructive: true) { pendingDelete = item })
        }
        return SettingsCommandRow(title: item.title, actions: actions) {
            LauncherFunctionIcon(kind: .quickAction(item.preset))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).lineLimit(1)
                if let error = app.quickActionHotKeyErrors[item.id] {
                    Text(error).foregroundStyle(ThemeColor.kTextNegative).font(.caption)
                }
            }
        } controls: {
            SettingsChoice(selection: binding.replace, options: [(false, L10n.text("预览")), (true, L10n.text("替换", table: .quickActions))])
                .disabled(item.preset == .summarize)
            SettingsKeywordField(
                placeholder: L10n.text("别名"), accessibilityLabel: item.title + " " + L10n.text("别名"),
                identifier: "quick-action-alias-" + item.id, initialValue: item.alias,
                width: SettingsMetrics.keywordInputWidth, focus: $focusedAlias, focusValue: item.id
            ) { raw in
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard value.count <= 512 else { return .failure(.invalid(L10n.text("输入内容过长", table: .quickActions))) }
                if !value.isEmpty, let problem = app.commandCoordinator.quickActionAliasProblem(value, excluding: item.id) {
                    return .failure(.invalid(problem))
                }
                binding.alias.wrappedValue = value
                return .success(value)
            }
            HotKeyRecorder(label: item.shortcut?.label ?? "", allowsPlainKey: false,
                           onClear: { binding.shortcut.wrappedValue = nil },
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
            Toggle(item.title, isOn: binding.enabled).toggleStyle(SettingsCheckboxStyle())
        }
    }
}

struct QuickActionModelPicker: View {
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
