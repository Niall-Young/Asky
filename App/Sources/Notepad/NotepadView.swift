import AppKit
import Contracts
import SwiftUI

struct NotepadView: View {
    @Bindable var model: NotepadModel
    let deleteNote: (String) -> Void
    var close: () -> Void = {}
    @State private var headerHovered: Int?
    @State private var styleHovered: Int?
    @State private var insertHovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pickerAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return model.picker == nil ? SettingsMenuMotion.quick.close : SettingsMenuMotion.quick.open
    }

    var body: some View {
        ZStack {
            if model.showingPostDeleteEmptyState {
                SearchEmptyState(title: L10n.text("暂无笔记", table: .notepad), symbol: .notepad)
                    .padding(.vertical, NotepadLayout.editorInset)
            } else {
                NotepadEditorView(
                    text: model.draftText,
                    documentNonce: model.editorDocumentNonce,
                    focusNonce: model.editorFocusNonce,
                    allowsAutoFocus: model.picker == nil,
                    formatRequest: model.pendingFormatAction,
                    images: model.images,
                    topInset: NotepadLayout.editorInset,
                    bottomInset: NotepadLayout.editorInset,
                    onReady: { [weak model] editor in
                        model?.editor = editor
                        editor.blockControls.onCopied = {
                            model?.showToast(L10n.text("复制成功"), kind: .success)
                        }
                    },
                    placeholder: L10n.text("开始书写", table: .notepad),
                    onTextChange: model.userDidEditText
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .top) { header }
        .overlay(alignment: .bottom) {
            if !model.showingPostDeleteEmptyState {
                formattingBar
                    .measureWindowChrome("format")
                    .padding(.horizontal, NotepadLayout.headerControlInset)
                    .padding(.bottom, NotepadLayout.headerControlInset)
                    .frame(maxWidth: .infinity, minHeight: NotepadLayout.headerControlSize + NotepadLayout.headerControlInset, alignment: .bottom)
                    .background(NotepadWindowDragStrip())
            }
        }
        .onChange(of: model.picker != nil) { _, presented in
            if presented {
                headerHovered = nil
                styleHovered = nil
                insertHovered = nil
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(model.picker == nil)
        .overlayPreferenceValue(NotepadPickerAnchors.self) { anchors in
            GeometryReader { geometry in
                ZStack {
                    if let picker = model.picker {
                        (picker == .notes
                            ? DSColor.Overlay.scrim
                            : Color.clear)
                            .contentShape(.rect)
                            .onTapGesture { model.closePicker() }
                            .transition(.opacity)
                        let menu = NotepadPicker(model: model, picker: picker, deleteNote: deleteNote)
                        let rect = menu.frame(in: geometry.size)
                        menu
                            .frame(width: rect.width, height: rect.height)
                            .measureWindowChrome("picker")
                            .contentShape(.rect)
                            .actionArrowCursor()
                            .id(picker)
                            .transition(NotepadPickerMorph(
                                trigger: anchors[picker].map { geometry[$0] } ?? rect,
                                menu: rect
                            ))
                    }
                }
                .animation(pickerAnimation, value: model.picker)
            }
            .allowsHitTesting(model.picker != nil)
        }
        .overlayPreferenceValue(NoteTipKey.self) { tip in
            if let tip, model.picker == nil {
                GeometryReader { proxy in
                    let rect = proxy[tip.anchor]
                    let size = proxy.size
                    Color.clear.overlay(alignment: .topLeading) {
                        TooltipBubble(text: tip.text, shortcut: tip.shortcut)
                            .fixedSize()
                            .alignmentGuide(.leading) { hint in
                                -max(8, min(rect.midX - hint.width / 2, size.width - hint.width - 8))
                            }
                            .alignmentGuide(.top) { hint in
                                let below = rect.midY < size.height / 2
                                return -(below ? rect.maxY + 8 : rect.minY - hint.height - 8)
                            }
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                if let toast = model.toast {
                    ClipboardStatusToast(message: toast.message, kind: toast.kind)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("notepad-status-toast")
                        .padding(.top, NotepadLayout.editorInset + 10)
                        .padding(.horizontal, 24)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .offset(y: -6)).combined(with: .scale(scale: 0.96, anchor: .top))
                        )
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.86),
                value: model.toast
            )
        }
        .clipShape(NotepadLayout.surface)
        .frostedWindowBackground(in: NotepadLayout.surface)
    }

    static func actionsMenuFrame(in size: CGSize, actions: [NotepadAction], pinned: Bool) -> CGRect {
        NotepadPicker.actionsFrame(in: size, actions: actions, pinned: pinned)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 0) {
            headerMenuButton
                .measureWindowChrome("menu")
                .padding(.top, NotepadLayout.headerControlInset)
                .padding(.leading, NotepadLayout.headerControlInset)
            WindowSnapDragArea(placement: nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            headerActions
                .measureWindowChrome("actions")
                .padding(.top, NotepadLayout.headerControlInset)
                .padding(.trailing, NotepadLayout.headerControlInset)
        }
        .frame(height: NotepadLayout.editorInset, alignment: .top)
        .background(NotepadWindowDragStrip())
    }

    private var headerMenuButton: some View {
        NotepadButton(symbol: "line.2.horizontal",
                      tooltip: L10n.text("笔记操作", table: .notepad) + "  ⇧⌘K",
                      identifier: "notepad-actions",
                      circular: true,
                      action: model.openActions)
            .anchorPreference(key: NotepadPickerAnchors.self, value: .bounds) { [.actions: $0] }
            .opacity(model.picker == .actions ? 0 : 1)
            .animation(pickerAnimation, value: model.picker)
    }

    private var headerActions: some View {
        HStack(spacing: 0) {
            NotepadButton(symbol: "album-2",
                          tooltip: L10n.text("搜索与切换笔记", table: .notepad) + "  ⌘P",
                          identifier: "notepad-note-list-button",
                          onHoverChanged: { updateHover(&headerHovered, index: 0, hovered: $0) },
                          action: model.toggleNoteList)
                .anchorPreference(key: NotepadPickerAnchors.self, value: .bounds) { [.notes: $0] }
            NotepadButton(symbol: "plus", tooltip: L10n.text("新建笔记") + "  ⌘N",
                          identifier: "notepad-new-note-button",
                          onHoverChanged: { updateHover(&headerHovered, index: 1, hovered: $0) },
                          action: model.prepareForNewNote)
            NotepadButton(symbol: "power", tooltip: L10n.text("关闭", table: .notepad) + "  ⌘W",
                          identifier: "notepad-close-button",
                          onHoverChanged: { updateHover(&headerHovered, index: 2, hovered: $0) },
                          action: {
                              headerHovered = nil
                              close()
                          })
        }
        .modifier(GlassToolbarCapsule(horizontalPadding: NotepadLayout.actionPadding, hoveredIndex: headerHovered, itemCount: 3))
    }

    private var formattingBar: some View {
        HStack(spacing: DSSpacing.sm) {
            HStack(spacing: 0) {
                formatButton("hashtag", .heading, L10n.text("标题", table: .notepad) + "  ⇧⌘H / ⌘1–3",
                             index: 0, hovered: $styleHovered)
                formatButton("bold", .bold, L10n.text("加粗", table: .notepad) + "  ⌘B",
                             index: 1, hovered: $styleHovered)
                formatButton("italic", .italic, L10n.text("斜体", table: .notepad) + "  ⌘I",
                             index: 2, hovered: $styleHovered)
                formatButton("strikethrough", .strikethrough, L10n.text("删除线", table: .notepad) + "  ⇧⌘X",
                             index: 3, hovered: $styleHovered)
            }
            .modifier(GlassToolbarCapsule(horizontalPadding: DSSpacing.xs, hoveredIndex: styleHovered,
                                          itemCount: 4, followsLiquidGlassSetting: true))
            HStack(spacing: 0) {
                NotepadButton(symbol: "photo", tooltip: L10n.text("插入图片", table: .notepad),
                              identifier: "notepad-insert-image", role: .format,
                              onHoverChanged: { updateHover(&insertHovered, index: 0, hovered: $0) }) {
                    model.editor?.chooseImage()
                }
                formatButton("link", .link, L10n.text("链接", table: .notepad) + "  ⌘K",
                             index: 1, hovered: $insertHovered)
                formatButton("chevron.left.forwardslash.chevron.right", .inlineCode, L10n.text("行内代码", table: .notepad) + "  ⌘E",
                             index: 2, hovered: $insertHovered)
                formatButton("text.token", .codeBlock, L10n.text("代码块", table: .notepad) + "  ⌥⌘C",
                             index: 3, hovered: $insertHovered)
            }
            .modifier(GlassToolbarCapsule(horizontalPadding: DSSpacing.xs, hoveredIndex: insertHovered,
                                          itemCount: 4, followsLiquidGlassSetting: true))
            NotepadListMenuButton(
                title: L10n.text("列表", table: .notepad),
                icon: Self.listIcon,
                items: [
                    .action(L10n.text("无序列表", table: .notepad), icon: "checklist", shortcut: "⇧⌘U") { model.requestFormat(.unorderedList) },
                    .action(L10n.text("有序列表", table: .notepad), icon: "list-ordered", shortcut: "⇧⌘O") { model.requestFormat(.orderedList) },
                    .action(L10n.text("任务列表", table: .notepad), icon: "list-check-3", shortcut: "⇧⌘L") { model.requestFormat(.taskList) }
                ]
            )
        }
        .fixedSize()
    }

    private func updateHover(_ target: inout Int?, index: Int, hovered: Bool) {
        if hovered {
            target = index
        } else if target == index {
            target = nil
        }
    }

    private static let listIcon: Image = {
        let list = MingCute.image("checklist", size: 16)
        let arrow = MingCute.image("control", size: 10)
        let image = NSImage(size: NSSize(width: 28, height: 28), flipped: false) { _ in
            list.draw(in: NSRect(x: 1, y: 6, width: 16, height: 16))
            arrow.draw(in: NSRect(x: 18, y: 9, width: 10, height: 10))
            return true
        }
        return Image(nsImage: image)
    }()

    private func formatButton(_ symbol: String, _ action: NotepadMarkdownAction, _ tooltip: String,
                              index: Int, hovered: Binding<Int?>) -> some View {
        NotepadButton(symbol: symbol, tooltip: tooltip, identifier: "notepad-format-\(action.rawValue)",
                      role: .format, onHoverChanged: { inside in
            if inside {
                hovered.wrappedValue = index
            } else if hovered.wrappedValue == index {
                hovered.wrappedValue = nil
            }
        }) {
            model.requestFormat(action)
        }
    }
}

private struct NoteTip {
    let anchor: Anchor<CGRect>
    let text: String
    let shortcut: String?
}

private struct NoteTipKey: PreferenceKey {
    static var defaultValue: NoteTip? { nil }
    static func reduce(value: inout NoteTip?, nextValue: () -> NoteTip?) {
        value = nextValue() ?? value
    }
}

private struct NotepadListMenuButton: View {
    let title: String
    let icon: Image
    let items: [SettingsMoreMenuItem]
    @State private var hovered = false
    @State private var showTip = false

    var body: some View {
        SettingsMoreMenu(
            items: items,
            triggerIcon: icon,
            triggerIdentifier: "notepad-format-list-menu",
            aboveTriggerGap: DSSpacing.sm,
            followsLiquidGlassSetting: true
        )
        .measureWindowChrome("notepad-format-list-menu")
        .environment(\.settingsMoreMenuMotion, .quick)
        .onHover { inside in
            hovered = inside
            if !inside { showTip = false }
        }
        .task(id: hovered) {
            guard hovered else { return }
            try? await Task.sleep(for: .milliseconds(280))
            if !Task.isCancelled { showTip = true }
        }
        .anchorPreference(key: NoteTipKey.self, value: .bounds) { anchor in
            guard hovered && showTip else { return nil }
            return NoteTip(anchor: anchor, text: title, shortcut: nil)
        }
        .accessibilityLabel(title)
    }
}

/// Match the AI toolbar's native image cell while keeping each Notes action
/// independently anchored for its shortcut tooltip and the note picker.
private struct NotepadHeaderAction: NSViewRepresentable {
    let symbol: String
    let action: () -> Void

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func activate(_ sender: NSButton) { action() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(action) }

    func makeNSView(context: Context) -> GlassPointerButton {
        FrostedWindowChrome.makeAction(target: context.coordinator, action: #selector(Coordinator.activate(_:)),
                                      width: NotepadLayout.headerControlSize)
    }

    func updateNSView(_ button: GlassPointerButton, context: Context) {
        context.coordinator.action = action
        button.image = MingCute.image(symbol, size: FrostedWindowChrome.iconSize)
    }
}

private struct NotepadButton: View {
    enum Role { case standard, format }

    let symbol: String
    let tooltip: String
    let identifier: String
    var role: Role = .standard
    var circular = false
    var onHoverChanged: (Bool) -> Void = { _ in }
    let action: () -> Void
    @State private var hovered = false
    @State private var showTip = false

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var menuIcon: some View {
        WindowHeaderMenuIcon(symbol: symbol, measurement: "icon-" + identifier)
    }

    var body: some View {
        Group {
            if circular {
                Button(action: action) {
                    if #available(macOS 26, *), SurfaceCompatibility.usesNativeGlassControl(
                        reduceTransparency: reduceTransparency, contrast: contrast
                    ) {
                        GlassEffectContainer {
                            menuIcon.interactiveGlassSurface(in: FrostedWindowChrome.menuShape)
                        }
                    } else {
                        menuIcon.interactiveGlassSurface(in: Circle())
                    }
                }
                .buttonStyle(.pressScale)
            } else if role == .standard {
                NotepadHeaderAction(symbol: symbol, action: action)
                    .frame(width: NotepadLayout.headerControlSize, height: NotepadLayout.headerControlSize)
            } else {
                Button(action: action) {
                    Image(mingCute: symbol, size: 16)
                        .foregroundStyle(DSColor.Icon.primary)
                        .frame(width: DSAISizing.tool, height: NotepadLayout.headerControlSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressScale)
            }
        }
        .onHover { inside in
            hovered = inside
            onHoverChanged(inside)
            if !inside { showTip = false }
        }
        .task(id: hovered) {
            guard hovered else { return }
            try? await Task.sleep(for: .milliseconds(280))
            if !Task.isCancelled { showTip = true }
        }
        .anchorPreference(key: NoteTipKey.self, value: .bounds) { anchor in
            guard hovered && showTip else { return nil }
            let parts = tooltip.components(separatedBy: "  ")
            return NoteTip(anchor: anchor, text: parts[0], shortcut: parts.count > 1 ? parts[1] : nil)
        }
        .accessibilityLabel(tooltip)
        .accessibilityIdentifier(identifier)
        .measureWindowChrome(identifier)
    }
}

private struct NotepadPickerAnchors: PreferenceKey {
    typealias Value = [NotepadModel.Picker: Anchor<CGRect>]
    static let defaultValue: Value = [:]

    static func reduce(value: inout Value, nextValue: () -> Value) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Resize the glass itself while keeping search and list content at its final layout.
private struct NotepadPickerMorph: Transition {
    let trigger: CGRect
    let menu: CGRect

    func body(content: Content, phase: TransitionPhase) -> some View {
        let rect = phase.isIdentity ? menu : trigger
        let surface = RoundedRectangle(cornerRadius: phase.isIdentity ? AgentMenuLayout.cornerRadius : trigger.height / 2, style: .continuous)
        // AppKit pixel-aligns the field editor when it gains focus. Scaling it during
        // that first layout can leave the caret clipped even after the menu settles.
        content
            .frame(width: rect.width, height: rect.height)
            .clipShape(surface)
            .nativeGlassBackground(in: surface, followsLiquidGlassSetting: true)
            .legacyFloatingShadow(followsLiquidGlassSetting: true)
            .opacity(phase.isIdentity ? 1 : 0)
            .position(x: rect.midX, y: rect.midY)
    }
}

private struct NotepadPicker: View {
    @Bindable var model: NotepadModel
    let picker: NotepadModel.Picker
    let deleteNote: (String) -> Void

    private let notes: [NoteItem]
    private let actions: [NotepadAction]

    init(model: NotepadModel, picker: NotepadModel.Picker, deleteNote: @escaping (String) -> Void) {
        self.model = model
        self.picker = picker
        self.deleteNote = deleteNote
        notes = picker == .notes ? model.filteredNotes : []
        actions = picker == .actions ? model.filteredActions : []
    }

    static func actionsFrame(in size: CGSize, actions: [NotepadAction], pinned: Bool) -> CGRect {
        let inset = NotepadLayout.headerControlInset
        let available = max(0, size.height - inset * 2)
        // Measure the unfiltered set so typing never moves the search field or keycaps.
        let entries = NotepadAction.allCases.enumerated().map { index, action in
            let title = action.title(pinned: pinned)
            return SettingsMoreMenuEntry(id: index, kind: .action(title: title, disabled: false, handler: {}),
                                         icon: action.icon, shortcut: action.shortcut)
        }
        let naturalWidth = SettingsMoreMenuPlacement.contentSize(entries: entries).width
        let width = max(0, min(naturalWidth, SettingsChoiceLayout.maxMenuWidth, size.width - inset * 2))
        let rows = CGFloat(actions.count) * AgentMenuLayout.rowHeight
        let divider = actions.dropFirst().contains(.find) ? SettingsMoreMenuLayout.dividerRowHeight : 0
        let content = actions.isEmpty ? NotepadListRow.height : rows + divider
        let filteredHeight = SettingsChoiceLayout.searchHeaderTotalHeight + content + 2 * AgentMenuLayout.padding
        return CGRect(x: inset, y: inset, width: width, height: min(available, filteredHeight))
    }

    func frame(in size: CGSize) -> CGRect {
        if picker == .actions {
            return Self.actionsFrame(in: size, actions: actions, pinned: model.selectedNote?.isPinned == true)
        }
        let available = max(0, size.height - 2 * NotepadLayout.readingInset)
        let width = max(0, min(320, size.width - 2 * SettingsChoiceLayout.edgeMargin))
        let fullHeight = height(for: model.noteCount)
        let filteredHeight = height(for: notes.count)
        return CGRect(x: (size.width - width) / 2, y: (size.height - min(available, fullHeight)) / 2,
                      width: width, height: min(available, filteredHeight))
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsChoiceSearchHeader(query: $model.searchQuery,
                placeholder: picker == .notes ? L10n.text("搜索笔记", table: .notepad)
                    : L10n.text("搜索操作", table: .notepad)) { model.picker == picker }
                .id(model.searchFocusNonce)
                .accessibilityIdentifier(picker == .notes ? "notepad-search-field" : "notepad-action-search")

            if actions.isEmpty && notes.isEmpty {
                emptyResults
            } else {
                MenuScrollReader { proxy in
                    SearchResultsScrollView {
                        if picker == .notes { noteList(notes) } else { commands(actions) }
                    }
                    .onChange(of: model.listScrollRevision, initial: true) { _, _ in
                        let index = model.listSelectionIndex
                        if picker == .notes, notes.indices.contains(index) {
                            proxy.scrollTo(notes[index].id, first: notes.first?.id, last: notes.last?.id)
                        } else if picker == .actions, actions.indices.contains(index) {
                            proxy.scrollTo(index, first: actions.firstIndex(where: model.canPerform),
                                           last: actions.lastIndex(where: model.canPerform))
                        }
                    }
                    .id(model.searchQuery)
                }
            }
        }
    }

    // Only shrink the bottom edge while filtering, keeping the search field under the pointer.
    private func height(for count: Int) -> CGFloat {
        let header = SettingsChoiceLayout.searchHeaderTotalHeight
        let rows = CGFloat(min(6, max(1, count)))
        return header + rows * NotepadListRow.height + 2 * NotepadListRow.inset
    }

    private var emptyResults: some View {
        VStack(spacing: DSSpacing.sm) {
            if picker == .actions {
                DSLabel(L10n.text("没有匹配的操作", table: .notepad)).dsTextStyle(.body, color: DSColor.Text.secondary)
            } else if model.notes.isEmpty {
                DSLabel(L10n.text("暂无笔记", table: .notepad)).dsTextStyle(.body, color: DSColor.Text.secondary)
                DSButton(title: L10n.text("新建笔记"), action: model.prepareForNewNote)
                    .accessibilityIdentifier("notepad-list-create-button")
            } else {
                DSLabel(L10n.text("没有匹配的笔记", table: .notepad)).dsTextStyle(.body, color: DSColor.Text.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noteList(_ notes: [NoteItem]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                NotepadListRow(note: note, active: note.id == model.selectedNoteID,
                               selected: index == model.listSelectionIndex,
                               onSelect: { model.selectNote(id: note.id) },
                               onPin: { model.togglePin(id: note.id) }, onDelete: { deleteNote(note.id) })
                    .background(MoreActionPointer(index: index, selection: $model.listSelectionIndex))
                    .menuScrollTarget(note.id)
            }
        }
        .padding(NotepadListRow.inset)
    }

    private func commands(_ actions: [NotepadAction]) -> some View {
        ActionMenuRows(spacing: 0) {
            ForEach(Array(actions.enumerated()), id: \.element) { index, action in
                if action == .find && index > 0 {
                    SettingsChoiceMenuDivider()
                        .padding(.horizontal, SettingsChoiceLayout.dividerInset - AgentMenuLayout.padding)
                        .frame(height: SettingsMoreMenuLayout.dividerRowHeight)
                }
                let enabled = model.canPerform(action)
                ActionMenuButton(title: action.title(pinned: model.selectedNote?.isPinned == true),
                                 icon: .glyph(action.icon), disabled: !enabled,
                                 highlighted: model.listSelectionIndex == index, tracksHover: false,
                                 shortcut: action.shortcut, minimumGap: 0) { model.perform(action) }
                .background {
                    if enabled { MoreActionPointer(index: index, selection: $model.listSelectionIndex) }
                }
                .menuScrollTarget(index)
            }
        }
    }
}

/// Give each row action its own hit target inside the scrolling picker.
private struct NotepadRowButton: NSViewRepresentable {
    let symbol: String
    let tooltip: String
    let identifier: String
    let tint: Color
    let hovered: Bool
    let action: () -> Void

    final class Control: NSButton {
        var invoke: (() -> Void)?
        private var trackingClick = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var acceptsFirstResponder: Bool { false }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow !== window {
                trackingClick = false
                ButtonPressFeedback.applyLayerScale(to: self, pressed: false, animated: false)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            trackingClick = true
            ButtonPressFeedback.applyLayerScale(to: self, pressed: true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard trackingClick else { return }
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            ButtonPressFeedback.applyLayerScale(to: self, pressed: inside)
        }

        override func mouseUp(with event: NSEvent) {
            let inside = trackingClick && bounds.contains(convert(event.locationInWindow, from: nil))
            trackingClick = false
            ButtonPressFeedback.applyLayerScale(to: self, pressed: false)
            guard inside else { return }
            runAction()
        }

        @objc func runAction() { invoke?() }
    }

    func makeNSView(context: Context) -> Control {
        let button = Control()
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = button
        button.action = #selector(Control.runAction)
        button.wantsLayer = true
        button.layer?.cornerCurve = .continuous
        button.layer?.cornerRadius = DSRadius.sm
        (button.cell as? NSButtonCell)?.highlightsBy = []
        return button
    }

    func updateNSView(_ button: Control, context: Context) {
        button.invoke = action
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityLabel(tooltip)
        button.toolTip = tooltip
        button.image = MingCute.image(symbol, size: DSSizing.glyph)
        button.contentTintColor = NSColor(tint)
        button.layer?.backgroundColor = hovered ? DSColor.Interaction.hover.resolve(in: context.environment).cgColor : nil
    }
}

private struct NotepadListRow: View {
    static let inset = AgentMenuLayout.padding
    static let height: CGFloat = 64
    private static let textInset = DSSpacing.md
    private static let buttonSize = DSSizing.iconButtonSize
    private static let buttonSpacing = DSSpacing.sm
    let note: NoteItem
    let active: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onPin: () -> Void
    let onDelete: () -> Void

    @State private var hoveringPin = false
    @State private var hoveringDelete = false

    private var title: String {
        // A bare hash is still text until a space turns it into a heading.
        let firstLine = note.content.prefix(7).prefix { !$0.isNewline }
        if (1...6).contains(firstLine.count), firstLine.allSatisfy({ $0 == "#" }) {
            return String(firstLine)
        }
        return NotepadMarkdown.title(of: note)
    }

    private var status: String {
        if active { return L10n.text("当前笔记", table: .notepad) }
        let date = note.lastOpenedAt ?? note.updatedAt
        let time = abs(date.timeIntervalSinceNow) < 60
            ? L10n.text("刚刚")
            : date.formatted(.relative(presentation: .numeric, unitsStyle: .wide))
        if note.lastOpenedAt == nil { return L10n.format("%@编辑", table: .notepad, time) }
        return L10n.format("%@打开", table: .notepad, time)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: DSSpacing.cellTextGap) {
                    DSLabel(title).dsTextStyle(.cellTitle)
                    HStack(spacing: DSSpacing.accessoryGap) {
                        if active {
                            Circle().fill(DSColor.Icon.accent).frame(width: 5, height: 5)
                        }
                        DSLabel(status).dsTextStyle(.cellSubtitle, color: active ? DSColor.Text.secondary : DSColor.Text.tertiary)
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, Self.textInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.height)
                .contentShape(.rect)
            }
            .buttonStyle(.pressless)
            if selected || note.isPinned {
                NotepadRowButton(symbol: note.isPinned ? "pin.fill" : "pin",
                              tooltip: note.isPinned ? L10n.text("取消置顶") : L10n.text("置顶笔记", table: .notepad),
                              identifier: "notepad-list-pin-\(note.id)",
                              tint: note.isPinned || hoveringPin ? DSColor.Icon.primary : DSColor.Icon.secondary,
                              hovered: hoveringPin,
                              action: onPin)
                    .frame(width: Self.buttonSize, height: Self.buttonSize)
                    .onHover { hoveringPin = $0 }
                    // Keep the pin under the pointer when hovering reveals Delete.
                    .padding(.trailing, Self.buttonSpacing + (selected ? 0 : Self.buttonSize))
            }
            if selected {
                NotepadRowButton(symbol: "trash", tooltip: L10n.text("删除笔记", table: .notepad),
                              identifier: "notepad-list-delete-\(note.id)",
                              tint: hoveringDelete ? DSColor.Icon.primary : DSColor.Icon.secondary,
                              hovered: hoveringDelete,
                              action: onDelete)
                    .frame(width: Self.buttonSize, height: Self.buttonSize)
                    .onHover { hoveringDelete = $0 }
            }
        }
        .padding(.trailing, 8)
        .contentShape(.rect)
        .background {
            if selected {
                DSRadius.shape(AgentMenuLayout.rowCornerRadius).fill(DSColor.Interaction.selected)
            }
        }
    }
}

/// Full-chrome window drag backdrop placed behind header/footer controls so grabbing any
/// empty header margin, top inset, or bottom toolbar margin reliably drags the Notepad panel.
struct NotepadWindowDragStrip: NSViewRepresentable {
    final class DragStripView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragStripView { DragStripView() }
    func updateNSView(_ nsView: DragStripView, context: Context) {}
}
