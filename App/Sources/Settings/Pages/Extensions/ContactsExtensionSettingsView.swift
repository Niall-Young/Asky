import SwiftUI

struct ContactsExtensionSettingsView: View {
    @Bindable var app: AppModel

    var body: some View {
        SettingsPageScaffold(tab: .contacts) {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用联系人"), isOn: $app.preferences.contactsEnabled)
                }
                SettingsSection(L10n.text("系统权限")) {
                    FeaturePermissionRow(permission: .contacts, toast: app.settingsToast)
                }
                SettingsSection(L10n.text("指令与快捷键"), rowsEnabled: app.preferences.contactsEnabled) {
                    ForEach(PanelCommand.contactsCommands) { panel in
                        PanelShortcutRow(app: app, panel: panel, keywordWidth: 104)
                    }
                }
                SettingsSection(L10n.text("快速操作", table: .quickActions)) {
                    SettingsListAddRow(L10n.text("新建联系人"), isDisabled: !app.preferences.contactsEnabled) {
                        app.onOpenLauncherForm?(.contact(ContactForm(direct: true)))
                    }
                    SettingsNavigationRow(L10n.text("打开「通讯录」"), action: {
                        if !ContactsCommand.openAddressBook() {
                            app.settingsToast.showError(L10n.text("无法打开「通讯录」"))
                        }
                    }) {
                        LauncherActionIconView(icon: .application(bundleID: "com.apple.AddressBook"), size: 18)
                    }
                }
            }
        }
    }
}
