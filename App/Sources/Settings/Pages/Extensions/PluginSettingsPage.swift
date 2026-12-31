import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// API v4 commands share the Settings command list. The plugin supplies data only.
struct PluginSettingsPage: View {
    @Bindable var app: AppModel
    let plugin: InstalledPlugin
    @State private var query = ""
    @State private var configuring = false
    @State private var toggling = false

    private var commands: [PluginCommand] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (plugin.manifest.commands ?? []).filter { command in
            if term.isEmpty { return true }
            let shortcut = app.preferences.pluginHotKeys[plugin.id + "/" + command.name]?.label ?? ""
            let keyword = plugin.configuration["$keyword." + command.name]?.stringValue ?? command.keyword ?? ""
            return [command.title, command.subtitle ?? "", keyword, shortcut].contains {
                $0.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0)
            }
        }
    }
    private var featureEnabled: Bool { app.preferences.pluginsEnabled }
    private var rowsActive: Bool { plugin.enabled && featureEnabled }

    var body: some View {
        SettingsPageScaffold(search: .init(query: $query, prompt: L10n.text("搜索指令或名称"),
                                           identifier: "plugin-command-search")) {
            SettingsSubpageHeader(title: plugin.manifest.name) {
                app.settingsRouter.selectTab(.extensions)
            }
            .accessibilityHint(L10n.text("管理此插件的指令、别名和快捷键"))
        } content: {
            ScrollViewReader { proxy in
                SettingsPageScrollView {
                    VStack(alignment: .leading, spacing: DSSpacing.sectionGap) {
                        DSFormCardBlock {
                            DSCell(title: L10n.text("启用")) {
                                HStack(spacing: DSSpacing.md) {
                                    if !(plugin.manifest.configuration ?? []).isEmpty {
                                        DSButton(title: L10n.text("配置")) { configuring = true }
                                            .accessibilityIdentifier("plugin-configure")
                                    }
                                    DSActivitySlot(busy: toggling)
                                    DSSwitch(title: L10n.text("启用"), isOn: Binding(
                                        get: { plugin.enabled },
                                        set: { enabled in
                                            guard !toggling else { return }
                                            toggling = true
                                            Task {
                                                defer { toggling = false }
                                                await app.tools.plugins.setEnabled(plugin.id, enabled)
                                            }
                                        }
                                    )).dsInteractionLocked(toggling)
                                }
                            }
                        }.disabled(!featureEnabled)
                        commandSections.disabled(!rowsActive)
                    }
                    .frame(maxWidth: DSSizing.readingWidth, alignment: .leading).frame(maxWidth: .infinity)
                    .environment(\.settingsScrollProxy, proxy)
                }
            }
        }
        .onChange(of: app.settingsRouter.highlightNonce, initial: true) { _, _ in
            guard let target = app.settingsRouter.highlightTargetID else { return }
            query = ""
            configuring = (plugin.manifest.configuration ?? []).contains {
                target == "plugin-field/" + plugin.id + "/" + $0.key
            }
        }
        .settingsDialog(isPresented: configuring) {
            PluginConfigurationEditor(plugin: plugin, manager: app.tools.plugins, app: app,
                                      saved: { app.settingsToast.showSuccess(L10n.text("已保存")) },
                                      close: { configuring = false })
        }
    }

    private func recordEnabled(_ command: PluginCommand) -> Binding<Bool> {
        let key = "$disabled.record." + command.name
        return Binding(get: { plugin.configuration[key]?.boolValue != true }, set: {
            app.setPluginValue(.bool(!$0), key: key, plugin: plugin, reportFailure: $0)
        })
    }

    @ViewBuilder private var commandSections: some View {
        let filtered = commands
        if let list = plugin.manifest.settingsList {
            let items = filtered.filter { $0.indexedID != nil && $0.entryName == list.command }
            if !items.isEmpty || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                LauncherCatalogSection(title: list.title) {
                    DSAddActionCell(title: list.createTitle) { openEditor(list) }
                        .accessibilityIdentifier("plugin-create-item")
                } content: {
                    ForEach(items, id: \.name) { item in
                        row(item, record: .init(edit: { open(item, list: list) },
                                                enabled: recordEnabled(item),
                                                delete: { open(item, list: list, deleting: true) }))
                    }
                }
            }
        }
        let standard = filtered.filter { $0.indexedID == nil || $0.entryName != plugin.manifest.settingsList?.command }
        if !standard.isEmpty || filtered.isEmpty {
            DSFormCardBlock(heading: L10n.text("指令与快捷键"), inset: DSSpacing.cardRowHorizontalPadding) {
                if filtered.isEmpty { LauncherCatalogEmpty() }
                ForEach(standard, id: \.name) { command in
                    row(command, actions: commandActions(command))
                }
            }
        }
    }

    private func openEditor(_ list: PluginSettingsList, original: JSONValue? = nil) {
        app.onOpenLauncherForm?(.pluginItem(PluginItemForm(plugin: plugin, list: list, original: original)))
    }

    private func row(_ command: PluginCommand, actions: [SettingsMoreMenuItem] = [],
                     record: SettingsRecordActions? = nil) -> some View {
        PluginSettingsCommandRow(app: app, plugin: plugin, command: command, actions: actions, record: record)
            .settingsHighlightTarget("plugin-field/" + plugin.id + "/cmd-" + command.name, router: app.settingsRouter)
    }

    private func commandActions(_ command: PluginCommand) -> [SettingsMoreMenuItem] {
        guard let list = plugin.manifest.settingsList, list.command == command.name else { return [] }
        return [.action(list.createTitle, icon: "plus") { openEditor(list) }]
    }

    private func open(_ item: PluginCommand, list: PluginSettingsList, deleting: Bool = false) {
        guard let id = item.indexedID else { return }
        let window = NSApp.keyWindow
        Task {
            do {
                let original = try await app.tools.plugins.settingsItem(for: plugin, id: id)
                guard deleting else {
                    openEditor(list, original: original)
                    return
                }
                let alert = AppDialog.make()
                alert.messageText = L10n.text("删除这一项？")
                alert.informativeText = item.title
                alert.addDeliberateButton(L10n.text("删除"), risk: .deletionWithWarning)
                alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
                guard await AppDialog.present(alert, for: window) == .alertFirstButtonReturn else { return }
                try await app.tools.plugins.updateSettingsItem(for: plugin, original: original, values: nil)
                app.preferences.pluginHotKeys.removeValue(forKey: plugin.id + "/" + item.name)
                app.settingsToast.showSuccess(L10n.text("已删除"))
            } catch { app.settingsToast.showError(error.localizedDescription) }
        }
    }
}

