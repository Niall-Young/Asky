import SwiftUI

/// Built-in Notepad settings page. Wave 2 adds note count and Clear All Notes action.
struct NotepadExtensionSettingsView: View {
    @Bindable var app: AppModel

    private var enabled: Bool {
        app.preferences.notepadEnabled
    }

    var body: some View {
        SettingsPageScaffold(tab: .notepad) {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用记事本"), isOn: $app.preferences.notepadEnabled)
                        .accessibilityIdentifier("notepad-enabled-toggle")
                        .settingsHighlightTarget("notepad-enabled", router: app.settingsRouter)
                }

                Section(L10n.text("指令与快捷键")) {
                    PanelShortcutRow(app: app, panel: .notepad)
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
            }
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
        ]
    }
}
