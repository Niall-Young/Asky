import AppKit
import SwiftUI
import LocalStore

/// TextKit reserves a single, atomic glyph. The hosted chip supplies its interactive content.
final class ComposerCapabilityCell: NSTextAttachmentCell {
    let capability: MessageCapabilityTag
    let width: CGFloat

    init(_ tag: MessageCapabilityTag) {
        self.capability = tag
        width = ComposerCapabilityTagChip.width(for: tag)
        super.init(textCell: "")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    override func cellSize() -> NSSize { NSSize(width: width + 6, height: 20) }
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -5) }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
}

/// Track the entire glyph, including the area revealed for the remove button.
final class ComposerCapabilityTagView: NSHostingView<ComposerCapabilityTagChip> {
    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        rootView.hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        rootView.hovering = false
    }
}

/// The editor owns the attachment glyphs. The model receives positions relative to plain text.
@MainActor
final class ComposerCapabilityEditor {
    weak var editor: ComposerTextView?

    var text: String? { editor?.string }

    var isComposing: Bool { editor?.composing == true }

    @discardableResult
    func accept(_ tag: MessageCapabilityTag, explicitStart: Int? = nil) -> Bool {
        guard let editor, !editor.composing else { return false }
        let text = editor.string
        let selection = editor.selectedRange()
        guard selection.fits(in: text.utf16.count),
              let match = ComposerMentionMatch.detect(in: text, selection: selection, explicitStart: explicitStart)
        else { return false }
        let range = NSRange(match.replacementRange, in: text)
        let alreadyPresent = editor.capabilities.contains { $0.cell.capability.id == tag.id }
        return editor.replaceCapability(in: range, with: alreadyPresent ? nil : tag)
    }
}

extension ComposerTextView {
    var capabilities: [(cell: ComposerCapabilityCell, range: NSRange)] {
        guard let storage = textStorage, storage.containsAttachments else { return [] }
        var result: [(ComposerCapabilityCell, NSRange)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? ComposerCapabilityCell {
                result.append((cell, range))
            }
        }
        return result
    }

    func token(_ tag: MessageCapabilityTag) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = ComposerCapabilityCell(tag)
        let token = NSMutableAttributedString(attachment: attachment)
        token.addAttributes(baseAttributes(), range: NSRange(location: 0, length: token.length))
        return token
    }

    @discardableResult
    func replaceCapability(in range: NSRange, with tag: MessageCapabilityTag?) -> Bool {
        guard !composing, let storage = textStorage, range.fits(in: storage.length) else { return false }
        let replacement = tag.map(token) ?? NSAttributedString(string: "")
        guard shouldChangeText(in: range, replacementString: replacement.string),
              range.fits(in: storage.length) else { return false }
        storage.replaceCharacters(in: range, with: replacement)
        let caret = min(range.location + replacement.length, (string as NSString).length)
        setSelectedRange(NSRange(location: caret, length: 0))
        didChangeText()
        scrollRangeToVisible(selectedRange())
        window?.makeFirstResponder(self)
        return true
    }

    func syncCapabilityChips() {
        guard !chipViews.isEmpty || textStorage?.containsAttachments == true else { return }
        chipEntries = capabilities
        let ids = Set(chipEntries.map { ObjectIdentifier($0.cell) })
        for (id, view) in chipViews where !ids.contains(id) {
            view.removeFromSuperview()
            chipViews[id] = nil
        }
        for (cell, _) in chipEntries where chipViews[ObjectIdentifier(cell)] == nil {
            let chip = ComposerCapabilityTagChip(tag: cell.capability) { [weak self, weak cell] in
                guard let self, let entry = self.capabilities.first(where: { $0.cell === cell }) else { return }
                self.replaceCapability(in: entry.range, with: nil)
            }
            let view = ComposerCapabilityTagView(rootView: chip)
            view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                               owner: view, userInfo: nil))
            view.setAccessibilityIdentifier("composer-capability-tag")
            chipViews[ObjectIdentifier(cell)] = view
            addSubview(view)
        }
        needsLayout = true
    }

    func layoutCapabilityChips() {
        guard !chipEntries.isEmpty, let layoutManager, let storage = textStorage else { return }
        for (cell, range) in chipEntries {
            guard let view = chipViews[ObjectIdentifier(cell)], range.length > 0,
                  range.fits(in: storage.length) else { continue }
            let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
            guard glyph < layoutManager.numberOfGlyphs else { continue }
            if isCompact, let textContainer {
                let visible = layoutManager.glyphRange(for: textContainer)
                let truncated = layoutManager.truncatedGlyphRange(inLineFragmentForGlyphAt: 0)
                view.isHidden = !NSLocationInRange(glyph, visible) || NSLocationInRange(glyph, truncated)
                if view.isHidden { continue }
            } else {
                view.isHidden = false
            }
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let point = layoutManager.location(forGlyphAt: glyph)
            let target = NSRect(x: round(textContainerOrigin.x + line.minX + point.x + 2),
                                y: round(textContainerOrigin.y + line.minY),
                                width: cell.width, height: ComposerCapabilityTagChip.height)
            if view.frame != target { view.frame = target }
        }
    }
}
