import AppKit
import Carbon.HIToolbox
import Contracts
import SwiftUI
import Theme

/// Inline snippet editing actions shared by the editor toolbar and keyboard shortcuts.
enum SnippetFormatAction: String, CaseIterable {
    case bold, italic, underline, strikethrough, link, clear

    var titleKey: String {
        switch self {
        case .bold: "加粗"
        case .italic: "斜体"
        case .underline: "下划线"
        case .strikethrough: "删除线"
        case .link: "插入链接"
        case .clear: "清除格式"
        }
    }

    var title: String {
        L10n.text(titleKey, table: .snippets)
    }

    var shortcut: LauncherActionShortcut {
        switch self {
        case .bold: .init(code: UInt32(kVK_ANSI_B), modifiers: UInt32(cmdKey), label: "⌘ B")
        case .italic: .init(code: UInt32(kVK_ANSI_I), modifiers: UInt32(cmdKey), label: "⌘ I")
        case .underline: .init(code: UInt32(kVK_ANSI_U), modifiers: UInt32(cmdKey), label: "⌘ U")
        case .strikethrough: .init(code: UInt32(kVK_ANSI_X), modifiers: UInt32(cmdKey | shiftKey), label: "⇧⌘ X")
        case .link: .init(code: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey), label: "⌘ K")
        case .clear: .init(code: UInt32(kVK_ANSI_T), modifiers: UInt32(cmdKey | optionKey), label: "⌥⌘ T")
        }
    }

    static func action(for event: NSEvent) -> SnippetFormatAction? {
        allCases.first { $0.shortcut.matches(event) }
    }
}

/// Converts between NSTextView rich-text attributes and persisted snippet style runs.
@MainActor
enum RichTextFormatting {
    static let baseFont = NSFont.systemFont(ofSize: 14)

    static func colorScheme(for view: NSView) -> ColorScheme {
        view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    static func font(for style: SnippetTextStyle) -> NSFont {
        var traits = baseFont.fontDescriptor.symbolicTraits
        if style.bold { traits.insert(.bold) }
        if style.italic { traits.insert(.italic) }
        guard traits != baseFont.fontDescriptor.symbolicTraits,
              let font = NSFont(descriptor: baseFont.fontDescriptor.withSymbolicTraits(traits), size: baseFont.pointSize) else {
            return baseFont
        }
        return font
    }

    static func style(from attributes: [NSAttributedString.Key: Any]) -> SnippetTextStyle {
        let font = attributes[.font] as? NSFont
        let traits = font?.fontDescriptor.symbolicTraits ?? []
        let underline = (attributes[.underlineStyle] as? Int ?? 0) != 0
        let strikethrough = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
        let link: String?
        if let url = attributes[.link] as? URL {
            link = url.absoluteString
        } else if let string = attributes[.link] as? String, !string.isEmpty {
            link = string
        } else {
            link = nil
        }
        return SnippetTextStyle(
            bold: traits.contains(.bold),
            italic: traits.contains(.italic),
            underline: underline,
            strikethrough: strikethrough,
            link: link
        )
    }

    static func runs(in attributed: NSAttributedString) -> [SnippetTextStyleRun] {
        let length = attributed.length
        guard length > 0 else { return [] }
        var runs: [SnippetTextStyleRun] = []
        attributed.enumerateAttributes(in: NSRange(location: 0, length: length), options: []) { attributes, range, _ in
            let style = style(from: attributes)
            guard !style.isEmpty, range.length > 0 else { return }
            if let last = runs.last, last.style == style, last.location + last.length == range.location {
                runs[runs.count - 1].length += range.length
            } else {
                runs.append(SnippetTextStyleRun(location: range.location, length: range.length, style: style))
            }
        }
        return runs
    }

    static func style(in editor: NSTextView) -> SnippetTextStyle {
        let selection = editor.selectedRange()
        if selection.length > 0, let storage = editor.textStorage, storage.length > 0 {
            let location = min(selection.location, storage.length - 1)
            return style(from: storage.attributes(at: location, effectiveRange: nil))
        }
        if !editor.typingAttributes.isEmpty {
            return style(from: editor.typingAttributes)
        }
        if let storage = editor.textStorage, storage.length > 0 {
            let location = min(selection.location, storage.length - 1)
            return style(from: storage.attributes(at: location, effectiveRange: nil))
        }
        return SnippetTextStyle()
    }

    static func baseAttributes(from editor: NSTextView) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [.font: baseFont]
        if let paragraph = editor.defaultParagraphStyle ?? editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle {
            attributes[.paragraphStyle] = paragraph
        }
        return attributes
    }

