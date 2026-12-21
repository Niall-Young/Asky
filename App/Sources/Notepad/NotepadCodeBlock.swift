import AppKit
import ToolService

extension NSRange {
    func fitsNotepadLength(_ count: Int) -> Bool {
        location >= 0 && location <= count && length >= 0 && length <= count - location
    }
}

/// Ranges refer to the original Markdown, including any fence metadata after the language.
struct NotepadCodeBlock: Equatable {
    static let headerHeight: CGFloat = 34
    static let inset: CGFloat = 14
    let start: Int
    let opening: NSRange
    let closing: NSRange?
    let token: NSRange
    let language: SyntaxLanguage?
    let label: String
    let body: NSRange
    let hasMetadata: Bool

    init(text: NSString, opening: NSRange, content: NSRange, closing: NSRange?) {
        start = opening.location
        self.opening = opening
        self.closing = closing
        let line = text.substring(with: opening)
        let fence = line.drop(while: { $0 == " " || $0 == "\t" })
        let info = fence.drop(while: { $0 == fence.first }).drop(while: { $0 == " " || $0 == "\t" })
        let name = info.prefix { !$0.isWhitespace && $0 != "{" }
        token = NSRange(location: start + line.utf16.count - info.utf16.count, length: name.utf16.count)
        hasMetadata = info.dropFirst(name.count).contains { !$0.isWhitespace }
        language = SyntaxLanguage(fenceLanguage: String(name))
        label = language?.displayName ?? (name.isEmpty || name.lowercased() == "auto" ? "Auto" : String(name))
        // Exclude only the line break required by the closing fence.
        var end = NSMaxRange(content)
        if closing != nil {
            if end > content.location, text.character(at: end - 1) == 10 { end -= 1 }
            if end > content.location, text.character(at: end - 1) == 13 { end -= 1 }
        }
        body = NSRange(location: content.location, length: end - content.location)
    }

    func fits(in text: NSString) -> Bool {
        opening.fitsNotepadLength(text.length) && body.fitsNotepadLength(text.length)
            && token.fitsNotepadLength(text.length)
            && (closing.map { $0.length > 0 && $0.fitsNotepadLength(text.length) } ?? true)
    }

    /// Full UTF-16 range covering opening fence, body, and closing fence (preserving any line break after a non-empty closing fence).
    func unwrapRange(in text: NSString) -> NSRange {
        guard let closing else {
            return NSRange(location: opening.location, length: max(0, NSMaxRange(body) - opening.location))
        }
        var end = NSMaxRange(closing)
        if body.length > 0 {
            if end > closing.location, text.character(at: end - 1) == 10 { end -= 1 }
            if end > closing.location, text.character(at: end - 1) == 13 { end -= 1 }
        }
        return NSRange(location: opening.location, length: max(0, end - opening.location))
    }

    /// Inspect a bounded prefix. Plain prose without recognizable syntax stays uncolored.
    static func automaticLanguage(for code: String) -> SyntaxLanguage? {
        let sample = String(code.prefix(2048)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return nil }
        if sample.hasPrefix("#!"), let language = SyntaxLanguage(url: URL(fileURLWithPath: "/snippet"), text: sample) {
            return language
        }
        if sample.hasPrefix("<?php") { return .php }
        if sample.hasPrefix("<!DOCTYPE") || sample.hasPrefix("<html") || sample.hasPrefix("<div")
            || sample.hasPrefix("<svg") || sample.hasPrefix("<?xml") {
            return .html
        }
        if (sample.hasPrefix("{") && sample.hasSuffix("}")) || (sample.hasPrefix("[") && sample.hasSuffix("]")) {
            return .json
        }
        for line in sample.split(whereSeparator: \.isNewline).prefix(16) {
            let s = line.trimmingCharacters(in: .whitespaces)
            let first = s.prefix { !$0.isWhitespace && $0 != "(" }
            switch first {
            case "func" where sample.hasPrefix("package "): return .go
            case "func", "guard", "protocol", "extension", "struct", "actor": return .swift
            case "let" where s.contains("=") || s.contains(":"): return .swift
            case "import" where s.hasPrefix("import Swift") || s.hasPrefix("import Foundation") || s.hasPrefix("import AppKit"):
                return .swift
            case "#include", "#define": return .c
            case "printf" where s.hasPrefix("printf("): return .c
            case "int" where s.contains("(") || s.contains("=") || s.hasSuffix(";"): return .c
            case "def", "elif": return .python
            case "from" where s.contains(" import "): return .python
            case "print" where s.hasPrefix("print("): return .python
            case "import" where !s.contains(" from ") && !s.contains("{"): return .python
            case "fn", "impl", "pub", "use": return .rust
            case "package" where s == "package main": return .go
            case "echo", "source", "cd": return .shell
            case "export" where s.split(whereSeparator: \.isWhitespace).dropFirst().first?.contains("=") == true:
                return .shell
            case "const", "function", "interface", "export": return .typescript
            case "import" where s.contains(" from "): return .typescript
            case "class" where s.contains("{") || s.contains(":"): return s.contains("{") ? .typescript : .python
            default:
                if ["SELECT", "INSERT", "UPDATE", "DELETE", "CREATE", "WITH"].contains(first.uppercased()),
                   s.split(whereSeparator: \.isWhitespace).count >= 2 {
                    return .sql
                }
            }
        }
        return nil
    }
}

extension NotepadTextView {
    func setLanguage(_ language: SyntaxLanguage?, for block: NotepadCodeBlock) {
        guard isEditable, !hasMarkedText(),
              let current = markdown.blocks.first(where: { $0.start == block.start && $0.token == block.token }),
              current.language != language || (language == nil && current.label != "Auto") else { return }
        let name = language?.displayName.lowercased() ?? (current.hasMetadata ? "auto" : "")
        let range = current.token
        let selection = selectedRange()
        let text = string as NSString
        guard current.fits(in: text), selection.fitsNotepadLength(text.length) else { return }
        func shifted(_ index: Int) -> Int {
            if index < range.location { return index }
            return max(index, NSMaxRange(range)) + name.utf16.count - range.length
        }
        breakUndoCoalescing()
        insertText(name, replacementRange: range)
        breakUndoCoalescing()
        let start = shifted(selection.location)
        setClampedSelection(NSRange(location: start, length: shifted(NSMaxRange(selection)) - start))
    }

    func copyCode(_ block: NotepadCodeBlock, to board: NSPasteboard) -> Bool {
        guard !hasMarkedText(),
              let current = markdown.blocks.first(where: { $0.start == block.start }),
              current.body.length > 0, NSMaxRange(current.body) <= string.utf16.count else { return false }
        let code = (string as NSString).substring(with: current.body)
        board.clearContents()
        return board.setString(code, forType: .string)
    }
}
