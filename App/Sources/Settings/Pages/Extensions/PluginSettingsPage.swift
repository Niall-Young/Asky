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
    @State private var editing = false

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
                    if !(plugin.manifest.configuration ?? []).isEmpty {
                        SettingsButton(L10n.text("配置"), systemImage: "gearshape") { editing = true }
                    }
                }
            } content: {
                Section {
                    Toggle(L10n.text("启用"), isOn: Binding(
                        get: { plugin.enabled },
                        set: { enabled in Task { await app.tools.plugins.setEnabled(plugin.id, enabled) } }
                    ))
                }
                Section(L10n.text("指令与快捷键")) {
                    if filtered.isEmpty {
                        Text(L10n.text("未找到匹配的功能或指令")).foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    ForEach(filtered, id: \.name) { command in
                        PluginSettingsCommandRow(app: app, plugin: plugin, command: command)
                            .settingsHighlightTarget("plugin-field/" + plugin.id + "/cmd-" + command.name,
                                                     router: app.settingsRouter)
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
            .lazyCommandSections(router: app.settingsRouter, lazyRows: true)
        }
        .onChange(of: app.settingsRouter.highlightNonce, initial: true) { _, _ in
            guard let target = app.settingsRouter.highlightTargetID else { return }
            query = ""
            editing = (plugin.manifest.configuration ?? []).contains { target == "plugin-field/" + plugin.id + "/" + $0.key }
        }
        .settingsDialog(isPresented: editing) {
            PluginConfigurationEditor(plugin: plugin, manager: app.tools.plugins, app: app,
                                      saved: { app.settingsToast.showSuccess(L10n.text("已保存")) },
                                      close: { editing = false })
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
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private var id: String { plugin.id + "/" + command.name }
    private var keywordKey: String { "$keyword." + command.name }
    private var keyword: String { plugin.configuration[keywordKey]?.stringValue ?? command.keyword ?? "" }
    private var disabledKey: String { "$disabled." + command.name }
    private var visible: Bool { plugin.configuration[disabledKey]?.boolValue != true }
    private var shortcut: LauncherActionShortcut? { app.preferences.pluginHotKeys[id] }

    var body: some View {
        SettingsCommandRow(title: command.title, actions: [
            .action(L10n.text("清除快捷键"), icon: "delete-3", disabled: shortcut == nil, clear)
        ], editing: focused) {
            HStack(spacing: 8) {
                LauncherFunctionIcon(kind: .plugin).accessibilityHidden(true)
                Text(command.title).lineLimit(1)
            }
            .contentShape(Rectangle())
            .help(command.subtitle ?? command.title)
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
        .compactCommandRow()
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
