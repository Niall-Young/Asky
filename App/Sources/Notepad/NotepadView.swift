import AppKit
import Contracts
import SwiftUI
import Theme

struct NotepadView: View {
    @Bindable var model: NotepadModel
    let close: () -> Void
    let deleteCurrent: () -> Void
    let deleteNote: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.showingPostDeleteEmptyState {
                postDeleteEmptyState
            } else {
                NotepadEditorView(
                    text: model.draftText,
                    documentNonce: model.editorDocumentNonce,
                    focusNonce: model.editorFocusNonce,
                    allowsAutoFocus: !model.isNoteListOpen,
                    formatRequest: model.pendingFormatAction,
                    placeholder: L10n.text("开始书写", table: .notepad),
                    onTextChange: model.userDidEditText
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                formattingBar
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(!model.isNoteListOpen)
        .overlay {
            if model.isNoteListOpen {
                NotepadNoteListOverlay(model: model, deleteNote: deleteNote)
            }
        }
        .windowSurfaceBackground(
            in: RoundedRectangle(cornerRadius: NotepadWindowController.cornerRadius, style: .circular)
        )
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                LauncherFunctionIcon(kind: .notepad)
                    .environment(\.launcherCommandIconScale, 1.2)
                    .frame(width: 24, height: 24)
                Text(model.activeNoteTitle)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .allowsHitTesting(false)
            .background(WindowSnapDragArea(placement: nil))
            .help(L10n.format("%d 字", table: .notepad, model.characterCount))

            HStack(spacing: 0) {
                NotepadButton(symbol: "magnifyingglass",
                              tooltip: L10n.text("搜索与切换笔记", table: .notepad) + "  ⌘P",
                              identifier: "notepad-note-list-button", action: model.toggleNoteList)
                NotepadButton(symbol: "plus", tooltip: L10n.text("新建笔记") + "  ⌘N",
                              identifier: "notepad-new-note-button", action: model.prepareForNewNote)
                if model.selectedNoteID != nil {
                    NotepadButton(symbol: "trash", tooltip: L10n.text("删除笔记", table: .notepad),
                                  identifier: "notepad-delete-note-button", destructive: true, action: deleteCurrent)
                }
                NotepadButton(symbol: "xmark", tooltip: L10n.text("关闭", table: .notepad) + "  ⌘W",
                              identifier: "notepad-close-button", action: close)
            }
            .modifier(NotepadCapsule())
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.top, 10)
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
        .modifier(NotepadCapsule())
    }

    private var separator: some View {
        Rectangle().fill(ThemeColor.kBorder).frame(width: 1, height: 20)
            .padding(.horizontal, 4)
    }

