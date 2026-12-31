import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService

struct WindowRoomEditorDialog: View {
    let app: AppModel
    let form: WindowRoomCaptureForm
    let onSave: (WindowRoom) -> Void
    let close: () -> Void
    @State private var anchor = ChatBubbleAnchorBox()
    @State private var height: CGFloat = 660

    var body: some View {
        WindowRoomEditor(app: app, form: form, launcher: false, close: close) {
            if let room = form.validatedRoom(in: app) { onSave(room) }
        }
        .frame(width: 752, height: height)
        .modifier(SettingsDialogBackground())
        .background(ChatBubbleAnchorReader(box: anchor))
        .task {
            // Hosting views can start the task before AppKit attaches the card.
            await Task.yield()
            fitDialog()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { note in
            if note.object as? NSWindow === anchor.view?.window { fitDialog() }
        }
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
    let launcher: Bool
    let close: () -> Void
    let submit: () -> Void

    private struct PercentField: Hashable {
        let itemID: UUID
        let axis: String
    }

    @FocusState private var focusedPercent: PercentField?
    @FocusState private var focus: String?
    @State private var hoveredID: UUID?
    @State private var chosenAnchor: [UUID: Int] = [:]
    @State private var connectedScreens: [WindowRoomScreen] = []
    @State private var picker = FormPickerOverlayController()
    @State private var iconAnchor = ChatBubbleAnchorBox()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dsGlassOverride) private var glassOverride

    private var inset: CGFloat { launcher ? DSSpacing.lg : DSSpacing.xxl }
    private var items: [WindowRoomItem] { form.room.items }
    private var selected: UUID? { hoveredID ?? form.selectedID }
    private var screen: WindowRoomScreen? {
        let item = items.first { $0.id == selected } ?? items.first
        return WindowRoomEngine.resolveScreen(for: item?.display ?? .primary, in: connectedScreens)?.screen
    }

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            HStack(spacing: DSSpacing.none) {
                preview
                inspector.frame(width: 300).dsGeometrySample("roomInspector")
                    .overlay(alignment: .leading) { DSColor.Border.divider.frame(width: DSBorderWidth.hairline) }
            }
            footer
                .frame(height: DSLauncherSizing.footer).dsGeometrySample("roomFooter")
                .overlay(alignment: .top) { DSColor.Border.divider.frame(height: DSBorderWidth.hairline) }
        }
        .background(ChatBubbleAnchorReader(box: picker.shell).allowsHitTesting(false))
        .environment(\.formPickerOverlay, picker)
        .environment(\.launcherFormLayout, .columns)
        .onAppear {
            connectedScreens = ToolService.connectedWindowRoomScreens()
            focus = "name"
        }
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
            HStack(spacing: DSSpacing.sm) {
                if launcher { LauncherBackButton(action: close) }
                LauncherFunctionIcon(kind: .windowRoom(form.room.iconSymbol))
                let title = form.initial == nil ? L10n.text("新建窗口场景") : L10n.text("编辑窗口场景")
                DSLabel(form.room.name.isEmpty ? title : form.room.name).dsTextStyle(.cellTitle)
                    .fileNameLineLimit(1)
                Spacer(minLength: DSSpacing.none)
            }
            .background { if launcher { WindowSnapDragArea(placement: .launcher) } }
            if let screen {
                WindowLayoutPreview(screen: screen, screens: connectedScreens, items: items,
                                    selected: selected, options: app.preferences.windowTilingOptions) { id in
                    form.selectedID = id
                }
                WindowDisplayCaption(screen: screen)
            } else {
                LauncherCatalogEmpty(message: L10n.text("暂无窗口")).frame(maxHeight: .infinity)
            }
        }
        .padding(inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: DSSpacing.none) {
            LauncherEditorField(title: L10n.text("名称"), prompt: L10n.text("场景名称"),
                                text: $form.room.name, focus: $focus, index: "name",
                                trailingAction: AnyView(iconButton))
                .padding(.horizontal, inset).padding(.vertical, launcher ? DSSpacing.md : DSSpacing.xl)
            DSColor.Border.divider.frame(height: DSBorderWidth.hairline)
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                DSLabel(L10n.text("窗口")).dsTextStyle(.caption, color: DSColor.Text.tertiary)
                addButton
            }.padding(.horizontal, inset).padding(.top, launcher ? DSSpacing.sm : DSSpacing.md)
            windows
            DSColor.Border.divider.frame(height: DSBorderWidth.hairline)
            options.padding(.horizontal, inset).padding(.vertical, launcher ? DSSpacing.sm : DSSpacing.md)
        }
    }

    private var iconButton: some View {
        Button {
            guard let view = iconAnchor.view else { return }
            let controller = picker
            controller.togglePicker(id: "room-icon", anchor: view, scheme: scheme, glassOverride: glassOverride,
                                preferredSize: CGSize(width: 246, height: 94),
                                content: DSLauncherIconPicker(symbols: WindowRoomIconCatalog.curatedSymbols,
                                                              selected: form.room.iconSymbol) { [weak controller, form] choice in
                form.room.iconSymbol = choice
                controller?.dismiss()
            })
        } label: {
            LauncherEditorAccessoryLabel {
                HStack(spacing: DSSpacing.sm) {
                    Image(mingCute: MingCute.resolvedSymbol(form.room.iconSymbol, fallback: WindowRoom.defaultIconSymbol),
                          size: DSSizing.compactIcon)
                    SelectChevron(expanded: picker.isOpen("room-icon"), size: DSSizing.glyph, slot: DSSizing.compactIcon)
                }.foregroundStyle(DSColor.Icon.secondary)
            }
        }
        .buttonStyle(.pressScale).dsControlFocus()
        .background(ChatBubbleAnchorReader(box: iconAnchor))
        .accessibilityLabel(L10n.text("图标"))
    }

    private var addButton: some View {
        SettingsChoice(selection: Binding<Int>(get: { -1 }, set: { choice in
            Task {
                if choice == 0 { await form.appendCapturedWindows() }
                else if let host = picker.shell.view?.window { await form.addApplication(in: host) }
            }
        }), options: [(0, L10n.text("追加当前窗口")), (1, L10n.text("添加应用"))],
        triggerSize: .compact, fullWidth: true, customTrigger: { expanded, focused in
            AnyView(HStack(spacing: DSSpacing.xs) {
                Image(mingCute: "plus", size: DSSizing.glyph)
                DSLabel(L10n.text("添加")).dsTextStyle(.button)
            }
            .frame(maxWidth: .infinity).frame(height: DSSizing.buttonHeight)
            .background(expanded ? DSColor.Interaction.actionHover : DSColor.Surface.action,
                        in: DSRadius.shape(DSRadius.sm))
            .overlay {
                if focused {
                    DSRadius.shape(DSRadius.sm).strokeBorder(DSColor.Border.focus, lineWidth: DSBorderWidth.focus)
                }
            }.dsActivityOverlay(form.capturing))
        }).disabled(form.capturing)
    }

    private var windows: some View {
        ScrollViewReader { proxy in
            SettingsScrollView {
                VStack(spacing: DSSpacing.xs) {
                    if form.needsAccessibility {
                        DSLauncherPermissionRow(title: L10n.text("需要辅助功能权限"), actionTitle: L10n.text("去授权"),
                                                prominent: true) {
                            PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                        }
                    } else if let error = form.captureError {
                        DSLabel(error).dsTextStyle(.caption, color: DSColor.Text.warning)
                    } else if items.isEmpty && !form.capturing {
                        DSLabel(L10n.text("暂无窗口")).dsTextStyle(.body, color: DSColor.Text.tertiary)
                            .padding(.top, DSSpacing.md)
                    }
                    ForEach(items) { item in
                        VStack(spacing: DSSpacing.xs) {
                            itemRow(item)
                            if form.selectedID == item.id { placementControls(item) }
                        }.id(item.id)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, inset).padding(.vertical, DSSpacing.sm)
            }
            .onChange(of: form.selectedID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private func itemRow(_ item: WindowRoomItem) -> some View {
        HStack(spacing: DSSpacing.sm) {
            Button { form.selectedID = form.selectedID == item.id ? nil : item.id } label: {
                HStack(spacing: DSSpacing.sm) {
                    WindowRoomAppIcon(bundleID: item.bundleIdentifier, path: item.applicationPath, size: 22)
                    VStack(alignment: .leading, spacing: DSSpacing.none) {
                        DSLabel(item.applicationName).dsTextStyle(.body).fileNameLineLimit(1)
                        if let hint = item.windowTitleHint, !hint.isEmpty, hint != item.applicationName {
                            DSLabel(hint).dsTextStyle(.caption, color: DSColor.Text.tertiary).fileNameLineLimit(1)
                        }
                    }
                    Spacer(minLength: DSSpacing.none)
                    SelectChevron(expanded: form.selectedID == item.id, size: DSSizing.glyph, slot: DSSizing.compactIcon)
                }.contentShape(Rectangle())
            }.buttonStyle(.pressless).dsControlFocus()
            DSButton(title: L10n.text("移除条目"), style: .iconOnly, icon: "trash") {
                if form.selectedID == item.id { form.selectedID = nil }
                if hoveredID == item.id { hoveredID = nil }
                chosenAnchor[item.id] = nil
                form.room.items.removeAll { $0.id == item.id }
            }
        }
        .padding(.horizontal, DSSpacing.sm).frame(height: DSSizing.cellSingleHeight)
        .background(selected == item.id ? DSColor.Interaction.selected : DSColor.Border.none, in: DSRadius.shape(DSRadius.md))
        .onHover { inside in
            if inside { hoveredID = item.id }
            else if hoveredID == item.id { hoveredID = nil }
        }
    }

    private var options: some View {
        VStack(spacing: launcher ? DSSpacing.xs : DSSpacing.sm) {
            HStack {
                DSLabel(L10n.text("其他窗口", table: .windowManagement)).dsTextStyle(.caption, color: DSColor.Text.secondary)
                Spacer(minLength: DSSpacing.xs)
                DSSelect(selection: $form.room.hideOtherWindows,
                         options: [(false, L10n.text("不处理", table: .windowManagement)),
                                   (true, L10n.text("隐藏其他应用", table: .windowManagement))])
            }
            option(L10n.text("自动启动应用", table: .windowManagement), $form.room.autoLaunchMissingApps)
            option(L10n.text("使用首选间距", table: .windowManagement), $form.usesGap)
            HStack {
                DSLabel(L10n.text("快捷键")).dsTextStyle(.caption, color: DSColor.Text.secondary).lineLimit(1)
                Spacer(minLength: DSSpacing.none)
                LauncherCatalogRecorder(app: app, title: L10n.text("全局快捷键"), icon: .windowRoom(form.room.iconSymbol),
                                        shortcut: .init(label: form.room.hotKey?.label ?? "",
                                                        clear: { form.room.hotKey = nil }, apply: applyShortcut))
                    .frame(width: max(DSSizing.shortcutColumn, DSKeycaps.width(for: form.room.hotKey?.label ?? "") + DSSizing.shortcutAccessory))
            }
        }
    }

    private func option(_ title: String, _ binding: Binding<Bool>) -> some View {
        HStack {
            DSLabel(title).dsTextStyle(.caption, color: DSColor.Text.secondary).lineLimit(1).help(title)
            Spacer(minLength: DSSpacing.xs)
            DSSwitch(title: title, isOn: binding)
        }.frame(height: DSSizing.buttonHeight)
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
        if launcher {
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
        } else {
            HStack(spacing: DSSpacing.sm) {
                DSButton(title: L10n.text("取消"), style: .dialogCancel, action: close)
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("settings-dialog-close")
                DSKeycaps(shortcut: "Esc")
                Spacer()
                DSButton(title: creating ? L10n.text("创建") : L10n.text("保存"), style: .dialogSubmit, action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("settings-dialog-submit").disabled(disabled)
            }.padding(.horizontal, DSSpacing.md)
        }
    }

    private func normalized(_ item: WindowRoomItem) -> WindowRoomNormalizedRect {
        if case .relative(let rect) = item.placement { return rect.clamped() }
        guard let result = WindowRoomEngine.resolvePlacement(for: item, screens: connectedScreens, gap: 0) else {
            return .leftHalf
        }
        return WindowRoomEngine.normalize(frame: result.frame, on: result.screen)
    }

    private func placementControls(_ item: WindowRoomItem) -> some View {
        let row = $form.room.items.dsRow(item)
        let rect = normalized(item)
        return VStack(spacing: DSSpacing.sm) {
            DSSelect(selection: displaySelectionBinding(for: row), options: displayOptions(for: item.display), style: .field)
            DSSelect(selection: placementSelectionBinding(for: row), options: placementOptions, style: .field)
            HStack {
                percentField(itemID: item.id, label: "W", value: rect.width) { next in
                    updateRelativeRect(row) { $0.width = next }
                }
                Spacer()
                percentField(itemID: item.id, label: "H", value: rect.height) { next in
                    updateRelativeRect(row) { $0.height = next }
                }
            }
            HStack {
                percentField(itemID: item.id, label: "X", value: rect.x) { next in
                    updateRelativeRect(row) { $0.x = next }
                }
                Spacer()
                percentField(itemID: item.id, label: "Y", value: rect.y) { next in
                    updateRelativeRect(row) { $0.y = next }
                }
            }
            option(L10n.text("窗口间距", table: .windowManagement), row.usesPreferredGap)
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
                            .frame(maxWidth: .infinity).frame(height: DSSizing.formInputHeight)
                            .background(active ? DSColor.Interaction.selected : DSColor.Border.none,
                                        in: DSRadius.shape(DSRadius.sm))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressScale).dsControlFocus()
                    .accessibilityLabel(target.percentSummary).accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }.padding(.bottom, DSSpacing.sm)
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

}
