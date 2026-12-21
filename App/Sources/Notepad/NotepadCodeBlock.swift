import AppKit
import ToolService

/// Ranges refer to the original Markdown, including any fence metadata after the language.
struct NotepadCodeBlock: Equatable {
    static let headerHeight: CGFloat = 34
    static let inset: CGFloat = 26
    let start: Int
    let token: NSRange
    let language: SyntaxLanguage?
    let label: String
    let body: NSRange
    let hasMetadata: Bool

    init(text: NSString, opening: NSRange, content: NSRange, closed: Bool) {
        start = opening.location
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
        if closed {
            if end > content.location, text.character(at: end - 1) == 10 { end -= 1 }
            if end > content.location, text.character(at: end - 1) == 13 { end -= 1 }
        }
        body = NSRange(location: content.location, length: end - content.location)
    }

    /// Inspect a bounded prefix. Ambiguous snippets still get strings, calls and numbers.
    static func automaticLanguage(for code: String) -> SyntaxLanguage {
        let sample = String(code.prefix(2048)).trimmingCharacters(in: .whitespacesAndNewlines)
        if sample.hasPrefix("#!"), let language = SyntaxLanguage(url: URL(fileURLWithPath: "/snippet"), text: sample) {
            return language
        }
        if sample.hasPrefix("<?php") { return .php }
        if sample.hasPrefix("<") { return .html }
        if sample.hasPrefix("{") || sample.hasPrefix("[") { return .json }
        for line in sample.split(whereSeparator: \.isNewline).prefix(16) {
            let s = line.trimmingCharacters(in: .whitespaces)
            let first = s.prefix { !$0.isWhitespace && $0 != "(" }
            switch first {
            case "func" where sample.hasPrefix("package "): return .go
            case "func", "guard", "protocol", "extension", "struct", "let": return .swift
            case "import" where s.hasPrefix("import Swift") || s.hasPrefix("import Foundation"): return .swift
            case "#include", "printf", "int": return .c
            case "def", "from", "print", "#": return .python
            case "import" where !s.contains(" from "): return .python
            case "fn", "impl", "pub", "use": return .rust
            case "package" where s == "package main": return .go
            case "echo", "source", "cd": return .shell
            case "export" where s.split(whereSeparator: \.isWhitespace).dropFirst().first?.contains("=") == true:
                return .shell
            case "const", "function", "interface", "export": return .typescript
            default:
                if ["SELECT", "INSERT", "UPDATE", "DELETE", "CREATE", "WITH"].contains(first.uppercased()) { return .sql }
            }
        }
        return .typescript
    }
}

extension NotepadTextView {
    func setLanguage(_ language: SyntaxLanguage?, for block: NotepadCodeBlock) {
        guard isEditable, !hasMarkedText(), markdown.blocks.contains(block),
              block.language != language || (language == nil && block.label != "Auto") else { return }
        let name = language?.displayName.lowercased() ?? (block.hasMetadata ? "auto" : "")
        let range = block.token
        let selection = selectedRange()
        func shifted(_ index: Int) -> Int {
            if index < range.location { return index }
            return max(index, NSMaxRange(range)) + name.utf16.count - range.length
        }
        breakUndoCoalescing()
        insertText(name, replacementRange: range)
        breakUndoCoalescing()
        let start = shifted(selection.location)
        setSelectedRange(NSRange(location: start, length: shifted(NSMaxRange(selection)) - start))
    }

    func copyCode(_ block: NotepadCodeBlock, to board: NSPasteboard) -> Bool {
        guard !hasMarkedText(), markdown.blocks.contains(block), block.body.length > 0, NSMaxRange(block.body) <= string.utf16.count else { return false }
        let code = (string as NSString).substring(with: block.body)
        board.clearContents()
        return board.setString(code, forType: .string)
    }
}
