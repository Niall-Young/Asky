import AppKit
import LocalStore
import SwiftUI
import Theme
import ToolService
import UniformTypeIdentifiers

struct ScriptCommandsSettingsView: View {
    @Bindable var app: AppModel
    @State private var anchor = AppDialogWeakViewBox()
    @FocusState private var focused: String?

    var body: some View {
        SettingsPageScaffold(tab: .scriptCommands) {
            SettingsForm {
                Section(L10n.text("指令与快捷键")) {
                    ForEach(AppModel.scriptCommandIDs, id: \.self) { id in
                        LauncherSearchCommandRow(app: app, commandID: id, focus: $focused)
                            .settingsHighlightID("command-" + id)
                    }
                }
                Section {
                    SettingsListAddRow(L10n.text("新建快捷脚本"), identifier: "script-create") {
                        app.openScriptEditor()
                    }
                    .settingsHighlightTarget("script-create", router: app.settingsRouter)
                    SettingsListAddRow(L10n.text("导入脚本…"), identifier: "script-import", action: selectFile)
                        .settingsHighlightTarget("script-import", router: app.settingsRouter)
                }
                if !app.scriptCommands.isEmpty {
                    Section {
                        ForEach(app.scriptCommands) { item in row(item) }
                    }
                }
            }
            .lazyCommandSections(router: app.settingsRouter, lazyRows: true)
        }
        .background(AppDialogViewReader(box: anchor))
    }

    private func row(_ item: ScriptCommand) -> some View {
        let id = item.id.uuidString
        let shortcut = CommandShortcut(app: app, panel: .script(item.id))
        let actions: [SettingsMoreMenuItem] = [
            .action(L10n.text("编辑"), icon: "edit-3") { app.openScriptEditor(editing: item) },
            .divider,
            .action(L10n.text("删除"), icon: "trash") { confirmDelete(item) }
        ]
        return SettingsCommandRow(title: item.title, actions: actions, editing: focused == id, error: shortcut.error) {
            SettingsListGlyph(symbol: ScriptLauncherDomain.listGlyph)
            Text(item.title)
                .settingsRowTitle()
                .font(.system(size: SettingsMetrics.rowTitleSize))
                .foregroundStyle(item.isEnabled ? ThemeColor.kText : ThemeColor.kTextSubtle)
                .lineLimit(1)
        } controls: {
            SettingsKeywordField(placeholder: L10n.text("关键词"), accessibilityLabel: item.title + " " + L10n.text("关键词"),
                                 identifier: "script-keyword-" + id, initialValue: app.preferences.scriptAliases[id] ?? "",
                                 width: SettingsMetrics.keywordInputWidth, focus: $focused, focusValue: id) {
                app.commandCoordinator.saveAlias($0, for: .script(id))
            }
            shortcut.recorder(app)
        } checkbox: {
            Toggle(item.title, isOn: Binding(get: { item.isEnabled }, set: { enabled in
                do {
                    guard var current = try app.scriptStore.command(id: item.id) else { return }
                    current.isEnabled = enabled
                    current.updatedAt = Date()
                    try app.scriptStore.upsert(current)
                    app.reloadScriptCommands()
                } catch { WindowRoomHUD.shared.show(error.localizedDescription, kind: .error) }
            }))
            .toggleStyle(SettingsCheckboxStyle())
            .accessibilityIdentifier("script-enabled-" + id)
        }
        .onTapGesture(count: 2) { app.openScriptEditor(editing: item) }
        .settingsHighlightTarget("script-" + id, router: app.settingsRouter)
    }

    private func selectFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ScriptCommand.fileExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSettingsSelection { url in
            Task {
                do {
                    let item = try await Task.detached(priority: .userInitiated) { try ScriptCommand.importing(url) }.value
                    try app.scriptStore.upsert(item)
                    app.reloadScriptCommands()
                } catch { WindowRoomHUD.shared.show(error.localizedDescription, kind: .error) }
            }
        }
    }

    private func confirmDelete(_ item: ScriptCommand) {
        guard let window = anchor.view?.window else { return }
        let alert = AppDialog.make()
        alert.messageText = L10n.text("删除快捷脚本")
        alert.informativeText = item.title
        alert.addButton(withTitle: L10n.text("删除"))
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        Task {
            guard await AppDialog.present(alert, for: window) == .alertFirstButtonReturn,
                  app.scriptCommands.contains(item) else { return }
            do {
                try app.scriptStore.delete(id: item.id)
                app.preferences.scriptAliases[item.id.uuidString] = nil
                app.preferences.scriptHotKeys[item.id.uuidString] = nil
                app.reloadScriptCommands()
            } catch { WindowRoomHUD.shared.show(error.localizedDescription, kind: .error) }
        }
    }
}
