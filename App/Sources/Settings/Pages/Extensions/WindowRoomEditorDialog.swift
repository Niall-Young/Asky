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
        WindowRoomEngine.resolveScreen(for: form.previewDisplay, in: connectedScreens)?.screen
    }

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            HStack(spacing: DSSpacing.lg) {
                preview
                    .overlay(alignment: .trailing) {
                        DSColor.Border.divider.frame(width: DSBorderWidth.hairline).offset(x: DSSpacing.lg / 2)
                    }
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
                HStack(spacing: DSSpacing.sm) {
                    WindowDisplayCaption(screen: screen)
                    Spacer(minLength: 0)
                    if connectedScreens.count > 1 {
                        ForEach(Array(connectedScreens.enumerated()), id: \.element.id) { index, display in
                            let current = display.id == screen.id
                            Button {
                                if !current { form.browse(display, in: connectedScreens) }
                            } label: {
                                DSLabel(String(index + 1)).dsTextStyle(.caption)
                                    .frame(width: 24, height: 24)
                                    .overlay {
                                        DSRadius.shape(DSRadius.xs).strokeBorder(
                                            current ? DSColor.Text.primary : DSColor.Border.default,
                                            lineWidth: DSBorderWidth.regular)
                                    }.contentShape(Rectangle())
                            }
                            .buttonStyle(.pressScale).help(display.localizedName)
                            .accessibilityLabel(display.localizedName)
                            .accessibilityAddTraits(current ? .isSelected : [])
                        }
                    }
                }
            } else {
                LauncherCatalogEmpty(message: L10n.text("暂无窗口")).frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var inspector: some View {
        GeometryReader { bounds in
            SettingsScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    DSIconInput(text: $form.room.name, placeholder: L10n.text("场景名称"), variant: variant,
                                picker: DSIconPicker(symbols: WindowRoomIconCatalog.curatedSymbols,
                                                     selection: $form.room.iconSymbol, language: app.preferences.language))
                    divider
                    HStack(spacing: DSSpacing.sm) {
                        if !items.isEmpty { windowSelector }
                        addButton
                    }
                    .dsGeometrySample("roomAppRow")
                    if form.needsAccessibility {
                        DSLauncherPermissionRow(title: L10n.text("需要辅助功能权限"), actionTitle: L10n.text("去授权"),
                                                prominent: true) {
                            PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: scheme)
                        }
                    } else if let error = form.captureError {
                        DSFeedback(message: error)
                    }
                    if let item = form.selectedItem {
                        placementControls(item).id(item.id)
                    }
                    Spacer(minLength: 0)
                    divider
                    options
                }
                .padding(.vertical, DSSpacing.xs)
                .frame(minHeight: bounds.size.height)
            }
        }
    }

    private var divider: some View {
        DSColor.Border.divider.frame(height: DSBorderWidth.hairline).padding(.vertical, DSSpacing.sm)
    }

    @State private var selectorHovered = false
    @State private var selectorFocused = false

    private var windowSelector: some View {
        let selected = form.selectedItem
        let counts = Dictionary(grouping: items, by: \.applicationName).mapValues(\.count)
        let choices = items.enumerated().map { index, item in
            let hint = item.windowTitleHint.flatMap { $0.isEmpty || $0 == item.applicationName ? nil : $0 }
            let title = hint.map { "\(item.applicationName) — \($0)" } ?? item.applicationName
            let name = counts[item.applicationName] == 1 ? title : "\(index + 1)  \(title)"
            return SettingsListMenu.Item(id: item.id.uuidString, title: name, artwork: {
                AnyView(WindowRoomAppIcon(bundleID: item.bundleIdentifier, path: item.applicationPath, size: 18))
            }, remove: { [weak form, connectedScreens] in
                form?.remove(item.id, in: connectedScreens)
            })
        }
        let menu = form.windowMenu
        let index = items.firstIndex { $0.id == selected?.id }
        let label = index.map { choices[$0].title } ?? L10n.text("暂无窗口")
        let open = { [weak form] in
            menu.open(choices, fullWidth: true) { [weak form] id in
                guard let id, let uuid = UUID(uuidString: id),
                      form?.room.items.contains(where: { $0.id == uuid }) == true else { return }
                form?.selectedID = uuid
            }
            if let index { menu.highlighted = choices[index].id }
        }
        return Button(action: open) {
            HStack(spacing: DSSpacing.sm) {
                if let selected {
                    WindowRoomAppIcon(bundleID: selected.bundleIdentifier, path: selected.applicationPath, size: 18)
                }
                DSLabel(label)
                    .dsTextStyle(.control, color: selected == nil ? DSColor.Text.tertiary : DSColor.Text.primary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                SelectChevron(expanded: menu.expanded, size: DSSizing.glyph, slot: DSSizing.compactIcon)
                    .foregroundStyle(DSColor.Icon.secondary)
            }
            .padding(.horizontal, DSSpacing.sm).frame(height: DSSizing.formInputHeight)
            .contentShape(Rectangle()).fieldChrome(variant, focused: selectorFocused, hovered: selectorHovered || menu.expanded)
        }
        .buttonStyle(SettingsChoiceTriggerButtonStyle(expanded: menu.expanded, input: true))
        .background {
            SettingsChoiceAnchorReader(box: menu.anchor, titles: choices.map(\.title), selectedIndex: index ?? -1,
                isMenuOpen: menu.expanded, onOpen: open, onSelect: { index in
                    if items.indices.contains(index) { form.selectedID = items[index].id }
                }, onClose: menu.dismiss, canFocus: !items.isEmpty, focusChanged: { selectorFocused = $0 })
                .allowsHitTesting(false)
        }
        .onDisappear { menu.dismiss() }
        .disabled(items.isEmpty)
        .onHover { selectorHovered = $0 && !items.isEmpty }
    }

    private var addButton: some View {
        let open = { form.openAddMenu(app: app) }
        return DSFieldButton(title: L10n.text("添加"), icon: "plus", variant: variant, showsTitle: items.isEmpty, action: open)
            .settingsListAnchor(form.addMenu, open: open)
            .disabled(form.capturing).dsActivityOverlay(form.capturing)
    }

    private func option<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: DSSpacing.sm) {
            DSFormLabel(label).dsGeometrySample("roomLabel-" + label)
            Spacer(minLength: 0)
            control().dsGeometrySample("roomControl-" + label)
        }.frame(minHeight: DSSizing.formInputHeight)
    }

    private var options: some View {
        VStack(spacing: DSSpacing.none) {
            option(L10n.text("其他窗口", table: .windowManagement)) {
                DSSelect(selection: $form.room.hideOtherWindows,
                         options: [(false, L10n.text("不处理", table: .windowManagement)),
                                   (true, L10n.text("隐藏其他应用", table: .windowManagement))])
            }
            let launch = L10n.text("自动启动应用", table: .windowManagement)
            option(launch) { DSSwitch(title: launch, isOn: $form.room.autoLaunchMissingApps) }
            let gap = L10n.text("使用首选间距", table: .windowManagement)
            option(gap) { DSSwitch(title: gap, isOn: $form.usesGap) }
        }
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
        let spacing = launcher ? DSSpacing.md : DSSpacing.lg
        return VStack(spacing: spacing) {
            WindowPlacementPicker(row: row, screens: connectedScreens, variant: variant, spacing: spacing)
        }
        .padding(.top, spacing)
    }
}

