import AppKit
import LocalStore
import SwiftUI
import Theme
import ToolService
import UniformTypeIdentifiers

struct ScriptCommandsSettingsView: View {
    @Bindable var app: AppModel
    @State private var editor: ScriptCommand?
    @FocusState private var focused: String?

    var body: some View {
        SettingsPageScaffold(tab: .scriptCommands) {
            SettingsForm {
                Section {
                    SettingsListAddRow(L10n.text("新建快捷脚本"), identifier: "script-create") {
                        editor = ScriptCommand()
                    }
                    SettingsListAddRow(L10n.text("导入脚本…"), identifier: "script-import", action: selectFile)
                }
                if !app.scriptCommands.isEmpty {
                    Section {
                        ForEach(app.scriptCommands) { item in row(item) }
                    }
                }
            }
            .lazyCommandSections(router: app.settingsRouter, lazyRows: true)
        }
        .settingsDialog(isPresented: editor != nil) {
            if let item = editor {
                ScriptEditorDialog(app: app, draft: item, editing: app.scriptCommands.contains { $0.id == item.id }) {
                    editor = nil
                }
                .id(item.id)
            }
        }
        .onChange(of: app.settingsRouter.createScript, initial: true) { _, create in
            if create {
                app.settingsRouter.createScript = false
                editor = ScriptCommand()
            }
        }
    }

    private func row(_ item: ScriptCommand) -> some View {
        let id = item.id.uuidString
        let shortcut = CommandShortcut(app: app, panel: .script(item.id))
        let actions: [SettingsMoreMenuItem] = [
            .action(L10n.text("编辑"), icon: "edit-3") { editor = item },
            .divider,
            .action(L10n.text("删除"), icon: "trash") { confirmDelete(item) }
        ]
        return SettingsCommandRow(title: item.title, actions: actions, editing: focused == id, error: shortcut.error) {
            LauncherFunctionIcon(kind: .script).settingsListIcon()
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
        .onTapGesture(count: 2) { editor = item }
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
        guard let window = NSApp.keyWindow else { return }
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

struct ScriptEditorDialog: View {
    let app: AppModel
    @State var draft: ScriptCommand
    let editing: Bool
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var focused = false
    @State private var argument = ""

    var body: some View {
        SettingsDialogScaffold(title: editing ? L10n.text("编辑快捷脚本") : L10n.text("新建快捷脚本"),
            width: 560, primaryTitle: L10n.text("保存"), primaryDisabled: !draft.isValid,
            primaryAction: save, cancelTitle: L10n.text("取消"), close: close,
            leadingLink: SettingsDialogLink(title: L10n.text("试跑"), identifier: "script-test",
                disabled: !draft.isValid || (draft.requiresArgument && argument.isEmpty), action: test)) {
            VStack(alignment: .leading, spacing: 12) {
                field(L10n.text("名称")) {
                    SettingsInputField(L10n.text("名称"), text: $draft.title)
                }
                field(L10n.text("解释器")) {
                    if draft.script.hasPrefix("#!") {
                        Text(draft.effectiveInterpreter).fileNameLineLimit(1)
                    } else {
                        SettingsChoice(selection: $draft.interpreter,
                                       options: ScriptCommand.Interpreter.allCases.map { ($0, $0.rawValue) })
                    }
                }
                field(L10n.text("输出模式")) {
                    SettingsChoice(selection: $draft.outputMode,
                                   options: [(.silentToast, L10n.text("静默轻提示")), (.previewPanel, L10n.text("输出面板"))])
                }
                field(L10n.text("参数提示")) {
                    SettingsInputField(L10n.text("参数提示"), text: optional(\.argumentPlaceholder), prompt: Text(L10n.text("可选")))
                }
                if draft.requiresArgument {
                    field(L10n.text("试跑参数")) {
                        SettingsInputField(draft.argumentPlaceholder ?? "", text: $argument)
                    }
                }
                field(L10n.text("工作目录")) {
                    SettingsInputField(L10n.text("工作目录"), text: optional(\.workingDirectory), prompt: Text("~"))
                }
                SettingsMultilineTextEditor(text: $draft.script, isFocused: $focused, placeholder: L10n.text("脚本代码"),
                    accessibilityLabel: L10n.text("脚本代码"), accessibilityIdentifier: "script-source",
                    scrollsContent: true, monospaced: true)
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .settingsInputChrome(scheme: scheme, focused: focused)
            }
        }
    }

    private func optional(_ path: WritableKeyPath<ScriptCommand, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: path] ?? "" }, set: { draft[keyPath: path] = $0.isEmpty ? nil : $0 })
    }

    private func field(_ label: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 16) {
            Text(label).frame(width: 128, alignment: .leading)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func test() {
        var sample = draft
        sample.isEnabled = true
        app.runScript(sample, argument: sample.requiresArgument ? argument : nil)
    }

    private func save() {
        draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.updatedAt = Date()
        do {
            try app.scriptStore.upsert(draft)
            app.reloadScriptCommands()
            close()
        } catch { WindowRoomHUD.shared.show(error.localizedDescription, kind: .error) }
    }
}
