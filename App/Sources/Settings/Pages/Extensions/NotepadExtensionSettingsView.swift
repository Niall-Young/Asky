import AppKit
import SwiftUI
import ToolService

/// Built-in Notepad settings page: master toggle, Launcher commands & global shortcuts,
/// live saved note count, and destructive Clear All Notes action.
struct NotepadExtensionSettingsView: View {
    @Bindable var app: AppModel

    private var enabled: Bool {
        app.preferences.notepadEnabled
    }

    private var noteCount: Int {
        app.notepadModel.noteCount
    }

    var body: some View {
        SettingsPageScaffold(tab: .notepad) {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用记事本"), isOn: $app.preferences.notepadEnabled)
                        .accessibilityIdentifier("notepad-enabled-toggle")
                        .settingsHighlightTarget("notepad-enabled", router: app.settingsRouter)

                    Toggle(L10n.text("显示菜单栏图标"), isOn: $app.preferences.showNotepadMenuBarIcon)
                        .disabled(!enabled)
                        .opacity(enabled ? 1 : 0.5)
                        .accessibilityIdentifier("notepad-menubar-icon-toggle")
                        .settingsHighlightTarget("notepad-menubar-icon", router: app.settingsRouter)
                }

                Section(L10n.text("指令与快捷键")) {
                    ForEach(PanelCommand.notepadCommands) { panel in
                        PanelShortcutRow(app: app, panel: panel)
                    }
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)

                Section(L10n.text("笔记数据", table: .notepad)) {
                    LabeledContent(L10n.text("已保存笔记", table: .notepad)) {
                        HStack(spacing: 12) {
                            Text(L10n.format("%d 篇笔记", table: .notepad, noteCount))
                                .monospacedDigit()
                            SettingsButton(L10n.text("清空全部笔记", table: .notepad), role: .destructive) {
                                confirmClearAllNotes()
                            }
                            .disabled(noteCount == 0)
                            .accessibilityIdentifier("notepad-clear-all-button")
                        }
                    }
                    .settingsHighlightTarget("notepad-clear-all", router: app.settingsRouter)
                }
            }
        }
    }

    private func confirmClearAllNotes() {
        let count = noteCount
        guard count > 0 else { return }
        let window = NSApp.keyWindow
        Task { @MainActor in
            let alert = AppDialog.make()
            alert.messageText = L10n.text("清空全部笔记", table: .notepad)
            alert.informativeText = L10n.format("确定要清空全部 %d 篇笔记吗？此操作无法撤销", table: .notepad, count)
            alert.addButton(withTitle: L10n.text("清空", table: .notepad)).hasDestructiveAction = true
            alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
            guard await AppDialog.present(alert, for: window) == .alertFirstButtonReturn else { return }
            app.notepadModel.clearAllNotes()
            app.settingsToast.showSuccess(L10n.text("已清空全部笔记", table: .notepad))
        }
    }
}

struct NotepadExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.notepad
    let titleKey = "记事本"
    let subtitleKey = "用快捷键呼出浮窗，快速记录和搜索多篇 Markdown 笔记"
    var iconAsset: String { SettingsTab.notepad.iconAsset }

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        let crumb = moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb)
        return [
            SettingsSearchItem(
                id: "notepad-enabled",
                title: L10n.text("启用记事本"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["notepad", "note", "markdown", "记事本", "笔记", "浮窗", app.preferences.notepadHotKey?.label ?? ""]
                    .filter { !$0.isEmpty },
                destination: .extensionModule(.notepad, highlightID: "notepad-enabled")
            ),
            SettingsSearchItem(
                id: "notepad-menubar-icon",
                title: L10n.text("显示菜单栏图标"),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["notepad", "note", "menu bar", "status bar", "icon", "记事本", "笔记", "菜单栏", "图标"],
                destination: .extensionModule(.notepad, highlightID: "notepad-menubar-icon")
            ),
            SettingsSearchItem(
                id: "notepad-clear-all",
                title: L10n.text("清空全部笔记", table: .notepad),
                breadcrumb: crumb,
                iconAsset: iconAsset,
                keywords: ["notepad", "clear", "delete", "记事本", "笔记", "清空", "删除"],
                destination: .extensionModule(.notepad, highlightID: "notepad-clear-all")
            ),
        ]
    }
}