private struct WindowPlacementPicker: View {
    @Binding var row: WindowRoomItem
    let screens: [WindowRoomScreen]
    let variant: DSFieldVariant
    let spacing: CGFloat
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
        positionGrid
            .dsGeometrySample("roomPosition")
            .contextMenu {
                ForEach(options, id: \.0) { option, title in
                    Button(title) { choose(option) }
                }
            }
            .dsActionProbe("room-grid") { choose(.grid) }
            .dsActionProbe("room-relative") { choose(.relative) }
        if let rect = coordinates {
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

    @ViewBuilder private var positionGrid: some View {
        if choice == .grid {
            DSPositionGrid(selectedIndex: coordinates.flatMap { Self.ninths.firstIndex(of: $0) },
                           title: { Self.ninths[$0].percentSummary }, probe: { "room-ninth-\($0)" },
                           verticalSpacing: spacing) {
                row.placement = .relative(Self.ninths[$0])
            }
        } else {
            DSPositionGrid(selectedIndex: Self.quickTiles.firstIndex { row.placement == .preset($0) },
                           title: { L10n.text(WindowTilingCatalog.command(Self.quickTiles[$0]).titleKey, table: .windowManagement) },
                           probe: { "room-tile-" + Self.quickTiles[$0].rawValue }, verticalSpacing: spacing) {
                choose(.preset(Self.quickTiles[$0]))
            }
        }
    }

    private var coordinates: WindowRoomNormalizedRect? {
        if case .relative(let rect) = row.placement { return rect }
        guard let result = WindowRoomEngine.resolvePlacement(for: row, screens: screens, gap: 0) else { return nil }
        return WindowRoomEngine.normalize(frame: result.frame, on: result.screen)
    }

    private func percent(_ axis: String, _ key: WritableKeyPath<WindowRoomNormalizedRect, Double>,
                         _ rect: WindowRoomNormalizedRect) -> some View {
        let origin = key == \.x || key == \.y
        let minimum = Int((WindowRoomNormalizedRect.minimumExtent * 100).rounded(.up))
        let placement = row.placement
        let wasEditing = editingCoordinates
        return WindowPercentInput(axis: axis, value: rect[keyPath: key], variant: variant,
                                  limits: origin ? 0...(100 - minimum) : minimum...100) { percent in
            // A field editor can echo the newly displayed, rounded value while resigning focus.
            // Keep the exact preset and its gap behavior until the user changes the percentage.
            guard let current = coordinates,
                  (current[keyPath: key] * 100).rounded() != (percent * 100).rounded() else { return }
            editingCoordinates = true
            row.placement = .relative(adjusted(current, key: key, percent: percent))
        } scrub: { number in
            // Always start from the same rectangle so reversing a drag restores the other axis.
            guard let number, number != Int((rect[keyPath: key] * 100).rounded()) else {
                row.placement = placement
                editingCoordinates = wasEditing
                return
            }
            editingCoordinates = true
            row.placement = .relative(adjusted(rect, key: key, percent: Double(number) / 100))
        }
    }

    private func adjusted(_ rect: WindowRoomNormalizedRect,
                          key: WritableKeyPath<WindowRoomNormalizedRect, Double>, percent: Double) -> WindowRoomNormalizedRect {
        var current = rect
        current[keyPath: key] = percent
        // An explicit origin edit takes precedence over an oversized captured window.
        if key == \.x { current.width = min(current.width, 1 - percent) }
        if key == \.y { current.height = min(current.height, 1 - percent) }
        return current.clamped()
    }
}

private struct WindowPercentInput: View {
    let axis: String
    let value: Double
    let variant: DSFieldVariant
    let limits: ClosedRange<Int>
    let change: (Double) -> Void
    let scrub: (Int?) -> Void
    private let prefixWidth: CGFloat = 16
    @State private var draft: String?

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            DSFormLabel(axis)
                .frame(width: prefixWidth, alignment: .leading).dsGeometrySample("roomLabel-" + axis)
            DSInput(text: Binding(get: { draft ?? String(Int((value * 100).rounded())) }, set: { text in
                if text.isEmpty { draft = ""; return }
                guard let number = Int(text), (0...100).contains(number) else { return }
                draft = text
                change(Double(number) / 100)
            }), placeholder: axis, variant: variant, submit: { draft = nil },
            focusChanged: { if !$0 { draft = nil } })
            .dsGeometrySample("roomControl-" + axis)
            .onChange(of: value) { _, new in
                if let draft, Int(draft) != Int((new * 100).rounded()) { self.draft = nil }
            }
            DSLabel("%").dsTextStyle(.body, color: DSColor.Text.secondary)
        }
        .overlay {
            DSIntegerScrubber(value: Int((value * 100).rounded()), limits: limits, prefixWidth: prefixWidth) { number in
                draft = nil
                scrub(number)
            }
        }
    }
}
