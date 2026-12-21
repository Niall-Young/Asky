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

    func contains(point: NSPoint) -> Bool {
        controls.values.contains { !$0.isHidden && $0.frame.contains(point) }
    }

    func layout(in editor: NotepadTextView) {
        guard let layout = editor.layoutManager, let container = editor.textContainer,
              let storage = editor.textStorage, !editor.hasMarkedText() else { return }
        let origin = editor.textContainerOrigin
        let viewport = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: viewport, in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let left = origin.x + container.lineFragmentPadding
        let right = origin.x + container.containerSize.width - container.lineFragmentPadding
        var unused = Set(controls.keys)

        func line(at index: Int) -> NSRect? {
            guard NSLocationInRange(index, visible), index < storage.length,
                  storage.attribute(.notepadHidden, at: index, effectiveRange: nil) == nil else { return nil }
            let glyph = layout.glyphIndexForCharacter(at: index)
            return layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
        }

        func headingCenterY(at index: Int) -> CGFloat? {
            guard NSLocationInRange(index, visible), index < storage.length,
                  storage.attribute(.notepadHidden, at: index, effectiveRange: nil) == nil else { return nil }
            let glyph = layout.glyphIndexForCharacter(at: index)
            let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
            let baseline = fragment.minY + layout.location(forGlyphAt: glyph).y
            let font = (storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont) ?? NotepadTextView.editorFont
            return round(baseline - font.capHeight / 2)
        }

        func reuse<Control: NSView>(_ key: Key, make: () -> Control) -> Control {
            unused.remove(key)
            if let existing = controls[key] as? Control { return existing }
            let control = make()
            editor.addSubview(control)
            controls[key] = control
            return control
        }

        func button(_ key: Key, frame: NSRect, cornerRadius: CGFloat, label: String,
                    symbol: String, size: CGFloat, tint: ThemeColor, hoverTint: ThemeColor) -> Button {
            let control = reuse(key) { Button() }
            if control.frame != frame { control.frame = frame }
            control.layer?.cornerRadius = cornerRadius
            control.setAccessibilityLabel(label)
            if !control.isShowingCopied {
                control.toolTip = label
            }
            control.updateAppearance(scheme: editor.editorScheme, tint: tint, hoverTint: hoverTint)
            control.setSymbol(symbol, size: size)
            return control
        }

        for section in editor.markdown.sections where section.body.length > 0 {
            let index = section.heading.location
            guard let centerY = headingCenterY(at: index) else { continue }
            let frame = NSRect(x: left - 22, y: centerY - 9, width: 18, height: 18)
            let existed = controls[.heading(index)] != nil
            let toggle = button(.heading(index), frame: frame, cornerRadius: 5,
                                label: section.collapsed ? L10n.text("展开标题", table: .notepad) : L10n.text("折叠标题", table: .notepad),
                                symbol: "arrowtriangle.right.fill",
                                size: 18, tint: ThemeColor("iconSubtlest"), hoverTint: .kIcon)
            toggle.setRotation(section.collapsed ? 0 : .pi / 2, animated: existed)
            toggle.invoke = { [weak editor] _ in
                guard let editor else { return }
                editor.markdown.toggleSection(at: index, in: editor)
            }
        }
        for block in editor.markdown.blocks {
            guard let header = line(at: block.start),
                  storage.attribute(.foregroundColor, at: block.start, effectiveRange: nil) as? NSColor == .clear else { continue }
            let controlHeight = SettingsChoiceTriggerSize.compact.height
            let controlY = round(header.minY + (NotepadCodeBlock.headerHeight - controlHeight) / 2)
            let copyFrame = NSRect(x: right - controlHeight - 6, y: controlY, width: controlHeight, height: controlHeight)
            let copy = button(.copy(block.start), frame: copyFrame, cornerRadius: 6, label: L10n.text("复制代码"),
                              symbol: "copy", size: 14, tint: ThemeColor("iconSubtlest"), hoverTint: .kIcon)
            copy.alphaValue = block.body.length > 0 ? 1 : 0.45
            copy.invoke = { [weak editor] sender in
                if editor?.copyCode(block, to: .general) == true { sender.showCopied() }
            }
            let language: LanguageHost = reuse(.language(block.start)) {
                let host = LanguageHost(rootView: LanguageChoice(editor: editor, block: block, scheme: editor.editorScheme))
                host.sizingOptions = [.intrinsicContentSize]
                return host
            }
            if !language.rootView.matchesHeader(block, scheme: editor.editorScheme) {
                language.rootView = LanguageChoice(editor: editor, block: block, scheme: editor.editorScheme)
                language.layoutSubtreeIfNeeded()
            }
            let x = left + NotepadCodeBlock.inset - SettingsChoiceTriggerSize.compact.leadingPadding
            let maxWidth = max(48, copyFrame.minX - 8 - x)
            let width = min(maxWidth, ceil(language.intrinsicContentSize.width))
            let frame = NSRect(x: x, y: controlY, width: width, height: controlHeight)
            if language.frame != frame { language.frame = frame }
        }
        for key in unused { controls.removeValue(forKey: key)?.removeFromSuperview() }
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
        let block: NotepadCodeBlock
        let scheme: ColorScheme

        private static let options = (["Auto"] + SyntaxLanguage.allCases.map(\.displayName).sorted()).map { ($0, $0) }

        func matchesHeader(_ other: NotepadCodeBlock, scheme otherScheme: ColorScheme) -> Bool {
            block.start == other.start
                && block.token == other.token
                && block.language == other.language
                && block.label == other.label
                && block.hasMetadata == other.hasMetadata
                && scheme == otherScheme
        }

        var body: some View {
            // Keep an unrecognized Markdown fence visible until the user changes it.
            let custom = block.language == nil && block.label != "Auto"
            let selection = Binding(get: { block.label }, set: { label in
                guard label != block.label else { return }
                editor?.setLanguage(SyntaxLanguage(fenceLanguage: label), for: block)
            })
            SettingsChoice(
                selection: selection,
                options: custom ? [(block.label, block.label)] + Self.options : Self.options,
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
