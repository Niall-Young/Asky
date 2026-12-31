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
    @State private var selectedID: UUID?
    @State private var chosenAnchor: [UUID: Int] = [:]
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

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool {
        !trimmedName.isEmpty && !items.isEmpty
    }

    var body: some View {
        DSSettingsDialogTemplate(
            title: NSLocalizedString(initial == nil ? "新建窗口场景" : "编辑窗口场景", comment: ""),
            width: 748,
            primaryTitle: NSLocalizedString("保存", comment: ""),
            primaryDisabled: !isValid,
            primaryAction: commit,
            cancelTitle: NSLocalizedString("取消", comment: ""),
            close: close
        ) {
            HStack(alignment: .top, spacing: DSSpacing.lg) {
                VStack(spacing: DSSpacing.sm) {
                    preview
                    DSSectionCard {
                        DSCell(title: L10n.text("场景名称")) {
                            DSInput(text: $name, placeholder: L10n.text("例如：Coding、写作"))
                                .frame(width: 220)
                        }
                    }
                    SettingsScrollView {
                        DSSectionCard {
                            DSAddActionCell(title: L10n.text("添加应用")) { Task { await addApplication() } }
                            DSAddActionCell(title: L10n.text("追加当前窗口"), icon: "macwindow.on.rectangle", loading: capturing) {
                                Task { await appendCapturedWindows() }
                            }.disabled(capturing)
                            ForEach(items) { item in itemEditorRow(item) }
                        }
                    }
                }
                .frame(width: 376)
                SettingsScrollView {
                    VStack(spacing: DSSpacing.sectionGap) {
                        if let selected { inspector(selected) }
                        sceneSettings
                    }
                }
            }.frame(height: 470)
        }
        .onAppear { connectedScreens = ToolService.connectedWindowRoomScreens() }
    }

    private var sceneSettings: some View {
        DSSectionCard {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                DSLabel(L10n.text("图标")).dsTextStyle(.cellTitle)
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 32, maximum: 32), spacing: 6)],
                    alignment: .leading,
                    spacing: 6
                ) {
                    ForEach(WindowRoomIconCatalog.curatedSymbols, id: \.self) { symbol in
                        Button { iconSymbol = symbol } label: {
                            Image(mingCute: MingCute.resolvedSymbol(symbol, fallback: WindowRoom.defaultIconSymbol),
                                  size: DSSizing.compactIcon)
                                .foregroundStyle(iconSymbol == symbol ? DSColor.Surface.onBrand(scheme) : DSColor.Icon.primary)
                                .frame(width: DSSizing.formInputHeight, height: DSSizing.formInputHeight)
                                .background(iconSymbol == symbol ? DSColor.Surface.brand(scheme) : DSColor.Surface.action,
                                            in: DSRadius.shape(DSRadius.md))
                        }
                        .buttonStyle(.pressScale).dsControlFocus().accessibilityLabel(symbol)
                        .accessibilityAddTraits(iconSymbol == symbol ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).padding(.vertical, DSSpacing.sm).dsRowBoundary()
            DSCell(title: L10n.text("全局快捷键")) {
                LauncherCatalogRecorder(app: app, title: L10n.text("全局快捷键"), icon: .windowRoom(iconSymbol),
                                        shortcut: .init(label: hotKey?.label ?? "", clear: { hotKey = nil },
                                                        apply: applyShortcut))
                    .frame(width: 130, alignment: .leading)
            }
            FeatureSwitchRow(title: L10n.text("恢复时自动启动未运行的应用"), isOn: $autoLaunchMissingApps)
            FeatureSwitchRow(title: L10n.text("隐藏场景外的其他应用窗口"), isOn: $hideOtherWindows)
        }
    }

    private var selected: WindowRoomItem? {
        items.first { $0.id == selectedID } ?? items.first
    }

    @ViewBuilder private var preview: some View {
        if let screen = WindowRoomEngine.resolveScreen(for: selected?.display ?? .primary, in: connectedScreens)?.screen {
            WindowLayoutPreview(screen: screen, screens: connectedScreens, items: items,
                                selected: selected?.id, gap: CGFloat(app.preferences.windowGap)) { selectedID = $0 }
        } else {
            LauncherCatalogEmpty(message: L10n.text("暂无窗口")).frame(height: 222)
        }
    }

    private func applyShortcut(_ code: UInt32, _ modifiers: UInt32, _ label: String) -> HotKeyApplyResult {
        let result = app.shortcutCoordinator.validateWindowRoomDraftHotKey(roomID, code: code, modifiers: modifiers)
        if case .accepted = result {
            hotKey = WindowShortcutSpec(code: code, modifiers: modifiers, label: label)
        }
        return result
    }

    private func itemEditorRow(_ item: WindowRoomItem) -> some View {
        HStack(spacing: DSSpacing.sm) {
            Button { selectedID = item.id } label: {
                HStack(alignment: .top, spacing: DSSpacing.sm) {
                    WindowRoomAppIcon(bundleID: item.bundleIdentifier, path: item.applicationPath)
                        .padding(.top, DSSpacing.xxs)
                    VStack(alignment: .leading, spacing: DSSpacing.none) {
                        DSLabel(item.applicationName).dsTextStyle(.body).fileNameLineLimit(1)
                        if let hint = item.windowTitleHint, !hint.isEmpty, hint != item.applicationName {
                            DSLabel(hint).dsTextStyle(.caption, color: DSColor.Text.tertiary).fileNameLineLimit(1)
                        }
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.pressless).dsControlFocus()
            DSButton(title: L10n.text("移除条目"), style: .iconOnly, icon: "trash") {
                if selectedID == item.id { selectedID = nil }
                chosenAnchor[item.id] = nil
                items.removeAll { $0.id == item.id }
                reindexDuplicateApps()
            }
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .frame(height: DSSizing.cellSingleHeight)
        .background(selected?.id == item.id ? DSColor.Interaction.selected : DSColor.Border.none)
        .dsRowBoundary()
    }

    private func normalized(_ item: WindowRoomItem) -> WindowRoomNormalizedRect {
        if case .relative(let rect) = item.placement { return rect.clamped() }
        guard let result = WindowRoomEngine.resolvePlacement(for: item, screens: connectedScreens, gap: 0) else {
            return .leftHalf
        }
        return WindowRoomEngine.normalize(frame: result.frame, on: result.screen)
    }

    private func inspector(_ item: WindowRoomItem) -> some View {
        let row = $items.dsRow(item)
        let rect = normalized(item)
        return DSSectionCard {
            DSCell(title: item.applicationName) {
                DSSelect(selection: displaySelectionBinding(for: row), options: displayOptions(for: item.display))
            }
            DSCell(title: L10n.text("相对比例")) {
                DSSelect(selection: placementSelectionBinding(for: row), options: placementOptions)
            }
            HStack {
                percentField(itemID: item.id, label: "W", value: rect.width) { next in
                    updateRelativeRect(row) { $0.width = next }
                }
                Spacer()
                percentField(itemID: item.id, label: "H", value: rect.height) { next in
                    updateRelativeRect(row) { $0.height = next }
                }
            }.padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
            HStack {
                percentField(itemID: item.id, label: "X", value: rect.x) { next in
                    updateRelativeRect(row) { $0.x = next }
                }
                Spacer()
                percentField(itemID: item.id, label: "Y", value: rect.y) { next in
                    updateRelativeRect(row) { $0.y = next }
                }
            }.padding(.horizontal, DSSpacing.cardRowHorizontalPadding).frame(height: DSSizing.cellSingleHeight).dsRowBoundary()
            FeatureSwitchRow(title: L10n.text("窗口间距", table: .windowManagement), isOn: row.usesPreferredGap)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: DSSpacing.xs) {
                ForEach(0..<9, id: \.self) { index in
                    let x = Double(index % 3) / 2
                    let y = Double(index / 3) / 2
                    let target = WindowRoomNormalizedRect(x: x * (1 - rect.width), y: y * (1 - rect.height),
                                                          width: rect.width, height: rect.height)
                    // When an axis spans the screen, three anchors have the same placement.
                    let anchor = chosenAnchor[item.id] ?? 4
                    let active = target == rect && (rect.height < 1 || index / 3 == anchor / 3)
                        && (rect.width < 1 || index % 3 == anchor % 3)
                    Button {
                        chosenAnchor[item.id] = index
                        row.wrappedValue.placement = .relative(target)
                    } label: {
                        DSRadius.shape(DSRadius.xs).strokeBorder(DSColor.Icon.secondary, lineWidth: DSBorderWidth.regular)
                            .frame(width: 24, height: 18)
                            .overlay {
                                DSRadius.shape(DSRadius.xs).fill(DSColor.Icon.primary).frame(width: 8, height: 6)
                                    .offset(x: (x - 0.5) * 10, y: (y - 0.5) * 6)
                            }
                            .frame(width: 80, height: DSSizing.formInputHeight)
                            .background(active ? DSColor.Interaction.selected : DSColor.Border.none,
                                        in: DSRadius.shape(DSRadius.sm))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressScale).dsControlFocus()
                    .accessibilityLabel(target.percentSummary).accessibilityAddTraits(active ? .isSelected : [])
                }
            }.padding(.horizontal, DSSpacing.cardRowHorizontalPadding).padding(.vertical, DSSpacing.sm)
        }
    }

    private func percentField(itemID: UUID, label: String, value: Double, onChange: @escaping (Double) -> Void) -> some View {
        let field = PercentField(itemID: itemID, axis: label)
        let percent = Int((value * 100).rounded())
        return HStack(spacing: 4) {
            DSLabel(label).dsTextStyle(.monoCode, color: DSColor.Text.secondary)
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
            .font(Font(DSTypography.Token.control.font)).monospacedDigit().offset(y: DSTypography.editorOffset)
            .multilineTextAlignment(.trailing)
            .frame(width: 34)
            .padding(.horizontal, 5)
            .frame(height: DSSizing.inlineInputHeight)
            .focused($focusedPercent, equals: field)
            .focusEffectDisabled().fieldChrome(focused: focusedPercent == field, hovered: false)
            DSLabel("%").dsTextStyle(.caption, color: DSColor.Text.tertiary)
        }
    }

    private func updateRelativeRect(_ row: Binding<WindowRoomItem>, mutate: (inout WindowRoomNormalizedRect) -> Void) {
        var rect = normalized(row.wrappedValue)
        mutate(&rect)
        row.wrappedValue.placement = .relative(rect.clamped())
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

    private func displaySelectionBinding(for row: Binding<WindowRoomItem>) -> Binding<String> {
        Binding(
            get: {
                switch row.wrappedValue.display {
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
                if value == "primary" {
                    row.wrappedValue.display = .primary
                } else if value.hasPrefix("screen:"), let id = Int(value.dropFirst("screen:".count)),
                          let screen = connectedScreens.first(where: { $0.id == id }) {
                    let ordered = WindowTilingEngine.orderedScreens(connectedScreens.map(\.tilingScreen))
                    let orderedIdx = ordered.firstIndex(where: { $0.id == id }) ?? 0
                    row.wrappedValue.display = .display(id: screen.id, localizedName: screen.localizedName, orderedIndex: orderedIdx)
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

    private func placementSelectionBinding(for row: Binding<WindowRoomItem>) -> Binding<String> {
        Binding(
            get: {
                switch row.wrappedValue.placement {
                case .relative:
                    return "relative"
                case .preset(let command):
                    return "preset:\(command.rawValue)"
                }
            },
            set: { value in
                if value == "relative" {
                    if case .relative = row.wrappedValue.placement { return }
                    row.wrappedValue.placement = .relative(normalized(row.wrappedValue))
                } else if value.hasPrefix("preset:"),
                          let command = WindowTilingCommandID(rawValue: String(value.dropFirst("preset:".count))) {
                    row.wrappedValue.placement = .preset(command)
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
        selectedID = items.last?.id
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
            selectedID = built.first?.id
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
            isEnabled: initial?.isEnabled ?? true,
            keyword: initial?.keyword,
            hotKey: hotKey
        )
        onSave(room)
    }
}

private struct WindowLayoutPreview: View {
    let screen: WindowRoomScreen
    let screens: [WindowRoomScreen]
    let items: [WindowRoomItem]
    let selected: UUID?
    let gap: CGFloat
    let select: (UUID) -> Void

    var body: some View {
        VStack(spacing: DSSpacing.sm) {
            GeometryReader { proxy in
                let scale = min(proxy.size.width / screen.frame.width, proxy.size.height / screen.frame.height)
                let width = screen.frame.width * scale
                let height = screen.frame.height * scale
                ZStack(alignment: .topLeading) {
                    LinearGradient(colors: [DSColor.Surface.desktopSky, DSColor.Surface.desktopRidge,
                                            DSColor.Surface.desktopLake], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .overlay(alignment: .topLeading) {
                            Ellipse().fill(DSColor.Surface.desktopLake.opacity(0.42))
                                .frame(width: width * 1.5, height: height)
                                .rotationEffect(.degrees(-24)).offset(x: -width * 0.3, y: height * 0.48)
                        }
                    Rectangle().fill(DSColor.Border.glassRim.opacity(0.32)).frame(height: 7)
                    HStack(spacing: DSSpacing.xxs) {
                        ForEach(0..<12, id: \.self) { _ in
                            DSRadius.shape(DSRadius.xs).fill(DSColor.Border.glassRim).frame(width: 9, height: 9)
                        }
                    }.padding(DSSpacing.xxs).background(DSColor.Border.glassRim.opacity(0.28), in: DSRadius.shape(DSRadius.sm))
                        .frame(width: width, height: height - DSSpacing.xxs, alignment: .bottom)
                    ForEach(items) { item in
                        if let result = WindowRoomEngine.resolvePlacement(for: item, screens: screens, gap: gap),
                           result.screen.id == screen.id {
                            let active = item.id == selected
                            let frame = result.frame
                            Button { select(item.id) } label: {
                                DSRadius.shape(DSRadius.sm).fill(DSColor.Surface.cardElevated.opacity(active ? 0.90 : 0.38))
                                    .overlay {
                                        DSRadius.shape(DSRadius.sm).strokeBorder(active ? DSColor.Icon.accent : DSColor.Border.glassRim,
                                            lineWidth: DSBorderWidth.focus)
                                    }
                                    .overlay {
                                        if frame.width * scale > 36 && frame.height * scale > 30 {
                                            WindowRoomAppIcon(bundleID: item.bundleIdentifier, path: item.applicationPath)
                                        }
                                    }
                                    .frame(width: frame.width * scale, height: frame.height * scale)
                            }
                            .buttonStyle(.pressless).dsControlFocus().accessibilityLabel(item.applicationName)
                            .offset(x: (frame.minX - screen.frame.minX) * scale, y: (frame.minY - screen.frame.minY) * scale)
                            .zIndex(active ? 1 : 0)
                        }
                    }
                }
                .frame(width: width, height: height, alignment: .topLeading)
                .clipShape(DSRadius.shape(DSRadius.md))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                DSLabel(screen.localizedName).dsTextStyle(.caption, color: DSColor.Text.tertiary).lineLimit(1)
                Spacer()
                DSLabel("\(Int(screen.frame.width)) × \(Int(screen.frame.height))")
                    .dsTextStyle(.caption, color: DSColor.Text.tertiary)
            }
        }.frame(height: 222)
    }
}
