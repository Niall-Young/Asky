import AppKit
import Contracts
import SwiftUI
import Theme
import ToolService
import UniformTypeIdentifiers


extension NotepadTextView {
    // MARK: - Synchronous Semantic Formatting & Clearing

    func applyMarkdownAction(_ action: NotepadMarkdownAction) {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
        let selection = selectedRange()

        switch action {
        case .bold:
            toggleInlineAttribute(.notepadBold, value: true, in: storage, selection: selection)
        case .italic:
            toggleInlineAttribute(.notepadItalic, value: true, in: storage, selection: selection)
        case .strikethrough:
            toggleInlineAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, in: storage, selection: selection)
        case .inlineCode:
            toggleInlineAttribute(.notepadInlineCode, value: true, in: storage, selection: selection)
        case .link:
            toggleLink(in: storage, selection: selection)
        case .heading1:
            toggleBlockHeading(level: 1, cycle: false, in: storage, selection: selection)
        case .heading2:
            toggleBlockHeading(level: 2, cycle: false, in: storage, selection: selection)
        case .heading3:
            toggleBlockHeading(level: 3, cycle: false, in: storage, selection: selection)
        case .heading:
            toggleBlockHeading(level: 1, cycle: true, in: storage, selection: selection)
        case .unorderedList:
            toggleList(target: .bullet(level: 0), in: storage, selection: selection)
        case .orderedList:
            toggleList(target: .ordered(level: 0, number: 1), in: storage, selection: selection)
        case .taskList:
            toggleList(target: .task(level: 0, checked: false), in: storage, selection: selection)
        case .codeBlock:
            toggleCodeBlock(in: storage, selection: selection)
        }