    static func typingAttributes(
        for style: SnippetTextStyle,
        base: [NSAttributedString.Key: Any],
        scheme: ColorScheme
    ) -> [NSAttributedString.Key: Any] {
        var attributes = base
        attributes[.font] = font(for: style)
        if style.underline {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        } else {
            attributes.removeValue(forKey: .underlineStyle)
        }
        if style.strikethrough {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        } else {
            attributes.removeValue(forKey: .strikethroughStyle)
        }
        if let link = style.link, !link.isEmpty, let url = URL(string: link) {
            attributes[.link] = url
            attributes[.foregroundColor] = ThemeColor.kTextLink.nsColor(for: scheme)
        } else {
            attributes.removeValue(forKey: .link)
            attributes[.foregroundColor] = ThemeColor.kText.nsColor(for: scheme)
        }
        return attributes
    }

    static func apply(runs: [SnippetTextStyleRun], to storage: NSTextStorage, scheme: ColorScheme) {
        let totalLength = storage.length
        guard totalLength > 0 else { return }
        storage.beginEditing()
        for run in runs where !run.style.isEmpty {
            let location = max(0, min(totalLength, run.location))
            let range = NSRange(location: location, length: max(0, min(run.length, totalLength - location)))
            guard range.length > 0 else { continue }
            applyStyle(run.style, to: storage, range: range, scheme: scheme)
        }
        storage.endEditing()
    }

    static func applyStyle(_ style: SnippetTextStyle, to storage: NSTextStorage, range: NSRange, scheme: ColorScheme) {
        guard range.length > 0, range.location >= 0, range.location + range.length <= storage.length else { return }
        let linkColor = ThemeColor.kTextLink.nsColor(for: scheme)
        let baseColor = ThemeColor.kText.nsColor(for: scheme)
        storage.addAttributes([
            .font: font(for: style),
            .foregroundColor: style.link == nil ? baseColor : linkColor
        ], range: range)
        if style.underline {
            storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        } else {
            storage.removeAttribute(.underlineStyle, range: range)
        }
        if style.strikethrough {
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        } else {
            storage.removeAttribute(.strikethroughStyle, range: range)
        }
        if let link = style.link, !link.isEmpty, let url = URL(string: link) {
            storage.addAttribute(.link, value: url, range: range)
        } else {
            storage.removeAttribute(.link, range: range)
        }
    }

    /// Only the IME underline is transient. Preserve all other attributes and
    /// restore an intentional underline for the next keystroke as well.
    static func restoreUnderline(_ enabled: Bool, in editor: NSTextView, storage: NSTextStorage, range: NSRange) {
        guard range.location <= storage.length, range.length <= storage.length - range.location else { return }
        if enabled {
            storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            editor.typingAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        } else {
            storage.removeAttribute(.underlineStyle, range: range)
            editor.typingAttributes.removeValue(forKey: .underlineStyle)
        }
    }

    static func perform(_ action: SnippetFormatAction, in editor: NSTextView, scheme: ColorScheme) {
        if editor.hasMarkedText() { editor.unmarkText() }
        switch action {
        case .bold, .italic, .underline, .strikethrough:
            toggle(action, in: editor, scheme: scheme)
        case .link:
            requestLink(in: editor, scheme: scheme)
        case .clear:
            clear(in: editor, scheme: scheme)
        }
    }

    private static func toggle(_ action: SnippetFormatAction, in editor: NSTextView, scheme: ColorScheme) {
        guard let storage = editor.textStorage else { return }
        let selection = editor.selectedRange()
        let base = baseAttributes(from: editor)
        if selection.length == 0 {
            var style = style(in: editor)
            toggle(action, in: &style, enable: !isActive(action, in: style))
            editor.typingAttributes = typingAttributes(for: style, base: base, scheme: scheme)
            return
        }
        guard storage.length > 0 else { return }
        let target = NSIntersectionRange(selection, NSRange(location: 0, length: storage.length))
        guard target.length > 0 else { return }
        var entries: [(NSRange, SnippetTextStyle)] = []
        storage.enumerateAttributes(in: target, options: []) { attributes, range, _ in
            entries.append((range, style(from: attributes)))
        }
        let allActive = !entries.isEmpty && entries.allSatisfy { isActive(action, in: $0.1) }
        let enable = !allActive
        storage.beginEditing()
        for (range, var style) in entries {
            toggle(action, in: &style, enable: enable)
            applyStyle(style, to: storage, range: range, scheme: scheme)
        }
        storage.endEditing()
        editor.typingAttributes = typingAttributes(for: style(in: editor), base: base, scheme: scheme)
        editor.didChangeText()
    }

