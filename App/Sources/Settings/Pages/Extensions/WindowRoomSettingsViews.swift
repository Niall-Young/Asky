import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

struct WindowRoomsSubpage: View {
    private enum Dialog {
        case capture
        case editor(WindowRoom?)
    }

    @Bindable var app: AppModel
    let onBack: () -> Void
    @State private var query = ""
    @State private var dialog: Dialog?
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var enabled: Bool { app.systemPlugins.active(.windows) }

    private var filteredRooms: [WindowRoom] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return app.preferences.windowRooms }
        return app.preferences.windowRooms.filter { room in
            room.name.localizedStandardContains(term)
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
                            dialog = .capture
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
        .onChange(of: app.settingsRouter.highlightNonce) { _, _ in query = "" }
        .onChange(of: app.pendingWindowRoomCapture, initial: true) { _, pending in
            guard pending else { return }
            app.pendingWindowRoomCapture = false
            if enabled { dialog = .capture }
        }
        .settingsDialog(isPresented: dialog != nil) {
            switch dialog {
            case .capture:
                WindowRoomCaptureDialog(app: app, onSave: save, close: { dialog = nil })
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
                app.settingsToast.show(message, kind: .neutral)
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

private struct WindowRoomSettingsRow: View {
    @Bindable var app: AppModel
    let room: WindowRoom
    let enabled: Bool
    let onRestore: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var registrationError: String? { app.windowRoomHotKeyErrors[room.id] }

    private var subtitleText: String {
        let countText = String(format: NSLocalizedString("%d 个窗口", comment: ""), room.items.count)
        let apps = room.uniqueApplicationNames
        guard !apps.isEmpty else { return countText }
        return "\(countText) · \(apps.joined(separator: "、"))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                LauncherFunctionIcon(kind: .windowTiling(room.iconSymbol))
                    .accessibilityHidden(true)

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

                Spacer(minLength: 10)

                HotKeyRecorder(
                    label: room.hotKey?.label ?? "",
                    allowsPlainKey: false,
                    allowsDoubleTapModifier: false,
                    placeholder: NSLocalizedString("快捷键", comment: ""),
                    onClear: { app.shortcutCoordinator.clearWindowRoomHotKey(room.id) },
                    onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    apply: { code, modifiers, label in
                        app.shortcutCoordinator.applyWindowRoomHotKey(room.id, code: code, modifiers: modifiers, label: label)
                    }
                )

                SettingsButton(NSLocalizedString("恢复", comment: ""), action: onRestore)
                    .disabled(!enabled || room.items.isEmpty)

                SettingsMoreMenu(items: [
                    .action(L10n.text("编辑"), onEdit),
                    .action(L10n.text("清除快捷键", table: .windowManagement), disabled: room.hotKey == nil) {
                        app.shortcutCoordinator.clearWindowRoomHotKey(room.id)
                    },
                    .divider,
                    .action(NSLocalizedString("删除场景", comment: ""), destructive: true, onDelete),
                ])
                .accessibilityLabel(L10n.text("更多操作") + " " + room.name)
                .help(L10n.text("更多操作"))
            }

            if let registrationError, !registrationError.isEmpty {
                Text(registrationError)
                    .font(.system(size: SettingsMetrics.errorTextSize))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .padding(.leading, 38)
            }
        }
    }
}

// MARK: - Capture Room Dialog

/// Modal dialog that snapshots currently visible desktop windows and saves selected ones as a new Room.
struct WindowRoomCaptureDialog: View {
    @Bindable var app: AppModel
    let onSave: (WindowRoom) -> Void
    let close: () -> Void

    @State private var name = ""
    @State private var candidates: [WindowRoomCapturedWindow] = []
    @State private var selectedIDs: Set<String> = []
    @State private var autoLaunchMissingApps = true
    @State private var hideOtherWindows = false
    @State private var needsAccessibility = false
    @State private var captureError: String?
    @Environment(\.colorScheme) private var scheme

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !needsAccessibility && !trimmedName.isEmpty && !selectedIDs.isEmpty
    }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString("从当前窗口新建场景", comment: ""),
            width: 560,
            primaryTitle: NSLocalizedString("保存场景", comment: ""),
            primaryDisabled: !canSave,
            primaryAction: saveRoom,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if needsAccessibility {
                    SettingsDialogCard {
                        SettingsDialogCardRow {
                            HStack(spacing: SettingsMetrics.rowSpacing) {
                                Text(NSLocalizedString("需要辅助功能权限", comment: ""))
                                Spacer(minLength: 12)
                                SettingsButton(NSLocalizedString("去授权", comment: ""), isProminent: true) {
                                    PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                                }
                            }
                        }
                    }
                } else {
                    SettingsDialogCard {
                        SettingsDialogCardRow {
                            SettingsTextField(
                                NSLocalizedString("场景名称", comment: ""),
                                text: $name,
                                prompt: Text(NSLocalizedString("例如：Coding、写作", comment: ""))
                            )
                        }
                        SettingsDialogCardDivider()
                        SettingsDialogCardRow {
                            Toggle(NSLocalizedString("恢复时自动启动未运行的应用", comment: ""), isOn: $autoLaunchMissingApps)
                        }
                        SettingsDialogCardDivider()
                        SettingsDialogCardRow {
                            Toggle(NSLocalizedString("隐藏场景外的其他应用窗口", comment: ""), isOn: $hideOtherWindows)
                        }
                    }

                    HStack {
                        Text(String(format: NSLocalizedString("选择要纳入场景的窗口（已选 %d / %d）", comment: ""), selectedIDs.count, candidates.count))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        Spacer(minLength: 8)
                        SettingsButton(NSLocalizedString("刷新窗口列表", comment: "")) {
                            reloadCandidates()
                        }
                    }

                    SettingsDialogCard {
                        if candidates.isEmpty {
                            SettingsDialogCardRow {
                                Text(captureError ?? NSLocalizedString("暂无可见窗口", comment: ""))
                                    .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                            }
                        } else {
                            ScrollView {
                                VStack(spacing: 0) {
                                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                                        if index > 0 {
                                            SettingsDialogCardDivider()
                                        }
                                        captureCandidateRow(candidate)
                                    }
                                }
                            }
                            .frame(maxHeight: 240)
                        }
                    }
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
        .onAppear {
            if name.isEmpty {
                name = defaultRoomName()
            }
            reloadCandidates()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if needsAccessibility {
                reloadCandidates()
            }
        }
    }

    private func captureCandidateRow(_ candidate: WindowRoomCapturedWindow) -> some View {
        let isSelected = selectedIDs.contains(candidate.id)
        return Button {
            if isSelected {
                selectedIDs.remove(candidate.id)
            } else {
                selectedIDs.insert(candidate.id)
            }
        } label: {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(
                    get: { isSelected },
                    set: { checked in
                        if checked { selectedIDs.insert(candidate.id) }
                        else { selectedIDs.remove(candidate.id) }
                    }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()

                appIconView(bundleID: candidate.bundleIdentifier, path: candidate.applicationPath)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(candidate.applicationName)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !candidate.windowTitle.isEmpty, candidate.windowTitle != candidate.applicationName {
                            Text(candidate.windowTitle)
                                .font(.system(size: 12.5))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if candidate.isFullScreen {
                            SettingsStatusBadge(title: NSLocalizedString("全屏", comment: ""), tone: .warning)
                        }
                    }
                    Text("\(candidate.displayName) · \(candidate.normalizedRect.percentSummary)")
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
    }

    private func defaultRoomName() -> String {
        let index = app.preferences.windowRooms.count + 1
        return String(format: NSLocalizedString("场景 %d", comment: ""), index)
    }

    private func reloadCandidates() {
        do {
            let captured = try ToolService.captureWindowRoomCandidates()
            needsAccessibility = false
            captureError = nil
            candidates = captured
            selectedIDs = Set(captured.filter { !$0.isFullScreen }.map(\.id))
        } catch WindowSearchError.accessibility {
            needsAccessibility = true
            candidates = []
            selectedIDs = []
        } catch {
            needsAccessibility = false
            candidates = []
            selectedIDs = []
            captureError = NSLocalizedString("无法读取当前桌面窗口，请稍后重试", comment: "")
        }
    }

    private func saveRoom() {
        let picked = candidates.filter { selectedIDs.contains($0.id) }
        guard !trimmedName.isEmpty, !picked.isEmpty else { return }
        let items = WindowRoomEngine.buildItems(from: picked)
        let room = WindowRoom(
            name: trimmedName,
            iconSymbol: WindowRoom.defaultIconSymbol,
            items: items,
            autoLaunchMissingApps: autoLaunchMissingApps,
            hideOtherWindows: hideOtherWindows
        )
        onSave(room)
    }
}

// MARK: - Edit / Manual Create Room Dialog

/// Modal dialog for editing an existing Room or manually creating a new Room.
struct WindowRoomEditorDialog: View {
    @Bindable var app: AppModel
    let initial: WindowRoom?
    let onSave: (WindowRoom) -> Void
    let close: () -> Void

    @State private var roomID: UUID
    @State private var name: String
    @State private var iconSymbol: String
    @State private var autoLaunchMissingApps: Bool
    @State private var hideOtherWindows: Bool
    @State private var hotKey: WindowShortcutSpec?
    @State private var items: [WindowRoomItem]
    @State private var connectedScreens: [WindowRoomScreen] = []
    @State private var errorMessage: String?
    @Environment(\.colorScheme) private var scheme

    init(
        app: AppModel,
        initial: WindowRoom?,
        onSave: @escaping (WindowRoom) -> Void,
        close: @escaping () -> Void
    ) {
        self.app = app
        self.initial = initial
        self.onSave = onSave
        self.close = close
        _roomID = State(initialValue: initial?.id ?? UUID())
        _name = State(initialValue: initial?.name ?? "")
        _iconSymbol = State(initialValue: initial?.iconSymbol ?? WindowRoom.defaultIconSymbol)
        _autoLaunchMissingApps = State(initialValue: initial?.autoLaunchMissingApps ?? true)
        _hideOtherWindows = State(initialValue: initial?.hideOtherWindows ?? false)
        _hotKey = State(initialValue: initial?.hotKey)
        _items = State(initialValue: initial?.items ?? [])
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool {
        !trimmedName.isEmpty && !items.isEmpty
    }

    var body: some View {
        SettingsDialogScaffold(
            title: NSLocalizedString(initial == nil ? "新建窗口场景" : "编辑窗口场景", comment: ""),
            width: 580,
            primaryTitle: NSLocalizedString("保存", comment: ""),
            primaryDisabled: !isValid,
            primaryAction: commit,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsDialogCard {
                    SettingsDialogCardRow {
                        SettingsTextField(
                            NSLocalizedString("场景名称", comment: ""),
                            text: $name,
                            prompt: Text(NSLocalizedString("例如：Coding、写作", comment: ""))
                        )
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(NSLocalizedString("图标", comment: ""))
                                .font(.system(size: 13))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 32, maximum: 32), spacing: 6)],
                                alignment: .leading,
                                spacing: 6
                            ) {
                                ForEach(WindowRoomIconCatalog.curatedSymbols, id: \.self) { symbol in
                                    Button {
                                        iconSymbol = symbol
                                    } label: {
                                        Image(mingCute: MingCute.resolvedSymbol(symbol, fallback: WindowRoom.defaultIconSymbol), size: 16)
                                            .resizable().scaledToFit()
                                            .frame(width: 16, height: 16)
                                            .foregroundStyle(iconSymbol == symbol ? SettingsPalette.brandForeground(scheme) : ThemeColor.kIcon.color(for: scheme))
                                            .frame(width: 30, height: 30)
                                            .background(
                                                iconSymbol == symbol
                                                    ? SettingsPalette.brandTint(scheme)
                                                    : SolidWindowPalette.settingsButtonBackground(scheme),
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            )
                                    }
                                    .buttonStyle(.pressless)
                                    .accessibilityLabel(symbol)
                                }
                            }
                        }
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        HStack(spacing: SettingsMetrics.rowSpacing) {
                            Text(NSLocalizedString("全局快捷键", comment: ""))
                            Spacer(minLength: 12)
                            HotKeyRecorder(
                                label: hotKey?.label ?? "",
                                allowsPlainKey: false,
                                allowsDoubleTapModifier: false,
                                placeholder: NSLocalizedString("未设置", comment: ""),
                                onClear: { hotKey = nil },
                                onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                                apply: { code, modifiers, label in
                                    let check = app.shortcutCoordinator.validateWindowRoomDraftHotKey(roomID, code: code, modifiers: modifiers)
                                    if case .accepted = check {
                                        hotKey = WindowShortcutSpec(code: code, modifiers: modifiers, label: label)
                                    }
                                    return check
                                }
                            )
                            .frame(width: 152, height: SettingsMetrics.controlHeight)
                            SettingsButton(L10n.text("清除")) {
                                hotKey = nil
                            }
                            .disabled(hotKey == nil)
                            .help(L10n.text("清除快捷键", table: .windowManagement))
                            .accessibilityLabel(L10n.text("清除快捷键", table: .windowManagement))
                        }
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        Toggle(NSLocalizedString("恢复时自动启动未运行的应用", comment: ""), isOn: $autoLaunchMissingApps)
                    }
                    SettingsDialogCardDivider()
                    SettingsDialogCardRow {
                        Toggle(NSLocalizedString("隐藏场景外的其他应用窗口", comment: ""), isOn: $hideOtherWindows)
                    }
                }

                HStack(spacing: 8) {
                    Text(String(format: NSLocalizedString("窗口条目（%d）", comment: ""), items.count))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    Spacer(minLength: 8)
                    SettingsButton(NSLocalizedString("追加当前窗口", comment: "")) {
                        appendCapturedWindows()
                    }
                    SettingsButton(NSLocalizedString("添加应用", comment: "")) {
                        Task { await addApplication() }
                    }
                }

                SettingsDialogCard {
                    if items.isEmpty {
                        SettingsDialogCardRow {
                            Text(NSLocalizedString("暂无窗口", comment: ""))
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, _ in
                                    if index > 0 {
                                        SettingsDialogCardDivider()
                                    }
                                    itemEditorRow(index: index)
                                }
                            }
                        }
                        .frame(maxHeight: 220)
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: SettingsMetrics.errorTextSize))
                        .foregroundStyle(ThemeColor.kTextNegative)
                }
            }
        }
        .labeledContentStyle(SettingsLabelStyle())
        .onAppear {
            connectedScreens = ToolService.connectedWindowRoomScreens()
        }
    }

    private func itemEditorRow(index: Int) -> some View {
        let item = items[index]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                appIconView(bundleID: item.bundleIdentifier, path: item.applicationPath)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.applicationName)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let hint = item.windowTitleHint, !hint.isEmpty, hint != item.applicationName {
                        Text(hint)
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 8)

                SettingsChoice(
                    selection: displaySelectionBinding(for: index),
                    options: displayOptions(for: item.display)
                )
                .fixedSize()

                SettingsChoice(
                    selection: placementSelectionBinding(for: index),
                    options: placementOptions
                )
                .fixedSize()

                SettingsIconButton(systemImage: "trash") {
                    removeItem(at: index)
                }
                .help(NSLocalizedString("移除条目", comment: ""))
                .accessibilityLabel(NSLocalizedString("移除条目", comment: ""))
            }

            if case .relative(let rect) = item.placement {
                HStack(spacing: 10) {
                    Text(NSLocalizedString("相对比例", comment: ""))
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                    percentField(label: "X", value: rect.x) { next in
                        updateRelativeRect(at: index) { $0.x = next }
                    }
                    percentField(label: "Y", value: rect.y) { next in
                        updateRelativeRect(at: index) { $0.y = next }
                    }
                    percentField(label: "W", value: rect.width) { next in
                        updateRelativeRect(at: index) { $0.width = next }
                    }
                    percentField(label: "H", value: rect.height) { next in
                        updateRelativeRect(at: index) { $0.height = next }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 30)
            }
        }
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .padding(.vertical, 10)
    }

    private func percentField(label: String, value: Double, onChange: @escaping (Double) -> Void) -> some View {
        let percent = Int((value * 100).rounded())
        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(ThemeColor.kTextSubtle)
            TextField(
                label,
                value: Binding(
                    get: { percent },
                    set: { raw in
                        let clamped = min(100, max(0, raw))
                        onChange(Double(clamped) / 100.0)
                    }
                ),
                format: .number
            )
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(.system(size: 12, design: .monospaced))
            .multilineTextAlignment(.trailing)
            .frame(width: 34)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(
                SolidWindowPalette.settingsInputBackground(scheme),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(SettingsPalette.separator(scheme), lineWidth: 1)
            )
            Text("%")
                .font(.system(size: 11.5))
                .foregroundStyle(ThemeColor.kTextSubtlest)
        }
    }

    private func updateRelativeRect(at index: Int, mutate: (inout WindowRoomNormalizedRect) -> Void) {
        guard items.indices.contains(index) else { return }
        var rect: WindowRoomNormalizedRect
        if case .relative(let current) = items[index].placement {
            rect = current
        } else {
            rect = .full
        }
        mutate(&rect)
        items[index].placement = .relative(rect.clamped())
    }

    private func displayOptions(for current: WindowRoomDisplayTarget) -> [(String, String)] {
        var options: [(String, String)] = [
            ("primary", NSLocalizedString("主显示器", comment: "")),
        ]
        var seenIDs: Set<Int> = []
        for screen in connectedScreens where !screen.isPrimary {
            seenIDs.insert(screen.id)
            options.append(("screen:\(screen.id)", screen.localizedName))
        }
        if case .display(let id, let savedName, _) = current, !seenIDs.contains(id) {
            let labelName = (savedName?.isEmpty == false ? savedName! : String(format: NSLocalizedString("显示器 %d", comment: ""), id))
            let disconnectedTitle = String(format: NSLocalizedString("%@（已断开）", comment: ""), labelName)
            options.append(("saved:\(id)", disconnectedTitle))
        }
        return options
    }

    private func displaySelectionBinding(for index: Int) -> Binding<String> {
        Binding(
            get: {
                guard items.indices.contains(index) else { return "primary" }
                switch items[index].display {
                case .primary:
                    return "primary"
                case .display(let id, _, _):
                    if connectedScreens.contains(where: { !$0.isPrimary && $0.id == id }) {
                        return "screen:\(id)"
                    }
                    return "saved:\(id)"
                }
            },
            set: { value in
                guard items.indices.contains(index) else { return }
                if value == "primary" {
                    items[index].display = .primary
                } else if value.hasPrefix("screen:"), let id = Int(value.dropFirst("screen:".count)),
                          let screen = connectedScreens.first(where: { $0.id == id }) {
                    let ordered = WindowTilingEngine.orderedScreens(connectedScreens.map(\.tilingScreen))
                    let orderedIdx = ordered.firstIndex(where: { $0.id == id }) ?? 0
                    items[index].display = .display(id: screen.id, localizedName: screen.localizedName, orderedIndex: orderedIdx)
                }
            }
        )
    }

    private var placementOptions: [(String, String)] {
        [("relative", NSLocalizedString("相对比例", comment: ""))]
            + WindowRoomPlacement.availablePresets.map { id in
                ("preset:\(id.rawValue)", L10n.text(WindowTilingCatalog.command(id).titleKey, table: .windowManagement))
            }
    }

    private func placementSelectionBinding(for index: Int) -> Binding<String> {
        Binding(
            get: {
                guard items.indices.contains(index) else { return "relative" }
                switch items[index].placement {
                case .relative:
                    return "relative"
                case .preset(let command):
                    return "preset:\(command.rawValue)"
                }
            },
            set: { value in
                guard items.indices.contains(index) else { return }
                if value == "relative" {
                    if case .relative = items[index].placement { return }
                    items[index].placement = .relative(.leftHalf)
                } else if value.hasPrefix("preset:"),
                          let command = WindowTilingCommandID(rawValue: String(value.dropFirst("preset:".count))) {
                    items[index].placement = .preset(command)
                }
            }
        )
    }

    private func addApplication() async {
        guard let picked = await ToolService.chooseApplicationForWindowRoom(
            title: NSLocalizedString("选择要添加到场景的应用", comment: ""),
            prompt: NSLocalizedString("添加", comment: "")
        ) else { return }
        let existingCount = items.filter { $0.bundleIdentifier == picked.bundleIdentifier }.count
        let defaultPreset: WindowTilingCommandID = items.count.isMultiple(of: 2) ? .leftHalf : .rightHalf
        items.append(WindowRoomItem(
            bundleIdentifier: picked.bundleIdentifier,
            applicationName: picked.name,
            applicationPath: picked.path,
            windowIndex: existingCount,
            display: .primary,
            placement: .preset(defaultPreset)
        ))
        errorMessage = nil
    }

    private func appendCapturedWindows() {
        do {
            let captured = try ToolService.captureWindowRoomCandidates().filter { !$0.isFullScreen }
            guard !captured.isEmpty else {
                errorMessage = NSLocalizedString("未检测到可捕获的可见应用窗口", comment: "")
                return
            }
            let built = WindowRoomEngine.buildItems(from: captured)
            items.append(contentsOf: built)
            reindexDuplicateApps()
            errorMessage = nil
        } catch WindowSearchError.accessibility {
            errorMessage = NSLocalizedString("需要辅助功能权限才能捕获当前桌面窗口", comment: "")
            PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
        } catch {
            errorMessage = NSLocalizedString("无法读取当前桌面窗口", comment: "")
        }
    }

    private func removeItem(at index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
        reindexDuplicateApps()
    }

    private func reindexDuplicateApps() {
        var counts: [String: Int] = [:]
        for idx in items.indices {
            let bundleID = items[idx].bundleIdentifier
            let nextIndex = counts[bundleID, default: 0]
            counts[bundleID] = nextIndex + 1
            items[idx].windowIndex = nextIndex
        }
    }

    private func commit() {
        guard !trimmedName.isEmpty else {
            errorMessage = NSLocalizedString("请填写场景名称", comment: "")
            return
        }
        guard !items.isEmpty else {
            errorMessage = NSLocalizedString("请至少添加一个窗口条目", comment: "")
            return
        }
        reindexDuplicateApps()
        let room = WindowRoom(
            id: roomID,
            name: trimmedName,
            iconSymbol: iconSymbol,
            items: items,
            autoLaunchMissingApps: autoLaunchMissingApps,
            hideOtherWindows: hideOtherWindows,
            hotKey: hotKey
        )
        onSave(room)
    }
}

@MainActor
private func appIconView(bundleID: String, path: String?) -> some View {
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
