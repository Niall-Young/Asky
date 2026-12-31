import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

struct WindowRoomsSubpage: View {
    @Bindable var app: AppModel
    let onBack: () -> Void
    @State private var query = ""
    @State private var creating = false

    var body: some View {
        SettingsPageScaffold(
            search: .init(query: $query, prompt: L10n.text("搜索场景或应用", table: .windowManagement),
                          identifier: "window-rooms-search"),
            iconAction: SettingsPageIconAction(image: Image(mingCute: "plus"),
                title: L10n.text("手动创建", table: .windowManagement),
                identifier: "window-rooms-manual-add-button",
                isDisabled: !app.preferences.windowManagementEnabled) { creating = true }) {
            SettingsSubpageHeader(title: L10n.text("多窗口场景"), onBack: onBack)
        } content: {
            ScrollViewReader { proxy in
                SettingsPageScrollView {
                    WindowRoomsSection(app: app, query: $query, creating: $creating)
                        .frame(maxWidth: DSSizing.readingWidth).frame(maxWidth: .infinity)
                        .environment(\.settingsScrollProxy, proxy)
                }
            }
        }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
    }
}

struct WindowRoomsSection: View {
    @Bindable var app: AppModel
    @Binding var query: String
    var inline = false
    var creating: Binding<Bool> = .constant(false)
    @State private var restoring: UUID?
    @State private var draft: WindowRoomCaptureForm?
    @Environment(\.colorScheme) private var scheme
    private var enabled: Bool { app.preferences.windowManagementEnabled }

    private var filteredRooms: [WindowRoom] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return app.preferences.windowRooms }
        return app.preferences.windowRooms.filter { room in
            room.name.localizedStandardContains(term)
                || room.keyword?.localizedStandardContains(term) == true
                || room.hotKey?.label.localizedStandardContains(term) == true
                || PinyinMatcher.matches(term, in: room.name)
                || room.uniqueApplicationNames.contains { $0.localizedStandardContains(term) }
        }
    }

    var body: some View {
        let rooms = filteredRooms
        DSFormCardBlock(heading: inline ? L10n.text("多窗口场景") : nil) {
            if inline {
                DSAddActionCell(title: L10n.text("新建窗口场景")) {
                    draft = WindowRoomCaptureForm(app: app, captureOnOpen: false)
                }
            }
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DSAddActionCell(title: L10n.text("从当前窗口创建", table: .windowManagement),
                                icon: "layout_4_line") {
                    draft = WindowRoomCaptureForm(app: app)
                }.accessibilityIdentifier("window-rooms-capture-button")
                    .commandLinkMenu(app, .command, "window-room-capture")
            }
            if rooms.isEmpty && !inline {
                LauncherCatalogEmpty(message: app.preferences.windowRooms.isEmpty
                    ? L10n.text("暂无场景", table: .windowManagement) : L10n.text("没有匹配的内容"))
            }
            let width = app.preferences.windowCommandColumnWidth
            ForEach(rooms) { room in
                WindowRoomSettingsRow(
                    app: app, room: room, enabled: enabled, shortcutWidth: width, restoring: restoring,
                    onRestore: { Task { await restoreRoomFromSettings(room) } },
                    onEdit: { draft = WindowRoomCaptureForm(app: app, initial: room) },
                    onDelete: { Task { await confirmDeleteRoom(room) } }
                )
                .commandLinkMenu(app, .windowRoom, room.id.uuidString)
                .settingsHighlightTarget("window-room-\(room.id.uuidString)", router: app.settingsRouter)
            }
            if inline {
                DSNavigationCell(title: L10n.text("搜索场景或应用", table: .windowManagement),
                                 detail: L10n.format("%d 项", rooms.count)) {
                    app.settingsRouter.extensionPath.append(.windowRooms)
                }.accessibilityIdentifier("window-management-rooms-entry")
            }
        }
        .disabled(!enabled)
        .onChange(of: creating.wrappedValue) { _, create in
            if create {
                creating.wrappedValue = false
                draft = WindowRoomCaptureForm(app: app, captureOnOpen: false)
            }
        }
        .settingsDialog(isPresented: draft != nil) {
            if let draft {
                WindowRoomEditorDialog(app: app, form: draft, onSave: save, close: { self.draft = nil })
                    .id(ObjectIdentifier(draft))
            }
        }
    }

    private func save(_ room: WindowRoom) {
        app.preferences.upsertWindowRoom(room)
        draft = nil
        query = ""
        app.settingsToast.showSuccess(
            String(format: NSLocalizedString("已保存场景「%@」", comment: ""), room.name)
        )
    }

    private func restoreRoomFromSettings(_ room: WindowRoom) async {
        guard restoring == nil, app.preferences.windowManagementEnabled,
              app.preferences.enabledWindowRoom(id: room.id) == room,
              ToolAccess.denial(for: .windowManagement) == nil else { return }
        restoring = room.id
        defer { restoring = nil }
        do {
            let report = try await ToolService.restoreWindowRoom(room, options: app.preferences.windowTilingOptions)
            let message = WindowRoomHUD.summaryMessage(for: report)
            if report.hasWarnings {
                app.settingsToast.show(message, kind: .warning)
            } else {
                app.settingsToast.showSuccess(message)
            }
        } catch WindowSearchError.accessibility {
            app.settingsToast.show(L10n.text("需要辅助功能权限"), kind: .warning,
                                   actionTitle: L10n.text("去授权")) { [scheme] in
                PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
            }
        } catch {
            app.settingsToast.showError(
                String(format: NSLocalizedString("无法恢复场景「%@」", comment: ""), room.name)
            )
        }
    }

    private func confirmDeleteRoom(_ room: WindowRoom) async {
        let alert = AppDialog.make()
        alert.messageText = String(format: NSLocalizedString("删除场景「%@」？", comment: ""), room.name)
        alert.informativeText = NSLocalizedString("删除后无法恢复", comment: "")
        alert.addDeliberateButton(NSLocalizedString("删除", comment: ""), risk: .destructive)
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "")).keyEquivalent = "\u{1b}"
        guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
        app.preferences.removeWindowRoom(id: room.id)
        app.windowRoomHotKeyErrors.removeValue(forKey: room.id)
        app.settingsToast.showSuccess(
            String(format: NSLocalizedString("已删除场景「%@」", comment: ""), room.name)
        )
    }
}

