import AppKit
import QuartzCore
import SwiftUI
import Theme
import ToolService

/// Native controls live in the editor's coordinate system, outside the Markdown.
@MainActor
final class NotepadBlockControls {
    private enum Key: Hashable {
        case heading(Int), language(Int), copy(Int)
    }

    private var controls: [Key: NSView] = [:]
    private enum Header: Equatable {
        case heading(Int, collapsed: Bool)
        case code(Int, label: String, custom: Bool, empty: Bool)
    }
    private var headers: [Header] = []
    private var scheme: ColorScheme?

    func contains(point: NSPoint) -> Bool {
        controls.values.contains { !$0.isHidden && $0.frame.contains(point) }
    }

    var copyPasteboard: NSPasteboard?

    // Reconcile only after a render, never while AppKit is laying out the view tree.
    // An ordinal is stable when text before a block grows or shrinks. Actions look
    // up the current ranges so even an already-open choice menu stays valid.
    func synchronize(in editor: NotepadTextView) {
        guard let storage = editor.textStorage, !editor.hasMarkedText() else { return }
        var next: [Header] = []
        for (ordinal, section) in editor.markdown.sections.enumerated() where section.body.length > 0 {
            let index = section.heading.location
            guard index < storage.length,
                  storage.attribute(.notepadHidden, at: index, effectiveRange: nil) == nil else { continue }
            next.append(.heading(ordinal, collapsed: section.collapsed))
        }
        for (ordinal, block) in editor.markdown.blocks.enumerated() {
            guard block.start < storage.length,
                  storage.attribute(.notepadHidden, at: block.start, effectiveRange: nil) == nil,
                  storage.attribute(.foregroundColor, at: block.start, effectiveRange: nil) as? NSColor == .clear else { continue }
            next.append(.code(ordinal, label: block.label, custom: block.language == nil && block.label != "Auto",
                              empty: block.body.length == 0))
        }
        guard next != headers || scheme != editor.editorScheme else { return }
        headers = next
        scheme = editor.editorScheme
        var unused = Set(controls.keys)

        func reuse<Control: NSView>(_ key: Key, make: () -> Control) -> Control {
            unused.remove(key)
            if let existing = controls[key] as? Control { return existing }
            let control = make()
            control.isHidden = true
            controls[key] = control
            editor.addSubview(control)
            return control
        }

        func button(_ key: Key, label: String, symbol: String, size: CGFloat) -> Button {
            let control = reuse(key) { Button() }
            control.setAccessibilityLabel(label)
            if !control.isShowingCopied { control.toolTip = label }
            control.updateAppearance(scheme: editor.editorScheme, tint: ThemeColor("iconSubtlest"), hoverTint: .kIcon)
            control.setSymbol(symbol, size: size)
            return control
        }

        for header in headers {
            switch header {
            case let .heading(ordinal, collapsed):
                let existed = controls[.heading(ordinal)] != nil
                let toggle = button(.heading(ordinal),
                                    label: collapsed ? L10n.text("展开标题", table: .notepad) : L10n.text("折叠标题", table: .notepad),
                                    symbol: "arrowtriangle.right.fill", size: 18)
                toggle.layer?.cornerRadius = 5
                toggle.setRotation(collapsed ? 0 : .pi / 2, animated: existed)
                toggle.invoke = { [weak editor] _ in
                    guard let editor, editor.markdown.sections.indices.contains(ordinal) else { return }
                    editor.markdown.toggleSection(at: editor.markdown.sections[ordinal].heading.location, in: editor)
                }
            case let .code(ordinal, label, custom, empty):
                let copy = button(.copy(ordinal), label: L10n.text("复制代码"), symbol: "copy", size: 14)
                copy.alphaValue = empty ? 0.45 : 1
                copy.invoke = { [weak editor] sender in
                    guard let editor, editor.markdown.blocks.indices.contains(ordinal) else { return }
                    if editor.copyCode(editor.markdown.blocks[ordinal], to: editor.blockControls.copyPasteboard ?? .general) {
                        sender.showCopied()
                    }
                }
                let choice = LanguageChoice(editor: editor, ordinal: ordinal, label: label,
                                            custom: custom, scheme: editor.editorScheme)
                let language: LanguageHost = reuse(.language(ordinal)) {
                    let host = LanguageHost(rootView: choice)
                    host.sizingOptions = [.intrinsicContentSize]
                    return host
                }
                if language.rootView.label != choice.label || language.rootView.custom != choice.custom ||
                    language.rootView.scheme != choice.scheme {
                    language.rootView = choice
                }
            }
        }
        for key in unused { controls.removeValue(forKey: key)?.removeFromSuperview() }
    }

