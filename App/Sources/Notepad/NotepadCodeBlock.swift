import AppKit
import ToolService

extension NSRange {
    func fitsNotepadLength(_ count: Int) -> Bool {
        location >= 0 && location <= count && length >= 0 && length <= count - location
    }
}

/// Describes a semantic code block inside `NSTextStorage`.
/// Code block paragraphs contain only literal code text — no hidden fence lines exist in storage.
struct NotepadCodeBlock: Equatable {
    static let headerHeight: CGFloat = 34
    static let inset: CGFloat = 14

    let id: String
    let range: NSRange
    let rawLanguage: String?
    let language: SyntaxLanguage?
    let label: String

    var start: Int { range.location }
    var body: NSRange { range }

    init(id: String, range: NSRange, rawLanguage: String?) {
        self.id = id
        self.range = range
        let cleaned = rawLanguage?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (cleaned?.isEmpty == false && cleaned?.lowercased() != "auto") ? cleaned : nil
        self.rawLanguage = normalized
        self.language = normalized.flatMap(SyntaxLanguage.init(fenceLanguage:))
        self.label = language?.displayName ?? normalized ?? "Auto"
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
              let current = markdown.blocks.first(where: { $0.id == block.id }) else { return }
        let newRaw = language?.displayName.lowercased()
        guard current.rawLanguage != newRaw else { return }
        applyCodeBlockLanguage(newRaw, forBlockID: current.id)
    }

    func copyCode(_ block: NotepadCodeBlock, to board: NSPasteboard) -> Bool {
        guard !hasMarkedText(),
              let current = markdown.blocks.first(where: { $0.id == block.id }),
              let storage = textStorage,
              current.range.fitsNotepadLength(storage.length) else { return false }
        let code = (storage.string as NSString).substring(with: current.range)
        guard !code.isEmpty else { return false }
        board.clearContents()
        return board.setString(code, forType: .string)
    }
}