    private static func clear(in editor: NSTextView, scheme: ColorScheme) {
        guard let storage = editor.textStorage else { return }
        let selection = editor.selectedRange()
        let base = baseAttributes(from: editor)
        if selection.length == 0 {
            editor.typingAttributes = typingAttributes(for: SnippetTextStyle(), base: base, scheme: scheme)
            return
        }
        let target = NSIntersectionRange(selection, NSRange(location: 0, length: storage.length))
        guard target.length > 0 else { return }
        storage.beginEditing()
        applyStyle(SnippetTextStyle(), to: storage, range: target, scheme: scheme)
        storage.endEditing()
        editor.typingAttributes = typingAttributes(for: style(in: editor), base: base, scheme: scheme)
        editor.didChangeText()
    }

    private static func isActive(_ action: SnippetFormatAction, in style: SnippetTextStyle) -> Bool {
        switch action {
        case .bold: style.bold
        case .italic: style.italic
        case .underline: style.underline
        case .strikethrough: style.strikethrough
        case .link: style.link != nil
        case .clear: false
        }
    }

    private static func toggle(_ action: SnippetFormatAction, in style: inout SnippetTextStyle, enable: Bool) {
        switch action {
        case .bold: style.bold = enable
        case .italic: style.italic = enable
        case .underline: style.underline = enable
        case .strikethrough: style.strikethrough = enable
        case .link: if !enable { style.link = nil }
        case .clear: style = SnippetTextStyle()
        }
    }

    private static func requestLink(in editor: NSTextView, scheme: ColorScheme) {
        let rawSelection = editor.selectedRange()
        let nsText = editor.string as NSString
        let selection = NSIntersectionRange(rawSelection, NSRange(location: 0, length: nsText.length))
        let base = baseAttributes(from: editor)
        let currentStyle = style(in: editor)
        let selectedText = selection.length > 0
            ? nsText.substring(with: selection).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        if selection.length > 0, isURLText(selectedText), let url = normalizedURL(selectedText) {
            applyLink(url, in: editor, selection: selection, baseStyle: currentStyle, base: base, scheme: scheme)
            return
        }
        guard let window = editor.window else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("插入链接", table: .snippets)
        alert.informativeText = L10n.text("输入链接地址", table: .snippets)
        let field = NSTextField(string: currentStyle.link ?? "")
        field.placeholderString = "https://example.com"
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        let confirm = alert.addButton(withTitle: L10n.text("确定"))
        confirm.keyEquivalent = "\r"
        let cancel = alert.addButton(withTitle: L10n.text("取消"))
        cancel.keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                defer { window.makeFirstResponder(editor) }
                guard response == .alertFirstButtonReturn else { return }
                let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty {
                    applyLink("", in: editor, selection: selection, baseStyle: currentStyle, base: base, scheme: scheme)
                } else if let url = normalizedURL(raw) {
                    applyLink(url, in: editor, selection: selection, baseStyle: currentStyle, base: base, scheme: scheme)
                }
            }
        }
    }

    private static func applyLink(
        _ url: String,
        in editor: NSTextView,
        selection: NSRange,
        baseStyle: SnippetTextStyle,
        base: [NSAttributedString.Key: Any],
        scheme: ColorScheme
    ) {
        guard let storage = editor.textStorage else { return }
        var linkStyle = baseStyle
        linkStyle.link = url.isEmpty ? nil : url
        if selection.length == 0 {
            editor.typingAttributes = typingAttributes(for: linkStyle, base: base, scheme: scheme)
            return
        }
        let target = NSIntersectionRange(selection, NSRange(location: 0, length: storage.length))
        guard target.length > 0 else { return }
        storage.beginEditing()
        applyStyle(linkStyle, to: storage, range: target, scheme: scheme)
        storage.endEditing()
        editor.typingAttributes = typingAttributes(for: style(in: editor), base: base, scheme: scheme)
        editor.didChangeText()
    }

    private static func isURLText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return text.contains("://") || lower.hasPrefix("mailto:")
    }

    static func normalizedURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil {
            return trimmed
        }
        let candidate = "https://" + trimmed
        if let url = URL(string: candidate), let host = url.host, !host.isEmpty {
            return candidate
        }
        return nil
    }
}