// Merge changed keys inside the manager so sequential edits never replace an earlier row's changes.
extension PluginManager {
    func updateSettings(for plugin: InstalledPlugin, changes: [String: JSONValue]) throws {
        guard let current = installed().first(where: { $0.id == plugin.id && $0.commit == plugin.commit }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try configure(plugin.id, values: current.configuration.merging(changes) { _, new in new })
    }
}

private extension AppModel {
    func setPluginValue(_ value: JSONValue, key: String, plugin: InstalledPlugin,
                        reportFailure: Bool = true, failed: @escaping () -> Void = {}) {
        Task {
            do { try await tools.plugins.updateSettings(for: plugin, changes: [key: value]) }
            catch {
                failed()
                if reportFailure { settingsToast.showError(error.localizedDescription) }
            }
        }
    }
}

private struct PluginSettingsCommandRow: View {
    @Bindable var app: AppModel
    let plugin: InstalledPlugin
    let command: PluginCommand
    let actions: [SettingsMoreMenuItem]
    let record: SettingsRecordActions?
    @State private var resetRevision = 0
    @State private var expanded = false

    private var hasSettings: Bool {
        plugin.manifest.settingsList?.command == command.name && !(plugin.manifest.configuration ?? []).isEmpty
    }

    private var id: String { plugin.id + "/" + command.name }
    private var keywordKey: String { "$keyword." + command.name }
    private var keyword: String { plugin.configuration[keywordKey]?.stringValue ?? command.keyword ?? "" }
    private var disabledKey: String { "$disabled." + command.name }
    private var parentDisabled: Bool {
        command.indexedID != nil && plugin.configuration["$disabled." + command.entryName]?.boolValue == true
    }
    private var visible: Bool { !parentDisabled && (record != nil || plugin.configuration[disabledKey]?.boolValue != true) }
    private var shortcut: LauncherActionShortcut? { app.preferences.pluginHotKeys[id] }

    var body: some View {
        let icon = LauncherFunctionIcon.Kind.pluginCommand(command, logo: app.pluginLogo(plugin.id))
        let visibility = Binding<Bool>(get: { visible }, set: { value in
            guard !parentDisabled else { return }
            app.setPluginValue(.bool(!value), key: disabledKey, plugin: plugin, reportFailure: value)
        })
        let configurable = record == nil && (command.supportsBackground || hasSettings)
        LauncherCatalogRow(app: app, title: command.title,
                           detail: record != nil && command.subtitle?.isEmpty == false ? command.subtitle : nil,
                           help: command.subtitle ?? command.title, icon: icon,
                           aliasID: "plugin-keyword-" + id, alias: keyword, save: commitKeyword,
                           shortcut: .init(label: shortcut?.label ?? "", error: app.pluginHotKeyErrors[id],
                                           clear: clear, apply: {
                               app.shortcutCoordinator.applyPluginHotKey(id, code: $0, modifiers: $1, label: $2)
                           }),
                           visibility: record == nil ? visibility : nil, checkID: "plugin-command-enabled-" + id,
                           record: record, actions: actions, disclosure: configurable ? $expanded : nil, editable: visible) {
            LauncherFunctionIcon(kind: icon)
        }
        .id(resetRevision)
        .disabled(parentDisabled && record == nil)
        if configurable {
            DSDisclosureContent(expanded: expanded) {
                VStack(spacing: DSSpacing.none) {
                    if command.supportsBackground {
                        let key = "$background." + command.name
                        FeatureSwitchRow(title: command.mode == .menuBar ? L10n.text("显示菜单栏图标") : L10n.text("定时刷新"),
                            isOn: Binding(get: { plugin.configuration[key]?.boolValue == true },
                                          set: { app.setPluginValue(.bool($0), key: key, plugin: plugin, reportFailure: $0) }))
                    }
                    if hasSettings {
                        PluginConfigurationEditor(plugin: plugin, manager: app.tools.plugins, app: app, inline: true,
                            saved: { app.settingsToast.showSuccess(L10n.text("已保存")) }, close: { expanded = false })
                    }
                }
                .padding(.leading, DSSizing.cellIconSize + DSSpacing.sm)
            }
        }
    }

    private func clear() { app.shortcutCoordinator.clearPluginHotKey(id) }

    private func commitKeyword(_ raw: String) -> Result<String, CommandValidationError> {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = app.commandCoordinator.validateKeyword(value, for: .plugin(id)) {
            return .failure(.invalid(problem))
        }
        app.setPluginValue(.string(value), key: keywordKey, plugin: plugin) { resetRevision &+= 1 }
        return .success(value)
    }
}
