import SwiftUI
import Theme
import ToolService

struct CalendarExtensionSettingsView: View {
    @Bindable var app: AppModel
    @Environment(\.colorScheme) private var scheme
    @State private var permission: PermissionState?

    var body: some View {
        SettingsPageScaffold(tab: .calendar) {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用日历"), isOn: $app.calendarEnabled)
                    HStack(spacing: SettingsMetrics.rowSpacing) {
                        Text(L10n.text("系统权限"))
                        Spacer()
                        if let permission {
                            Text(L10n.text(permission.rawValue))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                            if permission != .authorized {
                                SettingsButton(L10n.text("去授权")) {
                                    PermissionAuthorizationWindow.shared.show(.calendar, colorScheme: scheme)
                                }
                            }
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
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
        .task { permission = await SystemPermissions.state(.calendar) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { permission = await SystemPermissions.state(.calendar) }
        }
    }
}
