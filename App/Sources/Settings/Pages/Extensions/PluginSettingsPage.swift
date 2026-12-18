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

    var body: some View {
        SettingsPageScaffold(
            tab: .extensions, title: plugin.manifest.name,
            subtitle: L10n.text("管理此插件的指令、关键词和快捷键"),
            search: .init(query: $query, prompt: L10n.text("搜索指令或名称"),
                          identifier: "plugin-command-search")
        ) {
            let filtered = commands
            SettingsForm {
                if !(plugin.manifest.configuration ?? []).isEmpty || plugin.manifest.settingsList != nil {
                    HStack(spacing: 8) {
                        if !(plugin.manifest.configuration ?? []).isEmpty {
                            SettingsButton(L10n.text("配置"), systemImage: "gearshape") { configuring = true }
                                .accessibilityIdentifier("plugin-configure")
                        }
                        if let list = plugin.manifest.settingsList {
                            SettingsButton(list.createTitle, systemImage: "plus") { openEditor(list) }
                                .disabled(!plugin.enabled)
                                .accessibilityIdentifier("plugin-create-item")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } content: {
                Section {
                    Toggle(L10n.text("启用"), isOn: Binding(
                        get: { plugin.enabled },
                        set: { enabled in Task { await app.tools.plugins.setEnabled(plugin.id, enabled) } }
                    ))
                }
                if let list = plugin.manifest.settingsList {
                    let items = filtered.filter { $0.indexedID != nil && $0.entryName == list.command }
                    if !items.isEmpty {
                        Section(list.title) {
                            ForEach(items, id: \.name) { item in
                                row(item, actions: [
                                    .action(list.editTitle, icon: "edit-3") { open(item, list: list) },
                                    .divider,
                                    .action(L10n.text("删除"), icon: "trash", destructive: true) {
                                        open(item, list: list, deleting: true)
                                    }
                                ])
                            }
                        }
                        .disabled(!plugin.enabled)
                        .opacity(plugin.enabled ? 1 : 0.5)
                    }
                }
                let standard = filtered.filter { $0.indexedID == nil || $0.entryName != plugin.manifest.settingsList?.command }
                if !standard.isEmpty || filtered.isEmpty {
                    Section(L10n.text("指令与快捷键")) {
                        if filtered.isEmpty {
                            Text(L10n.text("未找到匹配的功能或指令")).foregroundStyle(ThemeColor.kTextSubtle)
                        }
                        ForEach(standard, id: \.name) { command in
                            row(command, actions: commandActions(command))
                            if command.supportsBackground {
                                let key = "$background." + command.name
                                Toggle(command.mode == .menuBar ? L10n.text("显示菜单栏图标") : L10n.text("定时刷新"),
                                       isOn: Binding(get: { plugin.configuration[key]?.boolValue == true },
                                                     set: { app.setPluginValue(.bool($0), key: key, plugin: plugin) }))
                            }
                        }
                    }
                    .disabled(!plugin.enabled)
                    .opacity(plugin.enabled ? 1 : 0.5)
                }
            }
            .lazyCommandSections(router: app.settingsRouter, lazyRows: true)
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

    private func openEditor(_ list: PluginSettingsList, original: JSONValue? = nil) {
        app.onOpenLauncherForm?(.pluginItem(PluginItemForm(plugin: plugin, list: list, original: original)))
    }

    private func row(_ command: PluginCommand, actions: [SettingsMoreMenuItem]) -> some View {
        PluginSettingsCommandRow(app: app, plugin: plugin, command: command, actions: actions)
            .settingsHighlightTarget("plugin-field/" + plugin.id + "/cmd-" + command.name, router: app.settingsRouter)
    }

    private func commandActions(_ command: PluginCommand) -> [SettingsMoreMenuItem] {
        guard let list = plugin.manifest.settingsList, list.command == command.name else { return [] }
        var actions = [SettingsMoreMenuItem]()
        if !(plugin.manifest.configuration ?? []).isEmpty {
            actions.append(.action(L10n.text("配置"), icon: "gearshape") { configuring = true })
        }
        actions.append(.action(list.createTitle, icon: "plus") { openEditor(list) })
        return actions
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
                alert.addButton(withTitle: L10n.text("删除")).hasDestructiveAction = true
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
    func setPluginValue(_ value: JSONValue, key: String, plugin: InstalledPlugin, failed: @escaping () -> Void = {}) {
        Task {
            do { try await tools.plugins.updateSettings(for: plugin, changes: [key: value]) }
            catch {
                failed()
                settingsToast.showError(error.localizedDescription)
            }
        }
    }
}

private struct PluginSettingsCommandRow: View {
    @Bindable var app: AppModel
    let plugin: InstalledPlugin
    let command: PluginCommand
    let actions: [SettingsMoreMenuItem]
    @State private var resetRevision = 0
    @FocusState private var focused: String?

    private var id: String { plugin.id + "/" + command.name }
    private var isRecord: Bool {
        command.indexedID != nil && command.entryName == plugin.manifest.settingsList?.command
    }
    private var keywordKey: String { "$keyword." + command.name }
    private var keyword: String { plugin.configuration[keywordKey]?.stringValue ?? command.keyword ?? "" }
    private var disabledKey: String { "$disabled." + command.name }
    private var parentDisabled: Bool {
        command.indexedID != nil && plugin.configuration["$disabled." + command.entryName]?.boolValue == true
    }
    private var visible: Bool { !parentDisabled && plugin.configuration[disabledKey]?.boolValue != true }
    private var shortcut: LauncherActionShortcut? { app.preferences.pluginHotKeys[id] }

    var body: some View {
        SettingsCommandRow(title: command.title, actions: actions, editing: focused == id, error: app.pluginHotKeyErrors[id]) {
            if isRecord {
                VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                    Text(command.title).lineLimit(1)
                    if let subtitle = command.subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtlest).lineLimit(1)
                    }
                }
                .help(command.title)
            } else {
                HStack(spacing: SettingsMetrics.listIconSpacing) {
                    LauncherFunctionIcon(kind: .pluginCommand(command, logo: app.pluginLogo(plugin.id)))
                        .settingsListIcon()
                    Text(command.title).lineLimit(1)
                }
                .contentShape(Rectangle())
                .help(command.subtitle ?? command.title)
            }
        } controls: {
            SettingsKeywordField(
                placeholder: L10n.text("关键词"), accessibilityLabel: command.title + " " + L10n.text("关键词"),
                identifier: "plugin-keyword-" + id, initialValue: keyword,
                width: SettingsMetrics.keywordInputWidth, focus: $focused, focusValue: id,
                onCommit: commitKeyword
            )
                .id(resetRevision)
                .disabled(!visible).opacity(visible ? 1 : 0.45)
            HotKeyRecorder(label: shortcut?.label ?? "", allowsPlainKey: false, onClear: clear,
                           onRecordingChange: { app.onHotKeyRecordingChange?($0) }) { code, modifiers, label in
                app.shortcutCoordinator.applyPluginHotKey(id, code: code, modifiers: modifiers, label: label)
            }
            .help(app.pluginHotKeyErrors[id] ?? L10n.text("快捷键"))
            .disabled(!visible).opacity(visible ? 1 : 0.45)
        } checkbox: {
            Toggle(command.title, isOn: Binding(get: { visible }, set: {
                app.setPluginValue(.bool(!$0), key: disabledKey, plugin: plugin)
            }))
            .toggleStyle(SettingsCheckboxStyle())
            .disabled(parentDisabled)
        }
        .compactCommandRow(!isRecord)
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
