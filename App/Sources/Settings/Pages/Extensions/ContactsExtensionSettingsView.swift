import AppKit
import SwiftUI
import Theme
import ToolService

struct ContactsExtensionSettingsView: View {
    @Bindable var app: AppModel
    @State private var permission = SystemPermissions.contactsState
    @State private var requesting = false

    var body: some View {
        SettingsPageScaffold(tab: .contacts) {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用联系人"), isOn: $app.preferences.contactsEnabled)
                }
                Section(L10n.text("系统权限")) {
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        Text(L10n.text("通讯录"))
                        Text(L10n.text(permission.rawValue)).foregroundStyle(ThemeColor.kTextSubtle)
                        Spacer(minLength: 12)
                        if permission == .notDetermined {
                            SettingsButton(L10n.text("请求授权"), isLoading: requesting,
                                           loadingTitle: L10n.text("正在请求…")) {
                                requesting = true
                                Task { @MainActor in
                                    permission = (try? await SystemPermissions.request(.contacts)) ?? SystemPermissions.contactsState
                                    requesting = false
                                }
                            }
                            .disabled(requesting)
                        } else if permission != .authorized {
                            SettingsButton(L10n.text("打开系统设置")) {
                                do { try SystemPermissions.openSettings(.contacts) }
                                catch { app.settingsToast.showError(L10n.text("无法打开系统设置")) }
                            }
                        }
                    }
                }
                Section(L10n.text("指令与快捷键")) {
                    ForEach(PanelCommand.contactsCommands) { panel in
                        PanelShortcutRow(app: app, panel: panel, keywordWidth: 104)
                    }
                }
                .disabled(!app.preferences.contactsEnabled)
                .opacity(app.preferences.contactsEnabled ? 1 : 0.5)
                Section(L10n.text("快速操作", table: .quickActions)) {
                    SettingsListAddRow(L10n.text("新建联系人"), isDisabled: !app.preferences.contactsEnabled) {
                        app.onOpenLauncherForm?(.contact(ContactForm(direct: true)))
                    }
                    SettingsNavigationRow(L10n.text("打开「通讯录」")) {
                        if !ContactsCommand.openAddressBook() {
                            app.settingsToast.showError(L10n.text("无法打开「通讯录」"))
                        }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permission = SystemPermissions.contactsState
        }
    }
}