        scrollRangeToVisible(selectedRange())
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
    }

    private func toggleInlineAttribute(_ key: NSAttributedString.Key, value: Any,
                                       in storage: NSTextStorage, selection: NSRange) {
        if selection.length > 0, selection.fitsNotepadLength(storage.length) {
            if markdown.isCode(at: selection.location) && markdown.isCode(at: NSMaxRange(selection)) { return }
            var allHave = true
            var hasText = false
            storage.enumerateAttributes(in: selection, options: []) { attrs, _, stop in
                if attrs[.attachment] != nil { return }
                hasText = true
                if attrs[key] == nil {
                    allHave = false
                    stop.pointee = true
                }
            }
            guard hasText else { return }
            mutateStorageUndoably(in: selection, newSelection: selection) { s in
                if allHave {
                    s.removeAttribute(key, range: selection)
                    if key == .notepadItalic { s.removeAttribute(.obliqueness, range: selection) }
                } else {
                    s.addAttribute(key, value: value, range: selection)
                }
            }
            return
        }

        // Collapsed caret: if inside an existing styled run, clear that entire run cleanly;
        // otherwise toggle typingAttributes ON/OFF immediately so user is never stuck!
        if storage.length > 0 {
            let loc = min(selection.location, storage.length)
            if markdown.isCode(at: loc) { return }
            let probe = (loc < storage.length && storage.attribute(key, at: loc, effectiveRange: nil) != nil)
                ? loc
                : (loc > 0 && storage.attribute(key, at: loc - 1, effectiveRange: nil) != nil ? loc - 1 : nil)
            if let probe, loc > 0 && loc < storage.length,
               storage.attribute(key, at: loc - 1, effectiveRange: nil) != nil,
               storage.attribute(key, at: loc, effectiveRange: nil) != nil {
                var run = NSRange()
                _ = storage.attribute(key, at: probe, longestEffectiveRange: &run,
                                      in: NSRange(location: 0, length: storage.length))
                mutateStorageUndoably(in: run, newSelection: selection) { s in
                    s.removeAttribute(key, range: run)
                    if key == .notepadItalic { s.removeAttribute(.obliqueness, range: run) }
                }
                return
            }
        }

        var attrs = typingAttributes
        if attrs[key] != nil {
            attrs.removeValue(forKey: key)
            if key == .notepadInlineCode {
                attrs[.font] = markdown.caretFont(in: self, at: selection.location)
            }
            if key == .notepadItalic { attrs.removeValue(forKey: .obliqueness) }
            if key == .notepadBold {
                attrs[.font] = markdown.caretFont(in: self, at: selection.location)
            }
        } else {
            attrs[key] = value
            if key == .notepadBold, let base = attrs[.font] as? NSFont {
                attrs[.font] = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
            }
            if key == .notepadItalic { attrs[.obliqueness] = 0.2 }
            if key == .notepadInlineCode {
                attrs[.font] = Self.typography.inlineCodeFont
            }
        }
        typingAttributes = attrs
    }

    private func toggleLink(in storage: NSTextStorage, selection: NSRange) {
        if storage.length > 0 {
            let clampedSelection = NSIntersectionRange(selection, NSRange(location: 0, length: storage.length))
            let loc = min(clampedSelection.location, storage.length)
            if markdown.isCode(at: loc) { return }
            if clampedSelection.length > 0 {
                var allLinked = true
                storage.enumerateAttribute(.notepadLink, in: clampedSelection) { value, _, stop in
                    if value == nil { allLinked = false; stop.pointee = true }
                }
                if allLinked {
                    mutateStorageUndoably(in: clampedSelection, newSelection: clampedSelection) { s in
                        s.removeAttribute(.notepadLink, range: clampedSelection)
                        s.removeAttribute(.underlineStyle, range: clampedSelection)
                    }
                    return
                }
                let text = (storage.string as NSString).substring(with: clampedSelection)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = trimmed.lowercased()
                let url = (lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") || lower.hasPrefix("asky://"))
                    ? trimmed
                    : "url"
                mutateStorageUndoably(in: clampedSelection, newSelection: clampedSelection) { s in
                    s.addAttribute(.notepadLink, value: url, range: clampedSelection)
                }
                return
            }
            // Collapsed caret on an existing link: clear it cleanly!
            let probe = loc < storage.length && storage.attribute(.notepadLink, at: loc, effectiveRange: nil) != nil
                ? loc
                : (loc > 0 && storage.attribute(.notepadLink, at: loc - 1, effectiveRange: nil) != nil ? loc - 1 : nil)
            if let probe {
                var run = NSRange()
                _ = storage.attribute(.notepadLink, at: probe, longestEffectiveRange: &run,
                                      in: NSRange(location: 0, length: storage.length))
                mutateStorageUndoably(in: run, newSelection: selection) { s in
                    s.removeAttribute(.notepadLink, range: run)
                    s.removeAttribute(.underlineStyle, range: run)
                }
                return
            }
        }
    }

    private func toggleBlockHeading(level: Int, cycle: Bool, in storage: NSTextStorage, selection: NSRange) {
        let nsText = storage.string as NSString
        let onEmptyTrailingLine = storage.length == 0 ||
            (selection.length == 0 && selection.location == storage.length && nsText.character(at: storage.length - 1) == 10)
        if onEmptyTrailingLine {
            let current = (typingAttributes[.notepadBlock] as? NotepadBlockStyle)?.headingLevel
            let target: NotepadBlockStyle
            if cycle {
                if let current { target = current >= 3 ? .body : NotepadBlockStyle(.heading(level: current + 1)) }
                else { target = NotepadBlockStyle(.heading(level: 1)) }
            } else {
                target = current == level ? .body : NotepadBlockStyle(.heading(level: level))
            }
            applyPendingBlockStyle(target)
            return
        }

        let touched = touchedParagraphRanges(for: selection, in: storage)
        guard !touched.isEmpty else { return }
        let styles = touched.map { markdown.blockStyle(at: $0.location, in: storage) }
        if styles.allSatisfy(\.isCodeBlock) { return }

        let target: NotepadBlockStyle
        if cycle {
            let levels = styles.map(\.headingLevel)
            if let first = levels.first, let lvl = first, levels.allSatisfy({ $0 == lvl }) {
                target = lvl >= 3 ? .body : NotepadBlockStyle(.heading(level: lvl + 1))
            } else {
                target = NotepadBlockStyle(.heading(level: 1))
            }
        } else {
            target = styles.allSatisfy({ $0.headingLevel == level }) ? .body : NotepadBlockStyle(.heading(level: level))
        }

        let fullRange = NSRange(location: touched.first!.location, length: NSMaxRange(touched.last!) - touched.first!.location)
        // Ordered numbers are drawn decorations, not characters. Materialize
        // them as title text when promoting list items, preserving the selection.
        var start = selection.location
        var end = NSMaxRange(selection)
        var prefixes: [(Int, String)] = []
        for (range, style) in zip(touched, styles) {
            guard case let .ordered(_, number) = style.kind else { continue }
            let prefix = "\(number). "
            prefixes.append((range.location, prefix))
            if range.location <= selection.location { start += prefix.utf16.count }
            if range.location <= NSMaxRange(selection) { end += prefix.utf16.count }
        }
        let newSelection = NSRange(location: start, length: end - start)
        mutateStorageUndoably(in: fullRange, newSelection: newSelection) { s in
            s.addAttribute(.notepadBlock, value: target, range: fullRange)
            for (offset, prefix) in prefixes.reversed() {
                s.insert(NSAttributedString(string: prefix, attributes: [.notepadBlock: target]), at: offset)
            }
            renumberOrderedLists(in: s)
        }
    }

    private func toggleList(target: NotepadBlockStyle.Kind, in storage: NSTextStorage, selection: NSRange) {
        let nsText = storage.string as NSString
        let onEmptyTrailingLine = storage.length == 0 ||
            (selection.length == 0 && selection.location == storage.length && nsText.character(at: storage.length - 1) == 10)
        if onEmptyTrailingLine {
            let current = typingAttributes[.notepadBlock] as? NotepadBlockStyle
            let matches: Bool = switch (current?.kind, target) {
            case (.bullet?, .bullet), (.ordered?, .ordered), (.task?, .task): true
            default: false
            }
            let next = matches ? NotepadBlockStyle.body : NotepadBlockStyle(target)
            applyPendingBlockStyle(next)
            return
        }

        let touched = touchedParagraphRanges(for: selection, in: storage)
        guard !touched.isEmpty else { return }
        let styles = touched.map { markdown.blockStyle(at: $0.location, in: storage) }
        if styles.allSatisfy(\.isCodeBlock) { return }

        let allMatch = styles.allSatisfy { style in
            switch (style.kind, target) {
            case (.bullet, .bullet), (.ordered, .ordered), (.task, .task): true
            default: false
            }
        }

        let fullRange = NSRange(location: touched.first!.location, length: NSMaxRange(touched.last!) - touched.first!.location)
        mutateStorageUndoably(in: fullRange, newSelection: selection) { s in
            for (range, existing) in zip(touched, styles) {
                let level = existing.listLevel ?? 0
                let next: NotepadBlockStyle
                if allMatch {
                    next = .body
                } else {
                    switch target {
                    case .bullet: next = NotepadBlockStyle(.bullet(level: level))
                    case .ordered: next = NotepadBlockStyle(.ordered(level: level, number: 1))
                    case .task: next = NotepadBlockStyle(.task(level: level, checked: false))
                    default: next = .body
                    }
                }
                s.addAttribute(.notepadBlock, value: next, range: range)
            }
            renumberOrderedLists(in: s)
        }
    }

    private func toggleCodeBlock(in storage: NSTextStorage, selection: NSRange) {
        let nsText = storage.string as NSString
        let onEmptyTrailingLine = storage.length == 0 ||
            (selection.length == 0 && selection.location == storage.length && nsText.character(at: storage.length - 1) == 10)
        if onEmptyTrailingLine {
            let isCode = (typingAttributes[.notepadBlock] as? NotepadBlockStyle)?.isCodeBlock == true
            let next = isCode ? NotepadBlockStyle.body : NotepadBlockStyle(.codeBlock(id: UUID().uuidString, language: nil))
            applyPendingBlockStyle(next)
            return
        }

        let touched = touchedParagraphRanges(for: selection, in: storage)
        guard !touched.isEmpty else { return }
        let styles = touched.map { markdown.blockStyle(at: $0.location, in: storage) }
        let allCode = styles.allSatisfy(\.isCodeBlock)

        let fullRange: NSRange
        if allCode, let id = styles.first?.codeBlockID, let block = markdown.blocks.first(where: { $0.id == id }) {
            let firstLine = nsText.lineRange(for: NSRange(location: block.range.location, length: 0))
            let lastProbe = max(block.range.location, NSMaxRange(block.range) - (block.range.length > 0 ? 1 : 0))
            let lastLine = nsText.lineRange(for: NSRange(location: min(lastProbe, storage.length - 1), length: 0))
            fullRange = NSRange(location: firstLine.location, length: NSMaxRange(lastLine) - firstLine.location)
        } else {
            fullRange = NSRange(location: touched.first!.location, length: NSMaxRange(touched.last!) - touched.first!.location)
        }

        let target = allCode ? NotepadBlockStyle.body : NotepadBlockStyle(.codeBlock(id: UUID().uuidString, language: nil))
        mutateStorageUndoably(in: fullRange, newSelection: selection) { s in
            s.addAttribute(.notepadBlock, value: target, range: fullRange)
            if !allCode {
                for key in [NSAttributedString.Key.notepadBold, .notepadItalic, .strikethroughStyle,
                            .notepadInlineCode, .notepadLink, .underlineStyle, .obliqueness] {
                    s.removeAttribute(key, range: fullRange)
                }
            }
            renumberOrderedLists(in: s)
        }
    }

}