    private func formatButton(_ symbol: String, _ action: NotepadMarkdownAction, _ tooltip: String) -> some View {
        NotepadButton(symbol: symbol, tooltip: tooltip, identifier: "notepad-format-\(action.rawValue)") {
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
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = Capsule(style: .circular)
        let dark = scheme == .dark
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .nativeGlassBackground(in: shape)
            .background {
                shape.fill(.white.opacity(dark ? 0.10 : 0.52))
                    .shadow(color: .black.opacity(dark ? 0.22 : 0.09), radius: 5, y: 2)
            }
            .overlay {
                shape.strokeBorder(ThemeColor.kBorderIntense, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .actionArrowCursor()
    }
}

private struct NotepadNoteListOverlay: View {
    @Bindable var model: NotepadModel
    let deleteNote: (String) -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let surface = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let notes = model.filteredNotes
        GeometryReader { geometry in
            let available = max(0, geometry.size.height - 36)
            ZStack {
                ThemeColor.kBackground.color(for: scheme, opaque: true)
                    .opacity(0.46)
                    .contentShape(.rect)
                    .onTapGesture { model.closeNoteList() }
                VStack(spacing: 0) {
                    SettingsChoiceSearchHeader(query: $model.searchQuery,
                                               placeholder: L10n.text("搜索笔记标题或内容", table: .notepad)) {
                        model.isNoteListOpen
                    }
                    .id(model.searchFocusNonce)
                    .accessibilityIdentifier("notepad-search-field")

                    if notes.isEmpty {
                        VStack(spacing: 10) {
                            Text(model.notes.isEmpty
                                 ? L10n.text("暂无笔记", table: .notepad)
                                 : L10n.text("没有匹配的笔记", table: .notepad))
                                .font(.system(size: 14))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                            if model.notes.isEmpty {
                                NotepadPrimaryPillButton(title: L10n.text("新建笔记"),
                                                        identifier: "notepad-list-create-button",
                                                        action: model.prepareForNewNote)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        results(notes)
                    }
                }
                .frame(width: max(0, min(340, geometry.size.width - 32)),
                       height: min(available, height(for: notes.count)))
                .contentShape(.rect)
                .nativeGlassBackground(in: surface)
                .background {
                    surface.fill(SolidWindowPalette.settingsWindowBackground(scheme))
                        .shadow(color: .black.opacity(0.19), radius: 14, y: 5)
                }
                .overlay {
                    surface.strokeBorder(ThemeColor.kBorder, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .actionArrowCursor()
                .frame(height: min(available, max(height(for: 0), height(for: model.noteCount))), alignment: .top)
            }
        }
    }

    private func height(for count: Int) -> CGFloat {
        SettingsChoiceLayout.searchHeaderTotalHeight + (count == 0 ? 96 : CGFloat(min(count, 5)) * 56 + 14)
    }

    private func results(_ notes: [NoteItem]) -> some View {
        ScrollViewReader { proxy in
            SearchResultsScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                        NotepadNoteListRow(
                            note: note,
                            isActive: note.id == model.selectedNoteID,
                            highlighted: index == model.listSelectionIndex,
                            onSelect: { model.selectNote(id: note.id) },
                            onPin: { model.togglePin(note) },
                            onDelete: { deleteNote(note.id) }
                        )
                        .id(note.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
            }
            .onChange(of: model.listSelectionIndex, initial: true) { _, index in
                if notes.indices.contains(index) { proxy.scrollTo(notes[index].id) }
            }
            .id(model.searchQuery)
        }
    }
}

private struct NotepadNoteListRow: View {
    let note: NoteItem
    let isActive: Bool
    let highlighted: Bool
    let onSelect: () -> Void
    let onPin: () -> Void
    let onDelete: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(note.derivedTitle ?? L10n.text("空白笔记", table: .notepad))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ThemeColor.kText)
                    HStack(spacing: 5) {
                        if isActive {
                            Circle().fill(ThemeColor.kIcon).frame(width: 5, height: 5)
                            Text(L10n.text("当前笔记", table: .notepad))
                        } else if abs(note.updatedAt.timeIntervalSinceNow) < 60 {
                            Text(L10n.text("刚刚"))
                        } else {
                            Text(note.updatedAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                        }
                        Text("·")
                        Text(L10n.format("%d 字", table: .notepad, note.content.count))
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.pressless)

            NotepadButton(symbol: note.isPinned ? "pin.fill" : "pin",
                          tooltip: note.isPinned ? L10n.text("取消置顶") : L10n.text("置顶笔记", table: .notepad),
                          identifier: "notepad-list-pin-\(note.id)", action: onPin)
                .opacity(hovered || highlighted || note.isPinned ? 1 : 0)
            NotepadButton(symbol: "trash", tooltip: L10n.text("删除笔记", table: .notepad),
                          identifier: "notepad-list-delete-\(note.id)", destructive: true, action: onDelete)
                .opacity(hovered || highlighted ? 1 : 0)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .background {
            if highlighted || hovered {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(highlighted ? ThemeColor.kBackgroundSelected : ThemeColor.kInteractionHover)
            }
        }
        .contentShape(.rect)
        .onHover { hovered = $0 }
    }
}

private struct NotepadButton: View {
    let symbol: String
    let tooltip: String
    let identifier: String
    var destructive = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: 22)
                .foregroundStyle(hovered && destructive ? ThemeColor.kTextNegative : ThemeColor.kIcon)
                .frame(minWidth: 28, idealWidth: 36, maxWidth: 36, minHeight: 36)
                .background {
                    if hovered {
                        Circle().fill(destructive ? ThemeColor.kBackgroundNegative : ThemeColor.kInteractionHover)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .help(tooltip)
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