    func layout(in editor: NotepadTextView) {
        guard !controls.isEmpty, let layout = editor.layoutManager, let container = editor.textContainer,
              let storage = editor.textStorage else { return }
        let origin = editor.textContainerOrigin
        let viewport = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        layout.ensureLayout(forBoundingRect: viewport, in: container)
        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        guard glyphs.fitsNotepadLength(layout.numberOfGlyphs) else { return }
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let left = origin.x + container.lineFragmentPadding
        let right = origin.x + container.containerSize.width - container.lineFragmentPadding

        func place(_ view: NSView, _ frame: NSRect?) {
            if let frame, view.frame != frame { view.frame = frame }
            if view.isHidden != (frame == nil) { view.isHidden = frame == nil }
        }

        for (ordinal, section) in editor.markdown.sections.enumerated() {
            guard let toggle = controls[.heading(ordinal)] else { continue }
            let index = section.heading.location
            guard index < storage.length, NSLocationInRange(index, visible), let glyph = layout.notepadGlyph(at: index) else {
                place(toggle, nil)
                continue
            }
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = origin.y + line.minY + layout.location(forGlyphAt: glyph).y
            let font = (storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont) ?? NotepadTextView.editorFont
            let centerY = round(baseline - font.capHeight / 2)
            place(toggle, NSRect(x: left - 22, y: centerY - 9, width: 18, height: 18))
        }
        for (ordinal, block) in editor.markdown.blocks.enumerated() {
            guard let copy = controls[.copy(ordinal)], let language = controls[.language(ordinal)] else { continue }
            guard block.start < storage.length, NSLocationInRange(block.start, visible), let glyph = layout.notepadGlyph(at: block.start) else {
                place(copy, nil)
                place(language, nil)
                continue
            }
            let header = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let height = SettingsChoiceTriggerSize.compact.height
            let y = round(origin.y + header.minY + (NotepadCodeBlock.headerHeight - height) / 2)
            let copyFrame = NSRect(x: right - height - 6, y: y, width: height, height: height)
            place(copy, copyFrame)
            let x = left + NotepadCodeBlock.inset - SettingsChoiceTriggerSize.compact.leadingPadding
            let width = min(max(48, copyFrame.minX - 8 - x), ceil(language.intrinsicContentSize.width))
            place(language, NSRect(x: x, y: y, width: width, height: height))
        }
    }

