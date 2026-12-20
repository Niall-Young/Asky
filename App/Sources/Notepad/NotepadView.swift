import AppKit
import Contracts
import SwiftUI
import Theme

/// Floating built-in Notepad UI: draggable header, Markdown editor / rendered preview,
/// bottom formatting toolbar, and `⌘P` multi-note search overlay.
struct NotepadView: View {
    @Bindable var model: NotepadModel
    let close: () -> Void
    let deleteCurrent: () -> Void
    let deleteNote: (String) -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(ThemeColor.kBorder)
            mainContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !model.showingPostDeleteEmptyState {
                Divider().overlay(ThemeColor.kBorder)
                bottomBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if model.isNoteListOpen {
                NotepadNoteListOverlay(
                    model: model,
                    deleteNote: deleteNote
                )
            }
        }
        .windowSurfaceBackground(
            in: RoundedRectangle(cornerRadius: NotepadWindowController.cornerRadius, style: .circular)
        )
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 8) {
                LauncherFunctionIcon(kind: .notepad)
                    .frame(width: 20, height: 20)
                Text(model.activeNoteTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                if model.noteCount > 1 {
                    Text("\(model.noteCount)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(ThemeColor.kBackgroundNeutral, in: Capsule())
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .allowsHitTesting(false)
            .background(WindowSnapDragArea(placement: nil))
            .contentShape(.rect)

            NotepadHeaderIconButton(
                symbol: "magnifyingglass",
                tooltip: L10n.text("搜索与切换笔记", table: .notepad) + "  ⌘P",
                active: model.isNoteListOpen,
                identifier: "notepad-note-list-button"
            ) {
                model.toggleNoteList()
            }

            NotepadHeaderIconButton(
                symbol: "plus",
                tooltip: L10n.text("新建笔记") + "  ⌘N",
                identifier: "notepad-new-note-button"
            ) {
                model.prepareForNewNote()
            }

            if !model.showingPostDeleteEmptyState {
                NotepadHeaderIconButton(
                    symbol: model.isPreviewMode ? "pencil" : "eye",
                    tooltip: (model.isPreviewMode
                              ? L10n.text("返回编辑", table: .notepad)
                              : L10n.text("预览 Markdown", table: .notepad)) + "  ⌘⇧P",
                    active: model.isPreviewMode,
                    identifier: "notepad-preview-toggle-button"
                ) {
                    model.togglePreviewMode()
                }
            }

            if model.selectedNote != nil {
                NotepadHeaderIconButton(
                    symbol: "trash",
                    tooltip: L10n.text("删除笔记", table: .notepad),
                    destructive: true,
                    identifier: "notepad-delete-note-button",
                    action: deleteCurrent
                )
            }

            NotepadHeaderIconButton(
                symbol: "xmark",
                tooltip: L10n.text("关闭", table: .notepad) + "  ⌘W",
                identifier: "notepad-close-button",
                action: close
            )
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    // MARK: - Main Content

    @ViewBuilder
    private var mainContent: some View {
        if model.showingPostDeleteEmptyState {
            postDeleteEmptyState
        } else if model.isPreviewMode {
            previewContent
        } else {
            NotepadEditorView(
                text: model.draftText,
                documentNonce: model.editorDocumentNonce,
                focusNonce: model.editorFocusNonce,
                allowsAutoFocus: !model.isNoteListOpen && !model.isPreviewMode && !model.showingPostDeleteEmptyState,
                formatRequest: model.pendingFormatAction,
                placeholder: L10n.text("开始记录 Markdown 笔记", table: .notepad),
                onTextChange: { model.userDidEditText($0) }
            )
        }
    }

    private var postDeleteEmptyState: some View {
        VStack(spacing: 12) {
            LauncherFunctionIcon(kind: .notepad)
                .scaleEffect(1.35)
                .frame(width: 32, height: 32)
            Text(L10n.text("暂无笔记", table: .notepad))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ThemeColor.kText)
            Text(L10n.text("点击下方按钮或按 ⌘N 创建一篇新笔记", table: .notepad))
                .font(.system(size: 12.5))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .multilineTextAlignment(.center)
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

    private var previewContent: some View {
        ScrollView {
            if model.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(L10n.text("暂无可预览的内容", table: .notepad))
                    .font(.system(size: 13.5))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
            } else {
                ChatMarkdownView(text: model.draftText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Bottom Bar & Formatting Toolbar

    private var bottomBar: some View {
        HStack(spacing: 4) {
            if !model.isPreviewMode {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        formatTextButton("H", action: .heading, tooltip: L10n.text("标题", table: .notepad) + "  ⌘⇧H / ⌘1-3")
                        formatTextButton("B", weight: .bold, action: .bold, tooltip: L10n.text("加粗", table: .notepad) + "  ⌘B")
                        formatTextButton("I", italic: true, action: .italic, tooltip: L10n.text("斜体", table: .notepad) + "  ⌘I")
                        formatTextButton("S", strikethrough: true, action: .strikethrough, tooltip: L10n.text("删除线", table: .notepad) + "  ⌘⇧X")

                        toolbarSeparator

                        formatIconButton("line.2.horizontal", action: .unorderedList, tooltip: L10n.text("无序列表", table: .notepad) + "  ⌘⇧U")
                        formatTextButton("1.", size: 11.5, action: .orderedList, tooltip: L10n.text("有序列表", table: .notepad) + "  ⌘⇧O")
                        formatIconButton("checklist", action: .taskList, tooltip: L10n.text("任务列表", table: .notepad) + "  ⌘⇧L")

                        toolbarSeparator

                        formatIconButton("chevron.left.forwardslash.chevron.right", action: .inlineCode, tooltip: L10n.text("行内代码", table: .notepad) + "  ⌘E")
                        formatTextButton("{}", size: 11.5, monospaced: true, action: .codeBlock, tooltip: L10n.text("代码块", table: .notepad) + "  ⌘⌥C")
                        formatIconButton("link", action: .link, tooltip: L10n.text("链接", table: .notepad) + "  ⌘K")
                    }
                }
            } else {
                Text(L10n.text("预览 Markdown", table: .notepad))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle)
            }

            Spacer(minLength: 8)

            Text(L10n.format("%d 字", table: .notepad, model.characterCount))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var toolbarSeparator: some View {
        Rectangle()
            .fill(ThemeColor.kBorder)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 3)
    }

    private func formatTextButton(
        _ label: String,
        size: CGFloat = 12.5,
        weight: Font.Weight = .semibold,
        italic: Bool = false,
        strikethrough: Bool = false,
        monospaced: Bool = false,
        action: NotepadMarkdownAction,
        tooltip: String
    ) -> some View {
        NotepadToolbarButton(tooltip: tooltip, identifier: "notepad-format-\(action.rawValue)") {
            model.requestFormat(action)
        } content: {
            Text(label)
                .font(monospaced
                      ? .system(size: size, weight: weight, design: .monospaced)
                      : .system(size: size, weight: weight))
                .italic(italic)
                .strikethrough(strikethrough)
                .foregroundStyle(ThemeColor.kTextSubtle)
        }
    }

    private func formatIconButton(
        _ symbol: String,
        action: NotepadMarkdownAction,
        tooltip: String
    ) -> some View {
        NotepadToolbarButton(tooltip: tooltip, identifier: "notepad-format-\(action.rawValue)") {
            model.requestFormat(action)
        } content: {
            Image(mingCute: symbol, size: 13.5)
                .foregroundStyle(ThemeColor.kIconSubtle)
        }
    }
}

// MARK: - ⌘P Multi-Note Search & Switcher Overlay

private struct NotepadNoteListOverlay: View {
    @Bindable var model: NotepadModel
    let deleteNote: (String) -> Void

    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var notes: [NoteItem] {
        model.filteredNotes
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(ThemeColor.kOverlay)
                .contentShape(.rect)
                .onTapGesture {
                    model.closeNoteList()
                }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(mingCute: "magnifyingglass", size: 14)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                    TextField(
                        L10n.text("搜索笔记标题或内容", table: .notepad),
                        text: $model.searchQuery
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(ThemeColor.kText)
                    .focused($searchFocused)
                    .accessibilityIdentifier("notepad-search-field")

                    if !model.searchQuery.isEmpty {
                        NotepadToolbarButton(
                            tooltip: L10n.text("清空", table: .notepad),
                            identifier: "notepad-search-clear"
                        ) {
                            model.searchQuery = ""
                        } content: {
                            Image(mingCute: "xmark", size: 11.5)
                                .foregroundStyle(ThemeColor.kIconSubtle)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                Divider().overlay(ThemeColor.kBorder)

                if notes.isEmpty {
                    VStack(spacing: 8) {
                        Text(model.notes.isEmpty
                             ? L10n.text("暂无笔记", table: .notepad)
                             : L10n.text("没有匹配的笔记", table: .notepad))
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                        if model.notes.isEmpty {
                            NotepadPrimaryPillButton(
                                title: L10n.text("新建笔记"),
                                identifier: "notepad-list-create-button"
                            ) {
                                model.prepareForNewNote()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(20)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                                    NotepadNoteListRow(
                                        note: note,
                                        isActive: note.id == model.selectedNoteID,
                                        isKeyboardSelected: index == model.listSelectionIndex,
                                        onSelect: { model.selectNote(id: note.id) },
                                        onDelete: { deleteNote(note.id) }
                                    )
                                    .id(note.id)
                                }
                            }
                            .padding(6)
                        }
                        .onChange(of: model.listSelectionIndex) { _, newIndex in
                            if notes.indices.contains(newIndex) {
                                proxy.scrollTo(notes[newIndex].id, anchor: .center)
                            }
                        }
                    }
                }

                Divider().overlay(ThemeColor.kBorder)

                HStack(spacing: 12) {
                    hintBadge("↑↓", L10n.text("选择", table: .notepad))
                    hintBadge("↵", L10n.text("打开", table: .notepad))
                    hintBadge("Esc", L10n.text("关闭", table: .notepad))
                    Spacer(minLength: 0)
                    Text(L10n.format("%d 篇笔记", table: .notepad, notes.count))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(SolidWindowPalette.settingsWindowBackground(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(ThemeColor.kBorderIntense, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(14)
        }
        .background(ActionArrowCursor())
        .onAppear {
            searchFocused = true
        }
        .onChange(of: model.searchFocusNonce) { _, _ in
            searchFocused = true
        }
    }

    private func hintBadge(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(ThemeColor.kTextSubtlest)
        }
    }
}

private struct NotepadNoteListRow: View {
    let note: NoteItem
    let isActive: Bool
    let isKeyboardSelected: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void

    @State private var hovered = false

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if isActive {
                            Circle()
                                .fill(ThemeColor.kText)
                                .frame(width: 6, height: 6)
                        }
                        Text(note.derivedTitle ?? L10n.text("空白笔记", table: .notepad))
                            .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(Self.dateFormatter.string(from: note.updatedAt))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .fixedSize()
                    }
                    if !note.derivedExcerpt.isEmpty {
                        Text(note.derivedExcerpt)
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.pressless)

            if hovered || isKeyboardSelected {
                NotepadToolbarButton(
                    tooltip: L10n.text("删除笔记", table: .notepad),
                    destructive: true,
                    identifier: "notepad-list-delete-\(note.id)",
                    action: onDelete
                ) {
                    Image(mingCute: "trash", size: 12.5)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            if isKeyboardSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(ThemeColor.kBackgroundSelected)
            } else if hovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(ThemeColor.kInteractionHover)
            }
        }
        .onHover { hovered = $0 }
    }
}

// MARK: - Pressless Hover-Only Controls (Rule E9)

private struct NotepadHeaderIconButton: View {
    let symbol: String
    let tooltip: String
    var active: Bool = false
    var destructive: Bool = false
    let identifier: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: 13.5)
                .foregroundStyle(destructive && hovered ? ThemeColor.kTextNegative : (active ? ThemeColor.kText : ThemeColor.kIcon))
                .frame(width: 26, height: 26)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(ThemeColor.kBackgroundSelected)
                    } else if hovered {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(ThemeColor.kInteractionHover)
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

private struct NotepadToolbarButton<Content: View>: View {
    let tooltip: String
    var destructive: Bool = false
    let identifier: String
    let action: () -> Void
    @ViewBuilder let content: Content

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            content
                .frame(minWidth: 24, minHeight: 24)
                .padding(.horizontal, 3)
                .background {
                    if hovered {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(destructive ? ThemeColor.kBackgroundNegative : ThemeColor.kInteractionHover)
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
                .font(.system(size: 13, weight: .medium))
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
