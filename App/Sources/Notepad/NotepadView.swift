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
    enum Role { case standard, format, delete }

    let symbol: String
    let tooltip: String
    let identifier: String
    var role: Role = .standard
    let action: () -> Void
    @State private var hovered = false
    @State private var showTip = false

    private var tint: ThemeColor {
        if hovered && role == .delete { return .kTextNegative }
        if !hovered && role == .format { return ThemeColor("iconSubtlest") }
        return .kIcon
    }

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: role == .format ? 16 : 18)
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
            let fullHeight = height(for: picker == .notes ? model.noteCount : NotepadAction.allCases.count)
            let filteredHeight = height(for: picker == .notes ? notes.count : actions.count)
            ZStack {
                ThemeColor.kBackground.color(for: scheme, opaque: true)
                    .opacity(0.6)
                    .contentShape(.rect)
                    .onTapGesture { model.closePicker() }
                VStack(spacing: 0) {
                    SettingsChoiceSearchHeader(query: $model.searchQuery,
                        placeholder: picker == .notes ? L10n.text("搜索笔记标题或内容", table: .notepad)
                            : L10n.text("搜索操作", table: .notepad)) { model.picker == picker }
                        .id(model.searchFocusNonce)
                        .accessibilityIdentifier(picker == .notes ? "notepad-search-field" : "notepad-action-search")

                    if actions.isEmpty && notes.isEmpty {
                        emptyResults
                    } else {
                        ScrollViewReader { proxy in
                            SearchResultsScrollView {
                                if picker == .notes { cards(notes) } else { commands(actions) }
                            }
                            .onChange(of: model.listSelectionIndex, initial: true) { _, index in
                                proxy.scrollTo(index)
                            }
                            .id(model.searchQuery)
                        }
                    }
                }
                .frame(width: min(picker == .notes ? 380 : 328, max(0, geometry.size.width - 28)),
                       height: min(available, filteredHeight))
                .contentShape(.rect)
                .nativeGlassBackground(in: surface)
                .background {
                    surface.fill(SolidWindowPalette.windowBackground(scheme))
                        .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
                }
                .overlay {
                    surface.strokeBorder(ThemeColor.kBorder, lineWidth: 0.5).allowsHitTesting(false)
                }
                .actionArrowCursor()
                .frame(height: min(available, fullHeight), alignment: .top)
            }
        }
    }

    // Only shrink the bottom edge while filtering, keeping the search field under the pointer.
    private func height(for count: Int) -> CGFloat {
        let header = SettingsChoiceLayout.searchHeaderTotalHeight
        if picker == .actions { return header + max(78, CGFloat(count) * 36 + 34) }
        let rows = CGFloat(min(3, max(1, (count + 1) / 2)))
        return header + rows * (NotepadCard.height + 8) + 14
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

    private func cards(_ notes: [NoteItem]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: min(notes.count, 2)), spacing: 8) {
            ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                NotepadCard(note: note, active: note.id == model.selectedNoteID,
                            selected: index == model.listSelectionIndex,
                            onSelect: { model.selectNote(id: note.id) },
                            onPin: { model.togglePin(note) }, onDelete: { deleteNote(note.id) })
                    .id(index)
            }
        }
        .padding(11)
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

private struct NotepadCard: View {
    static let height: CGFloat = 106
    let note: NoteItem
    let active: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onPin: () -> Void
    let onDelete: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let title = NotepadMarkdown.title(of: note)
        let excerpt = NotepadMarkdown.label(note.derivedExcerpt)
        let actionsVisible = hovered || selected
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText).lineLimit(1)
                if !excerpt.isEmpty && excerpt != title {
                    Text(excerpt).font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtle).lineLimit(2)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    if active {
                        Circle().fill(ThemeColor.kIconSubtle).frame(width: 5, height: 5)
                        Text(L10n.text("当前笔记", table: .notepad))
                    } else if abs(note.updatedAt.timeIntervalSinceNow) < 60 {
                        Text(L10n.text("刚刚"))
                    } else {
                        Text(note.updatedAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                    }
                    if !actionsVisible {
                        Text("·")
                        Text(L10n.format("%d 字", table: .notepad, note.content.count))
                    }
                }
                .lineLimit(1)
                .font(.system(size: 11))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .padding(.trailing, actionsVisible ? 50 : (note.isPinned ? 22 : 0))
                .frame(height: 20)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.height)
            .contentShape(.rect)
        }
        .buttonStyle(.pressless)
        .background(SolidWindowPalette.settingsWindowBackground(scheme), in: shape)
        .shadow(color: .black.opacity(0.045), radius: 3, y: 1)
        .overlay {
            shape.fill(selected ? ThemeColor.kBackgroundSelected : ThemeColor.kInteractionHover)
                .opacity(selected || hovered ? 0.65 : 0)
                .allowsHitTesting(false)
        }
        .overlay {
            shape.strokeBorder(selected ? ThemeColor.kIconSubtle : ThemeColor.kBorder, lineWidth: selected ? 1 : 0.5)
                .opacity(selected ? 0.65 : 1)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 0) {
                if actionsVisible || note.isPinned {
                    NotepadButton(symbol: note.isPinned ? "pin.fill" : "pin",
                                  tooltip: note.isPinned ? L10n.text("取消置顶") : L10n.text("置顶笔记", table: .notepad),
                                  identifier: "notepad-list-pin-\(note.id)", action: onPin)
                }
                if actionsVisible {
                    NotepadButton(symbol: "trash", tooltip: L10n.text("删除笔记", table: .notepad),
                                  identifier: "notepad-list-delete-\(note.id)", role: .delete, action: onDelete)
                }
            }
            .padding(7)
        }
        .onHover { hovered = $0 }
    }
}
