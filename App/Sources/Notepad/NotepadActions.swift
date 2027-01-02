import AppKit
import Contracts
import Router
import cmark_gfm
import cmark_gfm_extensions

/// One set of actions drives search results, shortcuts and disabled states.
enum NotepadAction: CaseIterable {
    case new, duplicate, chat, pin, browse, back, forward
    case find, copyMarkdown, copyText, copyLink

    var group: LauncherAppMenuGroup {
        switch self {
        case .new, .duplicate, .chat, .pin, .browse, .back, .forward: .window
        case .find, .copyMarkdown, .copyText, .copyLink: .editing
        }
    }

    var shortcut: String {
        switch self {
        case .new: "⌘N"
        case .duplicate: "⌘D"
        case .chat: "⌘J"
        case .pin: "⇧⌘P"
        case .browse: "⌘P"
        case .back: "⌘["
        case .forward: "⌘]"
        case .find: "⌘F"
        case .copyMarkdown: "⇧⌘C"
        case .copyText: "⌥⌘T"
        case .copyLink: "⇧⌘D"
        }
    }

    var icon: String {
        switch self {
        case .new: "plus"
        case .duplicate: "copy"
        case .chat: "sparkles"
        case .pin: "pin"
        case .browse: "square.stack.3d.up"
        case .back: "arrow.left"
        case .forward: "arrow.right"
        case .find: "magnifyingglass"
        case .copyMarkdown: "doc.on.clipboard"
        case .copyText: "doc.text"
        case .copyLink: "link"
        }
    }

    @MainActor func title(pinned: Bool) -> String {
        switch self {
        case .new: L10n.text("新建笔记")
        case .duplicate: L10n.text("创建副本", table: .notepad)
        case .chat: L10n.text("添加到 AI 对话", table: .notepad)
        case .pin: pinned ? L10n.text("取消置顶") : L10n.text("置顶笔记", table: .notepad)
        case .browse: L10n.text("搜索与切换笔记", table: .notepad)
        case .back: L10n.text("后退", table: .notepad)
        case .forward: L10n.text("前进", table: .notepad)
        case .find: L10n.text("在笔记中查找", table: .notepad)
        case .copyMarkdown: L10n.text("复制 Markdown", table: .notepad)
        case .copyText: L10n.text("复制纯文本", table: .notepad)
        case .copyLink: L10n.text("复制笔记链接", table: .notepad)
        }
    }

    @MainActor static func matching(_ event: NSEvent) -> Self? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command), !flags.contains(.control),
              let key = event.charactersIgnoringModifiers?.uppercased() else { return nil }
        let prefix = (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.option) ? "⌥" : "") + "⌘"
        return allCases.first { $0.shortcut == prefix + key }
    }
}

extension NotepadModel {
    var windowMenuItems: [LauncherAppMenuItem] {
        let pinned = selectedNote?.isPinned == true
        return NotepadAction.allCases.map { action in
            LauncherAppMenuItem(id: "note-\(action)", title: action.title(pinned: pinned),
                                icon: .glyph(action.icon), group: action.group, shortcut: action.shortcut,
                                disabled: !canPerform(action)) { [weak self] in self?.perform(action) }
        }
    }

    func canPerform(_ action: NotepadAction) -> Bool {
        switch action {
        case .new, .browse: true
        case .back: !backStack.isEmpty
        case .forward: !forwardStack.isEmpty
        case .pin, .copyLink: selectedNoteID != nil
        case .duplicate, .chat, .copyText, .copyMarkdown, .find: !draftText.isEmpty
        }
    }

    func perform(_ action: NotepadAction, pasteboard: NSPasteboard? = nil) {
        flushPendingSave()
        guard canPerform(action) else { return }
        if picker != nil { closePicker(restoreFocus: action != .find && action != .chat && action != .browse) }
        switch action {
        case .new: prepareForNewNote()
        case .duplicate:
            let text = draftText
            prepareForNewNote()
            userDidEditText(text)
        case .chat: onAddToChat?(draftText)
        case .pin:
            if let selectedNoteID { togglePin(id: selectedNoteID) }
        case .browse: openNoteList()
        case .back: navigate(back: true)
        case .forward: navigate(back: false)
        case .find:
            DispatchQueue.main.async { [weak self] in
                guard let editor = self?.editor else { return }
                editor.window?.makeFirstResponder(editor)
                let item = NSMenuItem()
                item.tag = NSTextFinder.Action.showFindInterface.rawValue
                editor.performTextFinderAction(item)
            }
        case .copyMarkdown, .copyText, .copyLink:
            let value: String
            if action == .copyLink {
                guard let id = selectedNoteID, let url = AskyURLRoute.noteURL(id: id) else { return }
                value = url.absoluteString
            } else {
                value = action == .copyText ? NotepadMarkdown.plainText(draftText) : draftText
            }
            let pasteboard = pasteboard ?? .general
            pasteboard.clearContents()
            if pasteboard.setString(value, forType: .string) {
                showToast(L10n.text("复制成功"), kind: .success)
            }
        }
    }
}

extension NotepadMarkdown {
    static func plainText(_ markdown: String) -> String {
        guard let root = document(for: markdown) else { return markdown }
        defer { cmark_node_free(root) }
        guard let result = cmark_render_plaintext(root, CMARK_OPT_DEFAULT, 0) else { return markdown }
        defer { free(result) }
        return String(cString: result).trimmingCharacters(in: .newlines)
    }

    static func title(of note: NoteItem) -> String {
        let title = note.derivedTitle ?? ""
        if title.hasPrefix("```") || title.hasPrefix("~~~") {
            return note.content.split(whereSeparator: { $0.isNewline })
                .dropFirst().first(where: { !$0.hasPrefix("```") && !$0.hasPrefix("~~~") })
                .map(String.init) ?? L10n.text("代码块", table: .notepad)
        }
        return title.isEmpty ? L10n.text("空白笔记", table: .notepad) : label(title)
    }

    static func label(_ markdown: String) -> String {
        let parsed = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnly))
        return parsed.map { String($0.characters) } ?? markdown
    }
}
