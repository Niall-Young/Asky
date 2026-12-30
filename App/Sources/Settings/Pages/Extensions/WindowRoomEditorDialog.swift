import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

/// Modal dialog for editing an existing Room or manually creating a new Room.
struct WindowRoomEditorDialog: View {
    @Bindable var app: AppModel
    let initial: WindowRoom?
    let onSave: (WindowRoom) -> Void
    let close: () -> Void

    private struct PercentField: Hashable {
        let itemID: UUID
        let axis: String
    }

    @FocusState private var focusedPercent: PercentField?
    @State private var capturing = false
    @State private var roomID: UUID
    @State private var name: String
    @State private var iconSymbol: String
    @State private var autoLaunchMissingApps: Bool
    @State private var hideOtherWindows: Bool
    @State private var hotKey: WindowShortcutSpec?
    @State private var items: [WindowRoomItem]
    @State private var connectedScreens: [WindowRoomScreen] = []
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

    private struct RoomIconStyle: ButtonStyle {
        let selected: Bool
        @State private var hovered = false
        @Environment(\.isFocused) private var focused

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background {
                    if !selected {
                        SettingsControlBezel(surface: .card, role: .iconButton, radius: 8, hovered: hovered, focused: focused)
                    }
                }
                .onHover { hovered = $0 }
                .buttonPressScale(configuration.isPressed)
        }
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
                    SettingsCardRow {
                        SettingsTextField(
                            NSLocalizedString("场景名称", comment: ""),
                            text: $name,
                            prompt: Text(NSLocalizedString("例如：Coding、写作", comment: ""))
                        )
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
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
                                    let tileShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    Button {
                                        iconSymbol = symbol
                                    } label: {
                                        Image(mingCute: MingCute.resolvedSymbol(symbol, fallback: WindowRoom.defaultIconSymbol), size: 16)
                                            .resizable().scaledToFit()
                                            .frame(width: 16, height: 16)
                                            .foregroundStyle(iconSymbol == symbol ? SolidWindowPalette.actionForeground(scheme) : ThemeColor.kIcon.color(for: scheme))
                                            .frame(width: 30, height: 30)
                                            .background {
                                                if iconSymbol == symbol {
                                                    tileShape.fill(SolidWindowPalette.actionFill(scheme))
                                                }
                                            }
                                            .contentShape(tileShape)
                                    }
                                    .buttonStyle(RoomIconStyle(selected: iconSymbol == symbol))
                                    .focusEffectDisabled(iconSymbol != symbol)
                                    .accessibilityLabel(symbol)
                                }
                            }
                        }
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        LabeledContent(NSLocalizedString("全局快捷键", comment: "")) {
                            HotKeyRecorder(
                                label: hotKey?.label ?? "",
                                allowsPlainKey: false,
                                allowsDoubleTapModifier: false,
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
                        }
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        Toggle(NSLocalizedString("恢复时自动启动未运行的应用", comment: ""), isOn: $autoLaunchMissingApps)
                    }
                    SettingsCardDivider()
                    SettingsCardRow {
                        Toggle(NSLocalizedString("隐藏场景外的其他应用窗口", comment: ""), isOn: $hideOtherWindows)
                    }
                }

                HStack(spacing: 8) {
                    SettingsSectionTitle(String(format: NSLocalizedString("窗口条目（%d）", comment: ""), items.count))
                    Spacer(minLength: 8)
                    SettingsButton(NSLocalizedString("追加当前窗口", comment: "")) {
                        Task { await appendCapturedWindows() }
                    }
                    .disabled(capturing)
                    SettingsButton(NSLocalizedString("添加应用", comment: "")) {
                        Task { await addApplication() }
                    }
                }

                SettingsDialogCard {
                    if items.isEmpty {
                        SettingsCardRow {
                            Text(NSLocalizedString("暂无窗口", comment: ""))
                                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                        }
                    } else {
                        SettingsScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, _ in
                                    if index > 0 {
                                        SettingsCardDivider()
                                    }
                                    itemEditorRow(index: index)
                                }
                            }
                        }
                        .frame(maxHeight: 220)
                    }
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
                SettingsIconLabel(spacing: 10) {
                    WindowRoomAppIcon(bundleID: item.bundleIdentifier, path: item.applicationPath)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.applicationName)
                            .settingsRowTitle()
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let hint = item.windowTitleHint, !hint.isEmpty, hint != item.applicationName {
                            Text(hint)
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsTextStyle.helper)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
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
                .settingsTrailingIcon()
                .help(NSLocalizedString("移除条目", comment: ""))
                .accessibilityLabel(NSLocalizedString("移除条目", comment: ""))
            }

            if case .relative(let rect) = item.placement {
                HStack(spacing: 10) {
                    Text(NSLocalizedString("相对比例", comment: ""))
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                    percentField(itemID: item.id, label: "X", value: rect.x) { next in
                        updateRelativeRect(at: index) { $0.x = next }
                    }
                    percentField(itemID: item.id, label: "Y", value: rect.y) { next in
                        updateRelativeRect(at: index) { $0.y = next }
                    }
                    percentField(itemID: item.id, label: "W", value: rect.width) { next in
                        updateRelativeRect(at: index) { $0.width = next }
                    }
                    percentField(itemID: item.id, label: "H", value: rect.height) { next in
                        updateRelativeRect(at: index) { $0.height = next }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 30)
            }
        }
        .settingsCardRow()
    }

    private func percentField(itemID: UUID, label: String, value: Double, onChange: @escaping (Double) -> Void) -> some View {
        let field = PercentField(itemID: itemID, axis: label)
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
            .focused($focusedPercent, equals: field)
            .settingsInputChrome(scheme: scheme, focused: focusedPercent == field, cornerRadius: 6)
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
    }

    private func appendCapturedWindows() async {
        guard !capturing else { return }
        capturing = true
        defer { capturing = false }
        do {
            let captured = try await ToolService.captureWindowRoomCandidates().filter { !$0.isFullScreen }
            guard !captured.isEmpty else {
                app.settingsToast.showError(NSLocalizedString("未检测到可捕获的可见应用窗口", comment: ""))
                return
            }
            let built = WindowRoomEngine.buildItems(from: captured)
            items.append(contentsOf: built)
            reindexDuplicateApps()
        } catch WindowSearchError.accessibility {
            app.settingsToast.show(NSLocalizedString("需要辅助功能权限才能捕获当前桌面窗口", comment: ""),
                                   kind: .warning, actionTitle: L10n.text("去授权")) { [scheme] in
                PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
            }
        } catch {
            app.settingsToast.showError(NSLocalizedString("无法读取当前桌面窗口", comment: ""))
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
            app.settingsToast.showError(NSLocalizedString("请填写场景名称", comment: ""))
            return
        }
        guard !items.isEmpty else {
            app.settingsToast.showError(NSLocalizedString("请至少添加一个窗口条目", comment: ""))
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
            keyword: initial?.keyword,
            hotKey: hotKey
        )
        onSave(room)
    }
}
