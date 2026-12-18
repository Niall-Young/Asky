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
    @FocusState private var searchFocused: Bool
    @State private var editor: PluginConfigurationEditor.Mode?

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
        SettingsPageScaffold {
            SettingsPageHeader(title: plugin.manifest.name)
        } content: {
            let filtered = commands
            SettingsForm {
                SettingsToolbarBar(query: $query, focus: $searchFocused, placeholder: "搜索指令或名称",
                                   searchIdentifier: "plugin-command-search") {
                    HStack(spacing: 8) {
                        if !(plugin.manifest.configuration ?? []).isEmpty {
                            SettingsButton(L10n.text("配置"), systemImage: "gearshape") { editor = .configuration }
                                .accessibilityIdentifier("plugin-configure")
                        }
                        if let list = plugin.manifest.settingsList {
                            SettingsButton(list.createTitle, systemImage: "plus") { editor = .item(list, original: nil) }
                                .disabled(!plugin.enabled)
                                .accessibilityIdentifier("plugin-create-item")
                        }
                    }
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
            editor = (plugin.manifest.configuration ?? []).contains {
                target == "plugin-field/" + plugin.id + "/" + $0.key
            } ? .configuration : nil
        }
        .settingsDialog(isPresented: editor != nil) {
            if let editor {
                PluginConfigurationEditor(plugin: plugin, manager: app.tools.plugins, app: app, mode: editor,
                                          saved: { app.settingsToast.showSuccess(L10n.text("已保存")) },
                                          close: { self.editor = nil })
            }
        }
    }

    private func row(_ command: PluginCommand, actions: [SettingsMoreMenuItem]) -> some View {
        PluginSettingsCommandRow(app: app, plugin: plugin, command: command, actions: actions)
            .settingsHighlightTarget("plugin-field/" + plugin.id + "/cmd-" + command.name, router: app.settingsRouter)
    }

    private func commandActions(_ command: PluginCommand) -> [SettingsMoreMenuItem] {
        guard let list = plugin.manifest.settingsList, list.command == command.name else { return [] }
        var actions = [SettingsMoreMenuItem]()
        if !(plugin.manifest.configuration ?? []).isEmpty {
            actions.append(.action(L10n.text("配置"), icon: "gearshape") { editor = .configuration })
        }
        actions.append(.action(list.createTitle, icon: "plus") { editor = .item(list, original: nil) })
        return actions
    }

    private func open(_ item: PluginCommand, list: PluginSettingsList, deleting: Bool = false) {
        guard let id = item.indexedID else { return }
        let window = NSApp.keyWindow
        Task {
            do {
                let original = try await app.tools.plugins.settingsItem(for: plugin, id: id)
                guard deleting else {
                    editor = .item(list, original: original)
                    return
                }
                let alert = AppDialog.make()
                alert.messageText = L10n.text("删除这一项？")
                alert.informativeText = item.title
                alert.addButton(withTitle: L10n.text("删除")).hasDestructiveAction = true
                alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
                guard let window, await AppDialog.present(alert, for: window) == .alertFirstButtonReturn else { return }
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
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private var id: String { plugin.id + "/" + command.name }
    private var isRecord: Bool {
        command.indexedID != nil && command.entryName == plugin.manifest.settingsList?.command
    }
    private var keywordKey: String { "$keyword." + command.name }
    private var keyword: String { plugin.configuration[keywordKey]?.stringValue ?? command.keyword ?? "" }
    private var disabledKey: String { "$disabled." + command.name }
    private var visible: Bool { plugin.configuration[disabledKey]?.boolValue != true }
    private var shortcut: LauncherActionShortcut? { app.preferences.pluginHotKeys[id] }

    var body: some View {
        SettingsCommandRow(title: command.title, actions: actions, editing: focused) {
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
                HStack(spacing: 8) {
                    LauncherFunctionIcon(kind: .pluginCommand(command, logo: app.pluginLogo(plugin.id)))
                        .accessibilityHidden(true)
                    Text(command.title).lineLimit(1)
                }
                .contentShape(Rectangle())
                .help(command.subtitle ?? command.title)
            }
        } controls: {
            TextField(L10n.text("关键词"), text: $draft)
                .labelsHidden().textFieldStyle(.plain)
                .font(.system(size: 13.5, design: .monospaced))
                .focused($focused)
                .settingsInputSurface(scheme: scheme, focused: focused, horizontalPadding: 8)
                .frame(width: SettingsMetrics.keywordInputWidth)
                .onChange(of: keyword, initial: true) { _, value in if !focused { draft = value } }
                .onSubmit { focused = false }
                .onChange(of: focused) { _, value in if !value { commitKeyword() } }
                .disabled(!visible).opacity(visible ? 1 : 0.45)
            HotKeyRecorder(label: shortcut?.label ?? "", allowsPlainKey: false, onClear: clear,
                           onRecordingChange: { app.onHotKeyRecordingChange?($0) }) { code, modifiers, label in
                if let name = ShortcutCoordinator.conflictingTitle(in: app.preferences, for: .pluginCommand(id),
                                                                    code: code, modifiers: modifiers) {
                    return .rejected(name)
                }
                guard app.onHotKeyProbe?(code, modifiers) != false else { return .rejected(L10n.text("组合键已被占用，请换一个")) }
                app.preferences.pluginHotKeys[id] = LauncherActionShortcut(code: code, modifiers: modifiers, label: label)
                return .accepted
            }
            .help(app.pluginHotKeyErrors[id] ?? L10n.text("快捷键"))
            .disabled(!visible).opacity(visible ? 1 : 0.45)
            Toggle(command.title, isOn: Binding(get: { visible }, set: {
                app.setPluginValue(.bool(!$0), key: disabledKey, plugin: plugin)
            }))
            .toggleStyle(SettingsCheckboxStyle())
        }
        .compactCommandRow(!isRecord)
        if let message = app.pluginHotKeyErrors[id] {
            Text(message).font(.system(size: SettingsMetrics.errorTextSize)).foregroundStyle(ThemeColor.kTextNegative)
        }
    }

    private func clear() { app.preferences.pluginHotKeys[id] = nil }

    private func commitKeyword() {
        draft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft != keyword else { return }
        app.setPluginValue(.string(draft), key: keywordKey, plugin: plugin) { draft = keyword }
    }
}
