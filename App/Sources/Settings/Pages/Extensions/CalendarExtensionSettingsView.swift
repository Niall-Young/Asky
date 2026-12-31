import SwiftUI

struct CalendarExtensionSettingsView: View {
    @Bindable var app: AppModel

    var body: some View {
        let ids = PanelCommand.calendarCommands.map(\.id)
        LauncherCatalogPage(app: app, tab: .calendar, commands: ids) {
            DSFormCardBlock {
                FeatureSwitchRow(title: L10n.text("启用日历"), isOn: $app.calendarEnabled)
            }
            DSFormCardBlock(heading: L10n.text("系统权限")) {
                FeaturePermissionCell(permission: .calendar, toast: app.settingsToast)
            }
            LauncherCatalogCommands(app: app, ids: ids)

            DSFormCardBlock {
                DSAddActionCell(title: L10n.text("新建日程")) {
                    app.onOpenLauncherForm?(.calendar(LauncherCalendar(.create, direct: true)))
                }
                .accessibilityIdentifier("calendar-create-button")
                .disabled(!app.isSearchCommandEnabled(CalendarCommand.create.rawValue))
            }
        }
    }
}
