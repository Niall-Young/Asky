import AppKit
import Contracts
import SwiftUI
import ToolService

struct WindowRoomEditorDialog: View {
    let app: AppModel
    let form: WindowRoomCaptureForm
    let onSave: (WindowRoom) -> Void
    let close: () -> Void
    @State private var anchor = ChatBubbleAnchorBox()
    @State private var height: CGFloat = 660

    var body: some View {
        let creating = form.initial == nil
        DSFormDialog(title: creating ? L10n.text("新建窗口场景") : L10n.text("编辑窗口场景"), width: 752,
                     primaryTitle: creating ? L10n.text("创建") : L10n.text("保存"),
                     primaryDisabled: !form.canSave || !app.preferences.windowManagementEnabled,
                     primaryAction: {
                         if let room = form.validatedRoom(in: app) { onSave(room) }
                     }, cancelTitle: L10n.text("取消"), close: close) {
            WindowRoomEditor(app: app, form: form)
                .frame(height: height - chromeHeight)
        }
        .frame(height: height)
        .background(ChatBubbleAnchorReader(box: anchor))
        .task {
            await Task.yield()
            fitDialog()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { note in
            if note.object as? NSWindow === anchor.view?.window { fitDialog() }
        }
    }

    private var chromeHeight: CGFloat {
        DSTypography.Token.dialogTitle.lineHeight + 3 * DSSpacing.lg
            + DSBorderWidth.regular + DSSizing.formInputHeight + 2 * DSSpacing.md
    }

    private func fitDialog() {
        if let available = anchor.view?.window?.contentView?.bounds.height {
            height = min(660, max(440, available - 2 * DSSpacing.xxl))
        }
    }
}

struct WindowRoomEditor: View {
    let app: AppModel
    @Bindable var form: WindowRoomCaptureForm
    var launcher = false
    var close: () -> Void = {}
    var submit: () -> Void = {}

    @State private var connectedScreens: [WindowRoomScreen] = []
    @State private var picker = FormPickerOverlayController()
    @Environment(\.colorScheme) private var scheme

