import AppKit

extension NSAttributedString.Key {
    static let notepadHidden = Self("NotepadHidden")
    static let notepadCollapsed = Self("NotepadCollapsed")
}

/// Track only real document headings reported by cmark. A heading inside a
/// quote, list or fenced example must never close an outer section.
struct NotepadSection {
    let heading: NSRange
    let level: Int
    var collapsed: Bool
    var body = NSRange()

    func contains(_ selection: NSRange) -> Bool {
        if selection.length > 0 { return NSIntersectionRange(body, selection).length > 0 }
        return selection.location > body.location && selection.location <= NSMaxRange(body)
    }
}

extension NotepadMarkdown {
    func toggleSection(at offset: Int, in editor: NotepadTextView) {
        guard !editor.hasMarkedText(), let storage = editor.textStorage,
              let section = sections.first(where: { $0.heading.location == offset }), section.body.length > 0 else { return }
        if !section.collapsed, section.contains(editor.selectedRange()) {
            editor.setSelectedRange(NSRange(location: section.body.location, length: 0))
        }
        storage.addAttribute(.notepadCollapsed, value: !section.collapsed, range: NSRange(location: offset, length: 1))
        render(in: editor)
    }

    func applySections(to styled: NSMutableAttributedString, selection: NSRange) {
        let text = styled.string as NSString
        // Walk backwards with a stack of at most six levels to find the next peer or ancestor.
        var following: [NotepadSection] = []
        for i in sections.indices.reversed() {
            while let next = following.last, next.level > sections[i].level { following.removeLast() }
            let start = NSMaxRange(sections[i].heading)
            var end = text.length
            if let next = following.last {
                end = text.lineRange(for: NSRange(location: next.heading.location, length: 0)).location
                // Keep one visible paragraph boundary before the next heading.
                if end > start, text.character(at: end - 1) == 10 { end -= 1 }
                if end > start, text.character(at: end - 1) == 13 { end -= 1 }
            }
            let body = NSRange(location: start, length: max(0, end - start))
            if body.length > 0, text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: body).location != NSNotFound {
                sections[i].body = body
            }
            if sections[i].body.length == 0 || sections[i].contains(selection) { sections[i].collapsed = false }
            following.append(sections[i])
        }

        var hiddenEnd = 0
        for section in sections where section.collapsed {
            // Remove decorations too, including image heights, task marks and code backgrounds.
            if section.heading.location >= hiddenEnd {
                styled.setAttributes([.notepadHidden: true, .font: NSFont.systemFont(ofSize: 1),
                                      .foregroundColor: NSColor.clear], range: section.body)
                hiddenEnd = NSMaxRange(section.body)
            }
            // Text storage moves this anchor along with edits before the section. Nested
            // folds survive closing and reopening a parent, without modifying Markdown.
            styled.addAttribute(.notepadCollapsed, value: true, range: NSRange(location: section.heading.location, length: 1))
        }
    }
}