    private final class LanguageHost: NSHostingView<LanguageChoice> {
        private var cursorTrackingArea: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Don't let the menu search field interrupt an active IME composition.
            guard rootView.editor?.hasMarkedText() == false else { return nil }
            return super.hitTest(point)
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .arrow)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            cursorTrackingArea = area
        }

        override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
        override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set() }
        override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set() }
    }

    private struct LanguageChoice: View {
        weak var editor: NotepadTextView?
        let ordinal: Int
        let label: String
        let custom: Bool
        let scheme: ColorScheme

        private static let options = (["Auto"] + SyntaxLanguage.allCases.map(\.displayName).sorted()).map { ($0, $0) }

        var body: some View {
            // Keep an unrecognized Markdown fence visible until the user changes it.
            let selection = Binding(get: { label }, set: { newLabel in
                guard newLabel != label, let editor, editor.markdown.blocks.indices.contains(ordinal) else { return }
                editor.setLanguage(SyntaxLanguage(fenceLanguage: newLabel), for: editor.markdown.blocks[ordinal])
            })
            SettingsChoice(
                selection: selection,
                options: custom ? [(label, label)] + Self.options : Self.options,
                searchable: true,
                triggerSize: .compact,
                onOpenChanged: { open in
                    guard !open, let editor, let window = editor.window, window.isKeyWindow,
                          window.firstResponder == nil || window.firstResponder === window else { return }
                    window.makeFirstResponder(editor)
                }
            )
            .environment(\.colorScheme, scheme)
            .actionArrowCursor()
        }
    }

    final class Button: NSButton {
        var invoke: ((Button) -> Void)?
        private let iconLayer = CALayer()
        private(set) var symbol = ""
        private var symbolSize: CGFloat = 14
        private(set) var rotationAngle: CGFloat = 0
        private var hovered = false
        private var trackingClick = false
        private var scheme: ColorScheme = .light
        private var restTint: ThemeColor = ThemeColor("iconSubtlest")
        private var hoverTint: ThemeColor = .kIcon
        private var resetCopiedWorkItem: DispatchWorkItem?
        var isShowingCopied: Bool { symbol == "checkmark" }

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        init() {
            super.init(frame: .zero)
            isBordered = false
            imagePosition = .imageOnly
            title = ""
            (cell as? NSButtonCell)?.highlightsBy = []
            target = self
            action = #selector(run)
            wantsLayer = true
            layer?.cornerRadius = 6

            iconLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            iconLayer.contentsGravity = .resizeAspect
            layer?.addSublayer(iconLayer)

            addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
        }

        required init?(coder: NSCoder) { nil }
        @objc private func run() { invoke?(self) }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            renderIcon(force: true)
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            iconLayer.bounds = CGRect(x: 0, y: 0, width: symbolSize, height: symbolSize)
            iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            iconLayer.transform = CATransform3DMakeRotation(rotationAngle, 0, 0, 1)
            CATransaction.commit()
        }

        func setRotation(_ angle: CGFloat, animated: Bool) {
            guard abs(rotationAngle - angle) > 0.001 else { return }
            let previous = rotationAngle
            rotationAngle = angle
            let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            iconLayer.bounds = CGRect(x: 0, y: 0, width: symbolSize, height: symbolSize)
            iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            iconLayer.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
            CATransaction.commit()
            if shouldAnimate {
                let animation = CABasicAnimation(keyPath: "transform.rotation.z")
                animation.fromValue = previous
                animation.toValue = angle
                animation.duration = 0.16
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                iconLayer.add(animation, forKey: "disclosure-rotation")
            }
        }

        override func mouseDown(with event: NSEvent) {
            trackingClick = true
        }

        override func mouseUp(with event: NSEvent) {
            defer { trackingClick = false }
            guard trackingClick, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            run()
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .arrow)
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.arrow.set()
        }

        override func mouseEntered(with event: NSEvent) {
            hovered = true
            NSCursor.arrow.set()
            applyColors()
        }

        override func mouseMoved(with event: NSEvent) {
            NSCursor.arrow.set()
        }

        override func mouseExited(with event: NSEvent) {
            hovered = false
            applyColors()
        }

        private var lastRenderedSymbol = ""
        private var lastRenderedSize: CGFloat = 0
        private var lastRenderedTint: NSColor?

        func updateAppearance(scheme: ColorScheme, tint: ThemeColor, hoverTint: ThemeColor) {
            self.scheme = scheme
            self.restTint = tint
            self.hoverTint = hoverTint
            applyColors()
        }

        private func applyColors() {
            layer?.backgroundColor = hovered ? ThemeColor.kInteractionHover.nsColor(for: scheme).cgColor : nil
            renderIcon()
        }

        private func renderIcon(force: Bool = false) {
            guard !symbol.isEmpty else { return }
            let tint = ((hovered || isShowingCopied) ? hoverTint : restTint).nsColor(for: scheme)
            if !force, lastRenderedSymbol == symbol, lastRenderedSize == symbolSize, lastRenderedTint == tint {
                return
            }
            lastRenderedSymbol = symbol
            lastRenderedSize = symbolSize
            lastRenderedTint = tint
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            let size = NSSize(width: symbolSize, height: symbolSize)
            let template = MingCute.image(symbol, size: symbolSize)
            let tinted = NSImage(size: size, flipped: false) { rect in
                template.draw(in: rect)
                tint.setFill()
                rect.fill(using: .sourceAtop)
                return true
            }
            var rect = CGRect(origin: .zero, size: size)
            let cgImage = tinted.cgImage(forProposedRect: &rect, context: nil, hints: [
                .ctm: AffineTransform(scale: scale)
            ])
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            iconLayer.contentsScale = scale
            iconLayer.bounds = CGRect(origin: .zero, size: size)
            iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            iconLayer.contents = cgImage
            CATransaction.commit()
        }

        func setSymbol(_ name: String, size: CGFloat) {
            guard symbol != name || symbolSize != size, !(name == "copy" && isShowingCopied) else { return }
            symbol = name
            symbolSize = size
            renderIcon()
            needsDisplay = true
        }

        func showCopied() {
            resetCopiedWorkItem?.cancel()
            toolTip = L10n.text("已复制代码")
            setSymbol("checkmark", size: 14)
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.symbol = ""
                self.toolTip = L10n.text("复制代码")
                self.setSymbol("copy", size: 14)
            }
            resetCopiedWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
        }
    }
}