struct WindowRoomSettingsRow: View {
    @Bindable var app: AppModel
    let room: WindowRoom
    let enabled: Bool
    let shortcutWidth: CGFloat
    var restoring: UUID?
    let onRestore: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        let icon = LauncherFunctionIcon.Kind.windowRoom(room.iconSymbol)
        let names = room.uniqueApplicationNames.joined(separator: L10n.text("、", table: .windowManagement))
        DSCell(title: room.name,
               preview: true, middleTruncate: true, helpText: room.name + "\n" + names, edit: onEdit,
               artwork: { LauncherFunctionIcon(kind: icon).dsRowIcon() }) {
            HStack(spacing: DSSpacing.sm) {
                WindowAliasField(title: room.name, identifier: "room-keyword-" + room.id.uuidString,
                                 value: room.keyword ?? "", toast: app.settingsToast) {
                    app.commandCoordinator.saveWindowRoomKeyword($0, for: room.id)
                }
                LauncherCatalogRecorder(app: app, title: room.name, icon: icon, shortcut: .init(
                    label: room.hotKey?.label ?? "", error: app.windowRoomHotKeyErrors[room.id],
                    clear: { app.shortcutCoordinator.clearWindowRoomHotKey(room.id) },
                    apply: { app.shortcutCoordinator.applyWindowRoomHotKey(room.id, code: $0, modifiers: $1, label: $2) }
                )).frame(width: max(shortcutWidth, DSSizing.shortcutColumn), alignment: .leading)
                SettingsRowActions(items: menuItems, rowTitle: room.name)
                    .dsActivityOverlay(restoring == room.id).disabled(restoring == room.id)
            }
        }
        .dsCommandAppearance(enabled: enabled && room.isEnabled)
        .focused($focused)
    }

    var menuItems: [SettingsMoreMenuItem] {
        let title = room.isEnabled ? L10n.text("停用", table: .launcher) : L10n.text("启用")
        return [
            .action(L10n.text("恢复"), icon: "arrow.counterclockwise",
                    disabled: restoring != nil || !enabled || !room.isEnabled || room.items.isEmpty, onRestore),
            .action(L10n.text("编辑"), icon: "edit-3", onEdit),
            .action(title, icon: room.isEnabled ? "eye.slash" : "eye") {
                guard let index = app.preferences.windowRooms.firstIndex(where: { $0.id == room.id }) else { return }
                let current = app.preferences.windowRooms[index]
                guard current.isEnabled == room.isEnabled else { return }
                if !current.isEnabled, let key = current.hotKey,
                   case .rejected(let error) = app.shortcutCoordinator.validateWindowRoomDraftHotKey(
                       current.id, code: key.code, modifiers: key.modifiers) {
                    app.settingsToast.showError(error)
                    return
                }
                app.preferences.windowRooms[index].isEnabled.toggle()
                app.windowRoomHotKeyErrors[current.id] = nil
            },
            .divider,
            .action(L10n.text("删除"), icon: "trash", onDelete)
        ]
    }
}

struct WindowRoomAppIcon: View {
    let bundleID: String
    let path: String?

    var size: CGFloat = DSSizing.cellIconSize
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
            } else {
                LauncherFunctionIcon(kind: .applications).dsRowIcon(size: size)
            }
        }
        .frame(width: size, height: size)
        .task(id: bundleID) {
            icon = ToolService.applicationIcon(bundleIdentifier: bundleID, fallbackPath: path)
        }
        .accessibilityHidden(true)
    }
}
