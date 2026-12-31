import AppKit
import LocalStore
import SwiftUI
import Theme
import ToolService
import UniformTypeIdentifiers

struct ScriptCommandsSettingsView: View {
    @Bindable var app: AppModel
    @State private var importing = false
    @State private var anchor = AppDialogWeakViewBox()

    var body: some View {
        let ids = AppModel.scriptCommandIDs
        let chords = ids.map { CommandShortcut.launcher(app, commandID: $0).label }
            + app.preferences.scriptHotKeys.values.map(\.label)
        LauncherCatalogPage(tab: .scriptCommands, router: app.settingsRouter, chords: chords) {
            LauncherCatalogCommands(app: app, ids: ids, followsHero: true)
            LauncherCatalogSection(title: L10n.text("快捷脚本")) {
                DSAddActionCell(title: L10n.text("新建快捷脚本")) { app.openScriptEditor() }
                    .accessibilityIdentifier("script-create")
                    .settingsHighlightTarget("script-create", router: app.settingsRouter)
                DSAddActionCell(title: L10n.text("导入脚本…"), icon: "arrow.down.to.line", loading: importing, action: selectFile)
                    .accessibilityIdentifier("script-import")
                    .settingsHighlightTarget("script-import", router: app.settingsRouter)
            } content: {
                if app.scriptCommands.isEmpty { LauncherCatalogEmpty(message: L10n.text("暂无快捷脚本"), symbol: .scripts) }
                LazyVStack(spacing: DSSpacing.none) {
                    ForEach(app.scriptCommands) { item in row(item) }
                }
            }
        }
        .background(AppDialogViewReader(box: anchor))
    }

    private func row(_ item: ScriptCommand) -> some View {
        let id = item.id.uuidString
        let shortcut = CommandShortcut(app: app, panel: .script(item.id))
        let record = SettingsRecordActions(edit: { app.openScriptEditor(editing: item) },
                                           enabled: app.recordEnabled(.script(item.id)), delete: { confirmDelete(item) })
        return LauncherCatalogRow(app: app, title: item.title, detail: item.workingDirectory, middleTruncate: true,
            help: item.workingDirectory ?? item.title, icon: .scriptSearch, aliasLabel: L10n.text("别名"),
            aliasID: "script-alias-" + id,
            alias: app.preferences.scriptAlias(for: id) ?? "", save: {
                guard app.scriptCommands.contains(where: { $0.id == item.id }) else { return .success("") }
                return app.commandCoordinator.saveAlias($0, for: .script(id))
            }, shortcut: .command(shortcut), record: record) {
                DSCellGlyph(symbol: ScriptLauncherDomain.listGlyph, size: LauncherIconTile.size)
                    .foregroundStyle(DSColor.Icon.secondary)
            }
            .settingsHighlightTarget("script-" + id, router: app.settingsRouter)
    }

    private func selectFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ScriptCommand.fileExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSettingsSelection { url in
            guard !importing else { return }
            importing = true
            Task {
                defer { importing = false }
                do {
                    let item = try await Task.detached(priority: .userInitiated) { try ScriptCommand.importing(url) }.value
                    try app.scriptStore.upsert(item)
                    app.reloadScriptCommands()
                } catch { app.settingsToast.showError(error.localizedDescription) }
            }
        }
    }

    private func confirmDelete(_ item: ScriptCommand) {
        guard let window = anchor.view?.window else { return }
        let alert = AppDialog.make()
        alert.messageText = L10n.text("删除快捷脚本")
        alert.informativeText = item.title
        alert.addDeliberateButton(L10n.text("删除"), risk: .deletionWithWarning)
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        Task {
            guard await AppDialog.present(alert, for: window) == .alertFirstButtonReturn,
                  app.scriptCommands.contains(item) else { return }
            do {
                try app.scriptStore.delete(id: item.id)
                app.preferences.disabledRecords.remove(.script(item.id))
                app.preferences.scriptAliases[item.id.uuidString] = nil
                app.preferences.scriptHotKeys[item.id.uuidString] = nil
                app.reloadScriptCommands()
            } catch { app.settingsToast.showError(error.localizedDescription) }
        }
    }
}
