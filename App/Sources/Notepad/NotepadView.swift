import AppKit
import Contracts
import SwiftUI
import Theme

struct NotepadView: View {
    @Bindable var model: NotepadModel
    let close: () -> Void
    let deleteNote: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let surface = RoundedRectangle(cornerRadius: NotepadWindowController.cornerRadius, style: .circular)
        VStack(spacing: 0) {
            header
            if model.showingPostDeleteEmptyState {
                postDeleteEmptyState
            } else {
                NotepadEditorView(
                    text: model.draftText,
                    documentNonce: model.editorDocumentNonce,
                    focusNonce: model.editorFocusNonce,
                    allowsAutoFocus: model.picker == nil,
                    formatRequest: model.pendingFormatAction,
                    onReady: { model.editor = $0 },
                    placeholder: L10n.text("开始书写", table: .notepad),
                    onTextChange: model.userDidEditText
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                formattingBar
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(model.picker == nil)
        .overlay {
            if let picker = model.picker {
                NotepadPicker(model: model, picker: picker, deleteNote: deleteNote)
            }
        }
        .overlayPreferenceValue(NoteTipKey.self) { tip in
            if let tip {
                GeometryReader { proxy in
                    let rect = proxy[tip.anchor]
                    let x = min(max(92, rect.midX), proxy.size.width - 92)
                    let y = rect.midY < proxy.size.height / 2 ? rect.maxY + 24 : rect.minY - 24
                    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                    TooltipBubble(text: tip.text, shortcut: tip.shortcut)
                        .background(SolidWindowPalette.settingsWindowBackground(scheme), in: shape)
                        .overlay(shape.strokeBorder(ThemeColor.kBorder, lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                        .frame(width: 172)
                        .position(x: x, y: y)
                }
                .allowsHitTesting(false)
            }
        }
        .background(SolidWindowPalette.windowBackground(scheme).opacity(0.72), in: surface)
        .windowSurfaceBackground(in: surface)
    }

    private var header: some View {
        HStack(spacing: 0) {
            LauncherFunctionIcon(kind: .notepad)
                .environment(\.launcherCommandIconScale, 0.9)
                .frame(width: 18, height: 18)
                .padding(.leading, 20)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .allowsHitTesting(false)
                .background(WindowSnapDragArea(placement: nil))
                .help(L10n.format("%d 字", table: .notepad, model.characterCount))

            headerActions
                .padding(.trailing, 8)
        }
        .overlay {
            Text(model.activeNoteTitle)
                .font(.system(size: 13))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .lineLimit(1)
                // Mirror the action capsule and its margins to keep the title centered.
                .padding(.horizontal, 136)
                .allowsHitTesting(false)
        }
        .padding(.top, 8)
    }

    private var headerActions: some View {
        HStack(spacing: 0) {
            NotepadButton(symbol: "command", tooltip: L10n.text("笔记操作", table: .notepad) + "  ⇧⌘K",
                          identifier: "notepad-actions", action: model.openActions)
            NotepadButton(symbol: "square.stack.3d.up",
                          tooltip: L10n.text("搜索与切换笔记", table: .notepad) + "  ⌘P",
                          identifier: "notepad-note-list-button", action: model.toggleNoteList)
            NotepadButton(symbol: "plus", tooltip: L10n.text("新建笔记") + "  ⌘N",
                          identifier: "notepad-new-note-button", action: model.prepareForNewNote)
            NotepadButton(symbol: "xmark", tooltip: L10n.text("关闭", table: .notepad) + "  ⌘W",
                          identifier: "notepad-close-button", action: close)
        }
        .modifier(NotepadCapsule(inset: 4))
    }

    private var formattingBar: some View {
        HStack(spacing: 0) {
            formatButton("hashtag", .heading, L10n.text("标题", table: .notepad) + "  ⌘⇧H / ⌘1–3")
            formatButton("bold", .bold, L10n.text("加粗", table: .notepad) + "  ⌘B")
            formatButton("italic", .italic, L10n.text("斜体", table: .notepad) + "  ⌘I")
            formatButton("strikethrough", .strikethrough, L10n.text("删除线", table: .notepad) + "  ⌘⇧X")
            separator
            formatButton("link", .link, L10n.text("链接", table: .notepad) + "  ⌘K")
            formatButton("chevron.left.forwardslash.chevron.right", .inlineCode, L10n.text("行内代码", table: .notepad) + "  ⌘E")
            formatButton("text.token", .codeBlock, L10n.text("代码块", table: .notepad) + "  ⌘⌥C")
            separator
            formatButton("checklist", .unorderedList, L10n.text("无序列表", table: .notepad) + "  ⌘⇧U")
            formatButton("list-ordered", .orderedList, L10n.text("有序列表", table: .notepad) + "  ⌘⇧O")
            formatButton("list-check-3", .taskList, L10n.text("任务列表", table: .notepad) + "  ⌘⇧L")
        }
        .modifier(NotepadCapsule(inset: 3))
    }

    private var separator: some View {
        Rectangle().fill(ThemeColor.kBorder).frame(width: 1, height: 16)
            .padding(.horizontal, 2)
    }

    private func formatButton(_ symbol: String, _ action: NotepadMarkdownAction, _ tooltip: String) -> some View {
        NotepadButton(symbol: symbol, tooltip: tooltip, identifier: "notepad-format-\(action.rawValue)",
                      role: .format) {
            model.requestFormat(action)
        }
    }

    private var postDeleteEmptyState: some View {
        VStack(spacing: 12) {
            LauncherFunctionIcon(kind: .notepad)
                .scaleEffect(1.35)
                .frame(width: 32, height: 32)
            Text(L10n.text("暂无笔记", table: .notepad))
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(ThemeColor.kText)
            NotepadPrimaryPillButton(
                title: L10n.text("新建笔记"),
                identifier: "notepad-empty-create-button"
            ) {
                model.prepareForNewNote()
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NotepadCapsule: ViewModifier {
    let inset: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = Capsule(style: .circular)
        let dark = scheme == .dark
        content
            .padding(inset)
            .nativeGlassBackground(in: shape)
            .background {
                shape.fill(.white.opacity(dark ? 0.10 : 0.52))
                    .shadow(color: .black.opacity(dark ? 0.18 : 0.06), radius: 4, y: 1)
            }
            .overlay {
                shape.strokeBorder(ThemeColor.kBorderIntense, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .actionArrowCursor()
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

private struct NotepadButton: View {
    enum Role { case standard, format, pin, delete }

    let symbol: String
    let tooltip: String
    let identifier: String
    var role: Role = .standard
    let action: () -> Void
    @State private var hovered = false
    @State private var showTip = false

    private var iconSize: CGFloat { role == .standard ? 18 : 16 }

    private var tint: ThemeColor {
        if hovered && role == .delete { return .kTextNegative }
        if !hovered && role == .format { return ThemeColor("iconSubtlest") }
        if role == .pin || role == .delete { return .kText }
        return .kIcon
    }

    var body: some View {
        Button(action: action) {
            Group {
                if role == .pin {
                    Image(mingCute: symbol, size: iconSize * 2)
                        .resizable().interpolation(.high)
                        .frame(width: iconSize, height: iconSize)
                        .rotationEffect(.degrees(-45))
                } else {
                    Image(mingCute: symbol, size: iconSize)
                }
            }
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background {
                if hovered {
                    Circle().fill(ThemeColor.kInteractionHover)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pressless)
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
            let parts = tooltip.components(separatedBy: "  ")
            return NoteTip(anchor: anchor, text: parts[0], shortcut: parts.count > 1 ? parts[1] : nil)
        }
        .accessibilityLabel(tooltip)
        .accessibilityIdentifier(identifier)
    }
}

private struct NotepadPrimaryPillButton: View {
    let title: String
    let identifier: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(ThemeColor.kText)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hovered ? ThemeColor.kBackgroundNeutralHover : ThemeColor.kBackgroundNeutral)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(ThemeColor.kBorder, lineWidth: 1)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .accessibilityIdentifier(identifier)
    }
}

private struct NotepadPicker: View {
    @Bindable var model: NotepadModel
    let picker: NotepadModel.Picker
    let deleteNote: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let surface = RoundedRectangle(cornerRadius: 19, style: .continuous)
        let notes = picker == .notes ? model.filteredNotes : []
        let actions = picker == .actions ? model.filteredActions : []
        GeometryReader { geometry in
            let available = max(0, geometry.size.height - 36)
            let width = picker == .notes ? min(320, geometry.size.width - 20) : min(328, geometry.size.width - 28)
            let fullHeight = height(for: picker == .notes ? model.noteCount : NotepadAction.allCases.count)
            let filteredHeight = height(for: picker == .notes ? notes.count : actions.count)
            ZStack {
                ThemeColor.kBackground.color(for: scheme, opaque: true)
                    .opacity(0.6)
                    .contentShape(.rect)
                    .onTapGesture { model.closePicker() }
                VStack(spacing: 0) {
                    SettingsChoiceSearchHeader(query: $model.searchQuery,
                        placeholder: picker == .notes ? L10n.text("搜索笔记", table: .notepad)
                            : L10n.text("搜索操作", table: .notepad),
                        compact: picker == .notes) { model.picker == picker }
                        .id(model.searchFocusNonce)
                        .accessibilityIdentifier(picker == .notes ? "notepad-search-field" : "notepad-action-search")

                    if actions.isEmpty && notes.isEmpty {
                        emptyResults
                    } else {
                        ScrollViewReader { proxy in
                            SearchResultsScrollView {
                                if picker == .notes { noteList(notes) } else { commands(actions) }
                            }
                            .onChange(of: model.listSelectionIndex, initial: true) { _, index in
                                if picker == .notes && index == 0 {
                                    proxy.scrollTo("notepad-list-heading", anchor: .top)
                                } else {
                                    proxy.scrollTo(index)
                                }
                            }
                            .id(model.searchQuery)
                        }
                    }
                }
                .frame(width: max(0, width), height: min(available, filteredHeight))
                .contentShape(.rect)
                .nativeGlassBackground(in: surface)
                .background {
                    surface.fill(SolidWindowPalette.windowBackground(scheme))
                        .shadow(color: .black.opacity(picker == .notes ? 0.23 : 0.16), radius: 16, y: 6)
                }
                .overlay {
                    surface.strokeBorder(picker == .notes ? ThemeColor.kBorderIntense : ThemeColor.kBorder, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .actionArrowCursor()
                .frame(height: min(available, fullHeight), alignment: .top)
            }
        }
    }

    // Only shrink the bottom edge while filtering, keeping the search field under the pointer.
    private func height(for count: Int) -> CGFloat {
        if picker == .actions {
            return SettingsChoiceLayout.searchHeaderTotalHeight + max(78, CGFloat(count) * 36 + 34)
        }
        let header = SettingsSearchField.compactMenuHeight + SettingsChoiceLayout.dividerHeight
        let rows = CGFloat(min(6, max(1, count)))
        return header + NotepadListRow.sectionHeight + rows * NotepadListRow.height + 8
    }

    private var emptyResults: some View {
        VStack(spacing: 10) {
            if picker == .actions {
                Text(L10n.text("没有匹配的操作", table: .notepad))
            } else if model.notes.isEmpty {
                Text(L10n.text("暂无笔记", table: .notepad))
                NotepadPrimaryPillButton(title: L10n.text("新建笔记"),
                                        identifier: "notepad-list-create-button",
                                        action: model.prepareForNewNote)
            } else {
                Text(L10n.text("没有匹配的笔记", table: .notepad))
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(ThemeColor.kTextSubtle)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noteList(_ notes: [NoteItem]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Text(L10n.text("笔记", table: .notepad))
                .font(.system(size: 11))
                .foregroundStyle(ThemeColor.kTextSubtle.opacity(0.90))
                .padding(.leading, 8)
                .padding(.top, 6)
                .frame(height: NotepadListRow.sectionHeight)
                .id("notepad-list-heading")
            ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                NotepadListRow(note: note, active: note.id == model.selectedNoteID,
                               selected: index == model.listSelectionIndex,
                               onSelect: { model.selectNote(id: note.id) },
                               onPin: { model.togglePin(note) }, onDelete: { deleteNote(note.id) })
                    .onHover { if $0 { model.listSelectionIndex = index } }
                    .padding(.bottom, index == notes.count - 1 ? 8 : 0)
                    .id(index)
            }
        }
        .padding(.horizontal, 8)
    }

    private func commands(_ actions: [NotepadAction]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(actions.enumerated()), id: \.element) { index, action in
                if action == .find && index > 0 {
                    SettingsChoiceMenuDivider().padding(8)
                }
                let enabled = model.canPerform(action)
                Button { model.perform(action) } label: {
                    MoreActionRowLabel(icon: .glyph(action.icon),
                                       title: action.title(pinned: model.selectedNote?.isPinned == true),
                                       shortcut: action.shortcut)
                        .foregroundStyle(ThemeColor.kText)
                        .background {
                            if enabled && model.listSelectionIndex == index {
                                RoundedRectangle(cornerRadius: 10).fill(ThemeColor.kBackgroundSelected)
                            }
                        }
                }
                .buttonStyle(.pressless)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.42)
                .onHover { if $0 && enabled { model.listSelectionIndex = index } }
                .id(index)
            }
        }
        .padding(8)
    }
}

private struct NotepadListRow: View {
    static let sectionHeight: CGFloat = 32
    static let height: CGFloat = 58
    let note: NoteItem
    let active: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onPin: () -> Void
    let onDelete: () -> Void
    @Environment(\.colorScheme) private var scheme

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

    private var count: String {
        let length = note.content.count
        if length == 1 { return L10n.text("1 字", table: .notepad) }
        return L10n.format("%d 字", table: .notepad, length)
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .foregroundStyle(ThemeColor.kText)
                    .frame(height: 20)
                HStack(spacing: 4) {
                    if active {
                        Circle().fill(Color(nsColor: .systemBlue)).frame(width: 5, height: 5)
                    }
                    Text(status)
                    Text("•")
                    Text(count).layoutPriority(1)
                }
                .foregroundStyle(ThemeColor.kTextSubtle.opacity(0.90))
                .frame(height: 20)
            }
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.leading, 8)
            .padding(.trailing, selected ? 68 : (note.isPinned ? 36 : 8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.height)
            .contentShape(.rect)
        }
        .buttonStyle(.pressless)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ThemeColor("backgroundNeutralIntense").opacity(scheme == .dark ? 0.78 : 0.57))
            }
        }
        .overlay(alignment: .trailing) {
            HStack(spacing: 4) {
                if selected || note.isPinned {
                    NotepadButton(symbol: note.isPinned ? "pin.fill" : "pin",
                                  tooltip: note.isPinned ? L10n.text("取消置顶") : L10n.text("置顶笔记", table: .notepad),
                                  identifier: "notepad-list-pin-\(note.id)", role: .pin, action: onPin)
                }
                if selected {
                    NotepadButton(symbol: "trash", tooltip: L10n.text("删除笔记", table: .notepad),
                                  identifier: "notepad-list-delete-\(note.id)", role: .delete, action: onDelete)
                }
            }
            .padding(.trailing, 6)
        }
    }
}
