import SwiftUI

struct CalendarExtensionSettingsView: View {
    @Bindable var app: AppModel

    var body: some View {
        SettingsPageScaffold(tab: .calendar) {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用日历"), isOn: $app.calendarEnabled)
                }
                Section(L10n.text("系统权限")) {
                    FeaturePermissionRow(permission: .calendar, toast: app.settingsToast)
                }
                Section(L10n.text("指令与快捷键")) {
                    ForEach(PanelCommand.calendarCommands) { panel in
                        PanelShortcutRow(app: app, panel: panel)
                    }
                }
                .disabled(!app.calendarEnabled)
                .opacity(app.calendarEnabled ? 1 : 0.5)

                Section {
                    SettingsListAddRow(L10n.text("新建日程"), identifier: "calendar-create-button",
                                       isDisabled: !app.isSearchCommandEnabled(CalendarCommand.create.rawValue)) {
                        app.onOpenLauncherForm?(.calendar(LauncherCalendar(.create, direct: true)))
                    }
                }
            }
        }
    }
}