    private var variant: DSFieldVariant { launcher ? .launcher : .settings }
    private var items: [WindowRoomItem] { form.room.items }
    private var screen: WindowRoomScreen? {
        let item = items.first { $0.id == form.selectedID } ?? items.first
        return WindowRoomEngine.resolveScreen(for: item?.display ?? .primary, in: connectedScreens)?.screen
    }

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            HStack(spacing: DSSpacing.lg) {
                preview
                inspector.frame(width: 300).dsGeometrySample("roomInspector")
            }
            .padding(launcher ? DSSpacing.lg : DSSpacing.none)
            if launcher {
                footer
                    .frame(height: DSLauncherSizing.footer).dsGeometrySample("roomFooter")
                    .overlay(alignment: .top) { DSColor.Border.divider.frame(height: DSBorderWidth.hairline) }
            }
        }
        .background(ChatBubbleAnchorReader(box: picker.shell).allowsHitTesting(false))
        .environment(\.formPickerOverlay, picker)
        .onAppear { connectedScreens = ToolService.connectedWindowRoomScreens() }
        .task { await form.start() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            connectedScreens = ToolService.connectedWindowRoomScreens()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if form.needsAccessibility { Task { await form.appendCapturedWindows() } }
        }
        .onDisappear { picker.dismiss(animated: false) }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            if launcher {
                HStack {
                    LauncherBackButton(action: close)
                    Spacer()
                }.background(WindowSnapDragArea(placement: .launcher))
            }
            if let screen {
                WindowLayoutPreview(screen: screen, screens: connectedScreens, items: items,
                                    selected: form.selectedID, options: app.preferences.windowTilingOptions) { id in
                    form.selectedID = id
                }
                WindowDisplayCaption(screen: screen)
            } else {
                LauncherCatalogEmpty(message: L10n.text("暂无窗口")).frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var inspector: some View {
        ScrollViewReader { proxy in
            SettingsScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    HStack(spacing: DSSpacing.sm) {
                        DSAnchoredMenu(title: L10n.text("图标"), symbols: WindowRoomIconCatalog.curatedSymbols,
                                       selection: $form.room.iconSymbol)
                        DSInput(text: $form.room.name, placeholder: L10n.text("场景名称"), variant: variant)
                    }
                    HStack {
                        DSLabel(L10n.text("窗口")).dsTextStyle(.body)
                        Spacer()
                        addButton
                    }
                    if form.needsAccessibility {
                        DSLauncherPermissionRow(title: L10n.text("需要辅助功能权限"), actionTitle: L10n.text("去授权"),
                                                prominent: true) {
                            PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                        }
                    } else if let error = form.captureError {
                        DSFeedback(message: error)
                    } else if items.isEmpty && !form.capturing {
                        DSLabel(L10n.text("暂无窗口")).dsTextStyle(.body, color: DSColor.Text.tertiary)
                            .frame(maxWidth: .infinity, minHeight: DSSizing.cellSingleHeight)
                    }
                    ForEach(items) { item in
                        DSSectionCard {
                            itemRow(item)
                            if form.selectedID == item.id {
                                placementControls(item)
                            }
                        }.id(item.id)
                    }
                    options
                }
                .padding(.vertical, DSSpacing.xs)
            }
            .onChange(of: form.selectedID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private var addButton: some View {
        DSSelect(selection: Binding<Int>(get: { -1 }, set: { choice in
            Task {
                if choice == 0 { await form.appendCapturedWindows() }
                else if let host = picker.shell.view?.window { await form.addApplication(in: host) }
            }
        }), options: [(0, L10n.text("追加当前窗口")), (1, L10n.text("添加应用"))],
        style: .add, placeholder: L10n.text("添加"))
        .disabled(form.capturing).dsActivityOverlay(form.capturing)
    }

    private func itemRow(_ item: WindowRoomItem) -> some View {
        let expanded = Binding(get: { form.selectedID == item.id }, set: { form.selectedID = $0 ? item.id : nil })
        return DSCell(title: item.applicationName, helpText: item.windowTitleHint, disclosure: expanded,
                      artwork: {
                          WindowRoomAppIcon(bundleID: item.bundleIdentifier, path: item.applicationPath)
                      }) {
            DSButton(title: L10n.text("移除条目"), style: .iconOnly, icon: "trash", formIcon: true) {
                if form.selectedID == item.id { form.selectedID = nil }
                form.room.items.removeAll { $0.id == item.id }
            }
        }
        .background(expanded.wrappedValue ? DSColor.Interaction.selected : DSColor.Border.none)
    }

    private var options: some View {
        DSSectionCard {
            DSCell(title: L10n.text("其他窗口", table: .windowManagement)) {
                DSSelect(selection: $form.room.hideOtherWindows,
                         options: [(false, L10n.text("不处理", table: .windowManagement)),
                                   (true, L10n.text("隐藏其他应用", table: .windowManagement))])
            }
            let launch = L10n.text("自动启动应用", table: .windowManagement)
            DSCell(title: launch) { DSSwitch(title: launch, isOn: $form.room.autoLaunchMissingApps) }
            let gap = L10n.text("使用首选间距", table: .windowManagement)
            DSCell(title: gap) { DSSwitch(title: gap, isOn: $form.usesGap) }
            DSCell(title: L10n.text("快捷键")) {
                LauncherCatalogRecorder(app: app, title: L10n.text("全局快捷键"), icon: .windowRoom(form.room.iconSymbol),
                                        shortcut: .init(label: form.room.hotKey?.label ?? "",
                                                        clear: { form.room.hotKey = nil }, apply: applyShortcut))
                    .frame(width: max(DSSizing.shortcutColumn, DSKeycaps.width(for: form.room.hotKey?.label ?? "") + DSSizing.shortcutAccessory))
            }
        }
    }

    private func applyShortcut(_ code: UInt32, _ modifiers: UInt32, _ label: String) -> HotKeyApplyResult {
        let result = app.shortcutCoordinator.validateWindowRoomDraftHotKey(form.room.id, code: code, modifiers: modifiers)
        if case .accepted = result {
            form.room.hotKey = WindowShortcutSpec(code: code, modifiers: modifiers, label: label)
        }
        return result
    }

    @ViewBuilder private var footer: some View {
        let creating = form.initial == nil
        let disabled = !form.canSave || !app.preferences.windowManagementEnabled
        HStack(spacing: DSSpacing.sm) {
            LauncherAppMenuTriggerPlaceholder()
            Spacer()
            Button(action: close) {
                LauncherActionLabel(title: "取消", shortcut: "Esc", tableName: "Localizable")
            }.accessibilityIdentifier("launcher-form-cancel")
            Button(action: submit) {
                LauncherActionLabel(title: creating ? "创建" : "保存", shortcut: "⌘ ↵",
                                    tableName: "Localizable", isPrimary: true)
            }.accessibilityIdentifier("launcher-form-submit").disabled(disabled)
                .opacity(disabled ? DSColor.Interaction.disabledOpacity : 1)
        }
        .buttonStyle(LauncherActionButtonStyle())
        .padding(.horizontal, GlassWindowLayout.edgeInset)
    }

    private func placementControls(_ item: WindowRoomItem) -> some View {
        let row = form.binding(for: item)
        return VStack(spacing: DSSpacing.sm) {
            if connectedScreens.count > 1 || item.display != .primary {
                DSSelect(selection: displaySelectionBinding(for: row), options: displayOptions(for: item.display),
                         style: .field, variant: variant)
            }
            WindowPlacementPicker(row: row, screens: connectedScreens, variant: variant)
        }.padding(DSSpacing.md)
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
}

private struct WindowPlacementPicker: View {
    @Binding var row: WindowRoomItem
    let screens: [WindowRoomScreen]
    let variant: DSFieldVariant
    @State private var editingCoordinates = false

    private enum Choice: Hashable {
        case relative, grid, preset(WindowTilingCommandID)
    }

    private static let quickTiles: [WindowTilingCommandID] = [
        .topLeftQuarter, .topHalf, .topRightQuarter,
        .leftHalf, .maximize, .rightHalf,
        .bottomLeftQuarter, .bottomHalf, .bottomRightQuarter
    ]
    private static let ninths = (0..<9).map { index in
        WindowRoomNormalizedRect(x: Double(index % 3) / 3, y: Double(index / 3) / 3,
                                 width: 1.0 / 3, height: 1.0 / 3)
    }

    private var choice: Choice {
        switch row.placement {
        case .preset(let command): .preset(command)
        case .relative(let rect): !editingCoordinates && Self.ninths.contains(rect) ? .grid : .relative
        }
    }

    private var options: [(Choice, String)] {
        [(.relative, L10n.text("相对比例")), (.grid, L10n.text("九宫格", table: .windowManagement))]
            + WindowRoomPlacement.availablePresets.map {
                (.preset($0), L10n.text(WindowTilingCatalog.command($0).titleKey, table: .windowManagement))
            }
    }

    private func choose(_ value: Choice) {
        editingCoordinates = value == .relative
        switch value {
        case .preset(let id): row.placement = .preset(id)
        case .grid:
            if choice != .grid { row.placement = .relative(Self.ninths[4]) }
        case .relative:
            guard case .preset = row.placement,
                  let result = WindowRoomEngine.resolvePlacement(for: row, screens: screens, gap: 0) else { return }
            row.placement = .relative(WindowRoomEngine.normalize(frame: result.frame, on: result.screen))
        }
    }

    var body: some View {
        DSSelect(selection: Binding(get: { choice }, set: choose), options: options, style: .field, variant: variant)
        Grid(horizontalSpacing: DSSpacing.xs, verticalSpacing: DSSpacing.xs) {
            ForEach(0..<3, id: \.self) { y in
                GridRow {
                    ForEach(0..<3, id: \.self) { x in
                        tile(at: 3 * y + x)
                    }
                }
            }
        }
        if choice == .relative, case .relative(let rect) = row.placement {
            HStack(spacing: DSSpacing.lg) {
                percent("W", \.width, rect)
                percent("H", \.height, rect)
            }
            HStack(spacing: DSSpacing.lg) {
                percent("X", \.x, rect)
                percent("Y", \.y, rect)
            }
        }
    }

    @ViewBuilder private func tile(at index: Int) -> some View {
        if choice == .grid {
            let rect = Self.ninths[index]
            let apply = { row.placement = .relative(rect) }
            DSButton.Tile(title: rect.percentSummary, selected: row.placement == .relative(rect), action: apply) {
                Grid(horizontalSpacing: DSBorderWidth.regular, verticalSpacing: DSBorderWidth.regular) {
                    ForEach(0..<3, id: \.self) { y in
                        GridRow {
                            ForEach(0..<3, id: \.self) { x in
                                Rectangle().fill(index == 3 * y + x ? DSColor.Icon.primary : DSColor.Border.strong)
                                    .frame(width: DSSpacing.accessoryGap, height: DSSpacing.xs)
                            }
                        }
                    }
                }
            }.dsActionProbe("room-ninth-\(index)", action: apply)
        } else {
            let command = WindowTilingCatalog.command(Self.quickTiles[index])
            let apply = { choose(.preset(command.id)) }
            DSButton.Tile(title: L10n.text(command.titleKey, table: .windowManagement),
                          selected: row.placement == .preset(command.id), action: apply) {
                Image(mingCute: command.sfSymbol, size: DSSpacing.xl)
            }.dsActionProbe("room-tile-" + command.id.rawValue, action: apply)
        }
    }

    private func percent(_ axis: String, _ key: WritableKeyPath<WindowRoomNormalizedRect, Double>,
                         _ rect: WindowRoomNormalizedRect) -> some View {
        WindowPercentInput(axis: axis, value: rect[keyPath: key], variant: variant) { percent in
            guard case .relative(var current) = row.placement else { return }
            current[keyPath: key] = percent
            // An explicit origin edit takes precedence over an oversized captured window.
            if key == \.x { current.width = min(current.width, 1 - percent) }
            if key == \.y { current.height = min(current.height, 1 - percent) }
            row.placement = .relative(current.clamped())
        }
    }
}

private struct WindowPercentInput: View {
    let axis: String
    let value: Double
    let variant: DSFieldVariant
    let change: (Double) -> Void
    @State private var draft: String?

    var body: some View {
        HStack(spacing: DSSpacing.xs) {
            DSLabel(axis).dsTextStyle(.body, color: DSColor.Text.secondary)
            DSInput(text: Binding(get: { draft ?? String(Int((value * 100).rounded())) }, set: { text in
                if text.isEmpty { draft = ""; return }
                guard let number = Int(text), (0...100).contains(number) else { return }
                draft = text
                change(Double(number) / 100)
            }), placeholder: axis, variant: variant, submit: { draft = nil },
            focusChanged: { if !$0 { draft = nil } })
            DSLabel("%").dsTextStyle(.body, color: DSColor.Text.secondary)
        }
    }
}
