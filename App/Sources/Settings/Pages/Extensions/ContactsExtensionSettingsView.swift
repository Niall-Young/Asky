import Router
import SwiftUI

struct ContactsExtensionSettingsView: View {
    @Bindable var app: AppModel

    @FocusState private var focused: String?

    var body: some View {
        let commands = PanelCommand.contactsCommands
        let width = commands.reduce(DSSizing.shortcutColumn) { current, panel in
            let label = CommandShortcut.launcher(app, commandID: panel.id).label
            return max(current, DSKeycaps.width(for: label) + DSSizing.shortcutAccessory)
        }
        ScrollViewReader { proxy in
            DSSettingsPageTemplate(tab: .contacts) {
                DSFormCardBlock {
                    FeatureSwitchRow(title: L10n.text("启用联系人"), isOn: $app.preferences.contactsEnabled)
                }
                DSFormCardBlock(heading: L10n.text("系统权限")) {
                    FeaturePermissionCell(permission: .contacts, toast: app.settingsToast)
                }
                DSFormCardBlock(heading: L10n.text("指令与快捷键"), inset: DSSpacing.cardRowHorizontalPadding) {
                    ForEach(commands) { commandRow($0, shortcutWidth: width) }
                }
                .disabled(!app.preferences.contactsEnabled)
                DSFormCardBlock(heading: L10n.text("快速操作", table: .quickActions)) {
                    DSAddActionCell(title: L10n.text("新建联系人")) {
                        app.onOpenLauncherForm?(.contact(ContactForm(direct: true)))
                    }
                    .disabled(!app.preferences.contactsEnabled)
                    DSNavigationCell(title: L10n.text("打开「通讯录」"), artwork: {
                        LauncherSystemArtwork.permission(.contacts).dsRowIcon()
                    }) {
                        if !ContactsCommand.openAddressBook() {
                            app.settingsToast.showError(L10n.text("无法打开「通讯录」"))
                        }
                    }
                }
            }
            .environment(\.settingsScrollProxy, proxy)
        }
    }

    // The default "newcontact" is wider than the catalog's 64 pt of editable text.
    // Use the same wider alias slot on all three rows without moving their recorders.
    private func commandRow(_ panel: PanelCommand, shortcutWidth: CGFloat) -> some View {
        let id = panel.id
        let title = panel.localizedTitle
        let shortcut = CommandShortcut.launcher(app, commandID: id)
        return HStack(spacing: DSSpacing.sm) {
            LauncherFunctionIcon(kind: .searchCommand(id)).dsRowIcon()
            DSLabel(title).dsTextStyle(.body).lineLimit(1).help(title)
                .frame(maxWidth: .infinity, alignment: .leading)
            SettingsAliasField(placeholder: L10n.text("别名"), accessibilityLabel: title + " " + L10n.text("别名"),
                               identifier: "command-keyword-" + id, initialValue: app.commandKeyword(id),
                               width: DSSizing.aliasColumn + DSSpacing.xxl, focus: $focused, focusValue: id,
                               onCommit: { app.commandCoordinator.saveLauncherKeyword($0, for: id) })
                .environment(\.settingsInputHeight, DSSizing.inlineInputHeight)
                .padding(.trailing, DSSpacing.sm)
            LauncherCatalogRecorder(app: app, title: title, icon: .searchCommand(id), shortcut: .command(shortcut))
                .frame(width: shortcutWidth, alignment: .leading)
            DSCheckbox(title: title, value: Binding(
                get: { app.preferences.disabledSearchCommands.contains(id) ? .off : .on },
                set: {
                    if $0 == .on { app.preferences.disabledSearchCommands.remove(id) }
                    else { app.preferences.disabledSearchCommands.insert(id) }
                }))
                .accessibilityIdentifier("search-command-enabled-" + id)
        }
        .padding(.leading, DSSpacing.cardRowHorizontalPadding).padding(.trailing, DSSizing.checkInset)
        .frame(height: DSSizing.commandRow).dsRowBoundary()
        .dsCommandAppearance(enabled: !app.preferences.disabledSearchCommands.contains(id))
        .commandLinkMenu(app, url: AskyCommandLink(.command, id).url)
        .settingsHighlightTarget("command-" + id, router: app.settingsRouter)
        .settingsHighlightTarget(panel.highlightID, router: app.settingsRouter)
        .task(id: app.settingsRouter.pendingCommandEditToken) {
            guard app.settingsRouter.pendingCommandEditID == id else { return }
            await Task.yield()
            guard !Task.isCancelled, app.settingsRouter.pendingCommandEditID == id else { return }
            focused = id
            app.settingsRouter.pendingCommandEditID = nil
        }
    }
}
