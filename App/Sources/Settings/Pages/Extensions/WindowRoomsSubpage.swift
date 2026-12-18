import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

struct WindowRoomsSubpage: View {
    private enum Dialog {
        case editor(WindowRoom?)
    }

    @Bindable var app: AppModel
    let onBack: () -> Void
    @State private var query = ""
    @State private var shortcutWidth: CGFloat = 0
    @State private var dialog: Dialog?
    @FocusState private var searchFocused: Bool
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
        SettingsPageScaffold {
            SettingsSubpageHeader(title: L10n.text("多窗口场景"), onBack: onBack)
        } content: {
            SettingsForm {
                SettingsToolbarBar(
                    query: $query,
                    focus: $searchFocused,
                    placeholder: "搜索场景或应用",
                    placeholderTable: .windowManagement,
                    searchIdentifier: "window-rooms-search"
                ) {
                    HStack(spacing: 8) {
                        SettingsButton(L10n.text("从当前窗口创建", table: .windowManagement)) {
                            query = ""
                            app.onOpenLauncherForm?(.capture(WindowRoomCaptureForm(app: app)))
                        }
                        .accessibilityIdentifier("window-rooms-capture-button")
                        SettingsButton(L10n.text("手动创建", table: .windowManagement)) {
                            dialog = .editor(nil)
                        }
                        .accessibilityIdentifier("window-rooms-manual-add-button")
                    }
                    .disabled(!enabled)
                }
            } content: {
                let rooms = filteredRooms
                Section {
                    if rooms.isEmpty {
                        Text(app.preferences.windowRooms.isEmpty
                             ? L10n.text("暂无场景", table: .windowManagement)
                             : L10n.text("没有匹配的内容"))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                    }
                    ForEach(rooms) { room in
                        WindowRoomSettingsRow(
                            app: app,
                            room: room,
                            enabled: enabled,
                            shortcutWidth: shortcutWidth,
                            onRestore: { Task { await restoreRoomFromSettings(room) } },
                            onEdit: { dialog = .editor(room) },
                            onDelete: { Task { await confirmDeleteRoom(room) } }
                        )
                        .commandLinkMenu(app, .windowRoom, room.id.uuidString)
                        .settingsHighlightTarget("window-room-\(room.id.uuidString)", router: app.settingsRouter)
                    }
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.5)
            }
        }
        .onPreferenceChange(RoomShortcutWidth.self) { shortcutWidth = $0 }
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
        .settingsDialog(isPresented: dialog != nil) {
            switch dialog {
            case .editor(let room):
                WindowRoomEditorDialog(app: app, initial: room, onSave: save, close: { dialog = nil })
            case nil:
                EmptyView()
            }
        }
    }

    private func save(_ room: WindowRoom) {
        app.preferences.upsertWindowRoom(room)
        dialog = nil
        query = ""
        app.settingsToast.showSuccess(
            String(format: NSLocalizedString("已保存场景「%@」", comment: ""), room.name)
        )
    }

    private func restoreRoomFromSettings(_ room: WindowRoom) async {
        do {
            let report = try await ToolService.restoreWindowRoom(room, options: app.preferences.windowTilingOptions)
            let message = WindowRoomHUD.summaryMessage(for: report)
            if report.hasWarnings {
                app.settingsToast.show(message, kind: .warning)
            } else {
                app.settingsToast.showSuccess(message)
            }
        } catch WindowSearchError.accessibility {
            PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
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
        let confirm = alert.addButton(withTitle: NSLocalizedString("删除", comment: ""))
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = "\r"
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "")).keyEquivalent = "\u{1b}"
        guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
        app.preferences.removeWindowRoom(id: room.id)
        app.windowRoomHotKeyErrors.removeValue(forKey: room.id)
        app.settingsToast.showSuccess(
            String(format: NSLocalizedString("已删除场景「%@」", comment: ""), room.name)
        )
    }
}

/// Keep Restore and Keyword aligned even when the trailing shortcuts differ in length.
private struct RoomShortcutWidth: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct WindowRoomSettingsRow: View {
    @Bindable var app: AppModel
    let room: WindowRoom
    let enabled: Bool
    let shortcutWidth: CGFloat
    let onRestore: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @FocusState private var keywordFocus: UUID?
    private var registrationError: String? { app.windowRoomHotKeyErrors[room.id] }

    private var subtitleText: String {
        let countText = String(format: NSLocalizedString("%d 个窗口", comment: ""), room.items.count)
        let apps = room.uniqueApplicationNames
        guard !apps.isEmpty else { return countText }
        return "\(countText) · \(apps.joined(separator: "、"))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsCommandRow(title: room.name, actions: [
                .action(L10n.text("编辑"), icon: "edit-3", onEdit),
                .divider,
                .action(NSLocalizedString("删除场景", comment: ""), icon: "trash", destructive: true, onDelete),
            ]) {
                LauncherFunctionIcon(kind: .windowRoom(room.iconSymbol))
                    .settingsListIcon()

                VStack(alignment: .leading, spacing: SettingsMetrics.subtitleSpacing) {
                    Text(room.name)
                        .font(.system(size: SettingsMetrics.rowTitleSize))
                        .foregroundStyle(ThemeColor.kText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitleText)
                        .font(.system(size: SettingsMetrics.rowSubtitleSize))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } controls: {
                SettingsButton(NSLocalizedString("恢复", comment: ""), action: onRestore)
                    .disabled(!enabled || room.items.isEmpty)
                SettingsKeywordField(
                    placeholder: L10n.text("关键词"), accessibilityLabel: room.name + " " + L10n.text("关键词"),
                    identifier: "room-keyword-" + room.id.uuidString, initialValue: room.keyword ?? "",
                    width: SettingsMetrics.keywordInputWidth, focus: $keywordFocus, focusValue: room.id
                ) { value in
                    app.commandCoordinator.saveWindowRoomKeyword(value, for: room.id)
                }
                HotKeyRecorder(
                    label: room.hotKey?.label ?? "",
                    allowsPlainKey: false,
                    allowsDoubleTapModifier: false,
                    onClear: { app.shortcutCoordinator.clearWindowRoomHotKey(room.id) },
                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    apply: { code, modifiers, label in
                        app.shortcutCoordinator.applyWindowRoomHotKey(room.id, code: code, modifiers: modifiers, label: label)
                    }
                )
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: RoomShortcutWidth.self, value: proxy.size.width)
                    }
                }
                .frame(minWidth: shortcutWidth, alignment: .trailing)
            }

            if let registrationError, !registrationError.isEmpty {
                Text(registrationError)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .padding(.leading, SettingsMetrics.listTextInset)
            }
        }
    }
}

struct WindowRoomAppIcon: View {
    let bundleID: String
    let path: String?

    var body: some View {
        Group {
            if let icon = ToolService.applicationIcon(bundleIdentifier: bundleID, fallbackPath: path) {
                Image(nsImage: icon)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
            } else {
                LauncherFunctionIcon(kind: .applications)
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}
