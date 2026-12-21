import AppKit
import Theme
import ToolService

/// Native controls live in the editor's coordinate system, outside the Markdown.
@MainActor
final class NotepadBlockControls {
    private enum Key: Hashable {
        case heading(Int), language(Int), copy(Int)
    }

    private var buttons: [Key: Button] = [:]

    func layout(in editor: NotepadTextView) {
        guard let layout = editor.layoutManager, let container = editor.textContainer,
              let storage = editor.textStorage, !editor.hasMarkedText() else { return }
        let origin = editor.textContainerOrigin
        let viewport = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let left = origin.x + container.lineFragmentPadding
        let right = origin.x + container.containerSize.width - container.lineFragmentPadding
        var unused = Set(buttons.keys)

        func line(at index: Int) -> NSRect? {
            guard NSLocationInRange(index, visible), index < storage.length,
                  storage.attribute(.notepadHidden, at: index, effectiveRange: nil) == nil else { return nil }
            let glyph = layout.glyphIndexForCharacter(at: index)
            return layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
        }

        func button(_ key: Key, frame: NSRect, label: String, symbol: String, size: CGFloat, tint: ThemeColor) -> Button {
            unused.remove(key)
            let control = buttons[key] ?? Button()
            if control.superview == nil {
                editor.addSubview(control)
                buttons[key] = control
            }
            if control.frame != frame { control.frame = frame }
            control.setAccessibilityLabel(label)
            control.toolTip = label
            control.contentTintColor = tint.nsColor(for: editor.editorScheme)
            control.setSymbol(symbol, size: size)
            return control
        }

        for section in editor.markdown.sections where section.body.length > 0 {
            let index = section.heading.location
            guard let heading = line(at: index) else { continue }
            let frame = NSRect(x: left - 20, y: round(heading.midY) - 11, width: 16, height: 22)
            let toggle = button(.heading(index), frame: frame,
                                label: section.collapsed ? L10n.text("展开标题", table: .notepad) : L10n.text("折叠标题", table: .notepad),
                                symbol: section.collapsed ? "arrowtriangle.right.fill" : "arrowtriangle.down.fill",
                                size: 24, tint: .kTextSubtlest)
            toggle.invoke = { [weak editor] _ in
                guard let editor else { return }
                editor.markdown.toggleSection(at: index, in: editor)
            }
        }
        for block in editor.markdown.blocks {
            guard let header = line(at: block.start),
                  storage.attribute(.foregroundColor, at: block.start, effectiveRange: nil) as? NSColor == .clear else { continue }
            let copyFrame = NSRect(x: right - 32, y: round(header.minY) + 4, width: 24, height: 24)
            let copy = button(.copy(block.start), frame: copyFrame, label: L10n.text("复制代码"),
                              symbol: "clipboard", size: 14, tint: .kTextSubtle)
            copy.invoke = { [weak editor] sender in
                if editor?.copyCode(block, to: .general) == true { sender.showCopied() }
            }
            let font = NSFont.systemFont(ofSize: 13, weight: .medium)
            let text = NSAttributedString(string: block.label, attributes: [.font: font, .foregroundColor: editor.editorTextColor])
            let width = min(150, ceil(text.size().width) + 30)
            let frame = NSRect(x: copyFrame.minX - 5 - width, y: copyFrame.minY, width: width, height: 24)
            let language = button(.language(block.start), frame: frame, label: block.label,
                                  symbol: "chevron.down", size: 9, tint: .kTextSubtle)
            if language.imagePosition != .imageTrailing { language.imagePosition = .imageTrailing }
            if language.attributedTitle != text { language.attributedTitle = text }
            language.invoke = { [weak editor] sender in
                guard let editor, !editor.hasMarkedText() else { return }
                sender.chooseLanguage(for: block, in: editor)
            }
        }
        for key in unused { buttons.removeValue(forKey: key)?.removeFromSuperview() }
    }

    private final class Button: NSButton {
        var invoke: ((Button) -> Void)?
        private var choose: ((SyntaxLanguage?) -> Void)?
        private var symbol = ""
        override var acceptsFirstResponder: Bool { false }

        init() {
            super.init(frame: .zero)
            isBordered = false
            imagePosition = .imageOnly
            title = ""
            (cell as? NSButtonCell)?.highlightsBy = []
            target = self
            action = #selector(run)
            wantsLayer = true
            layer?.cornerRadius = 5
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { nil }
        @objc private func run() { invoke?(self) }

        override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor }
        override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }

        func setSymbol(_ name: String, size: CGFloat) {
            guard symbol != name, !(name == "clipboard" && symbol == "checkmark") else { return }
            symbol = name
            if name == "arrowtriangle.right.fill" || name == "arrowtriangle.down.fill" {
                // Only the center 8 pt of MingCute's 24 pt canvas contains the triangle.
                imageScaling = .scaleNone
                image = MingCute.image(name, size: size)
                return
            }
            image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .semibold))
        }

        func showCopied() {
            setSymbol("checkmark", size: 14)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.symbol = ""
                self?.setSymbol("clipboard", size: 14)
            }
        }

        func chooseLanguage(for block: NotepadCodeBlock, in editor: NotepadTextView) {
            let menu = NSMenu()
            let languages = SyntaxLanguage.allCases.sorted { $0.displayName < $1.displayName }
            for language in [nil] + languages.map(Optional.some) {
                let item = menu.addItem(withTitle: language?.displayName ?? "Auto", action: #selector(selectLanguage(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = language?.rawValue
                if block.label == item.title { item.state = .on }
                if language == nil { menu.addItem(.separator()) }
            }
            choose = { [weak editor] in editor?.setLanguage($0, for: block) }
            defer { choose = nil }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY), in: self)
        }

        @objc private func selectLanguage(_ item: NSMenuItem) {
            choose?((item.representedObject as? String).flatMap(SyntaxLanguage.init(rawValue:)))
        }
    }
}
