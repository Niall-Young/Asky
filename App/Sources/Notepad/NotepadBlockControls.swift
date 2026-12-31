import AppKit
import QuartzCore
import SwiftUI
import Theme
import ToolService

/// Native controls live in the editor's coordinate system, outside the text buffer.
@MainActor
final class NotepadBlockControls {
    private enum Key: Hashable {
        case language(String), copy(String)
    }

    private var controls: [Key: NSView] = [:]
    private struct Header: Equatable {
        let id: String
        let label: String
        let custom: Bool
        let empty: Bool
    }
    private var headers: [Header] = []
    private var scheme: ColorScheme?

    func contains(point: NSPoint) -> Bool {
        controls.values.contains { !$0.isHidden && $0.frame.contains(point) }
    }

    var onCopied: (() -> Void)?
    var copyPasteboard: NSPasteboard?

    func synchronize(in editor: NotepadTextView) {
        guard let storage = editor.textStorage, !editor.hasMarkedText() else { return }
        var next: [Header] = []
        for block in editor.markdown.blocks {
            guard block.start <= storage.length else { continue }
            next.append(Header(id: block.id, label: block.label,
                               custom: block.language == nil && block.label != "Auto",
                               empty: block.range.length == 0))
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

        for header in headers {
            let id = header.id
            let copy = reuse(.copy(id)) { Button() }
            copy.updateAppearance(scheme: editor.editorScheme)
            copy.alphaValue = header.empty ? 0.45 : 1
            copy.invoke = { [weak editor] sender in
                guard let editor, let block = editor.markdown.blocks.first(where: { $0.id == id }) else { return }
                if editor.copyCode(block, to: editor.blockControls.copyPasteboard ?? .general) {
                    sender.showCopied()
                    editor.blockControls.onCopied?()
                }
            }
            let choice = LanguageChoice(editor: editor, blockID: id, label: header.label,
                                        custom: header.custom, scheme: editor.editorScheme)
            let language: LanguageHost = reuse(.language(id)) {
                let host = LanguageHost(rootView: choice)
                host.sizingOptions = [.intrinsicContentSize]
                return host
            }
            if language.rootView.label != choice.label || language.rootView.custom != choice.custom ||
                language.rootView.scheme != choice.scheme {
                language.rootView = choice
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

        for block in editor.markdown.blocks {
            guard let copy = controls[.copy(block.id)], let language = controls[.language(block.id)] else { continue }
            guard block.start < storage.length,
                  NSLocationInRange(block.start, visible) || NSIntersectionRange(block.range, visible).length > 0,
                  let glyph = layout.notepadGlyph(at: block.start) else {
                place(copy, nil)
                place(language, nil)
                continue
            }
            let firstUsed = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let headerTop = firstUsed.minY - NotepadCodeBlock.headerHeight
            let height = SettingsChoiceTriggerSize.compact.height
            let y = round(origin.y + headerTop + (NotepadCodeBlock.headerHeight - height) / 2)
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
        let blockID: String
        let label: String
        let custom: Bool
        let scheme: ColorScheme

        private static let options = (["Auto"] + SyntaxLanguage.allCases.map(\.displayName).sorted()).map { ($0, $0) }

        var body: some View {
            let selection = Binding(get: { label }, set: { newLabel in
                guard newLabel != label, let editor,
                      let block = editor.markdown.blocks.first(where: { $0.id == blockID }) else { return }
                editor.setLanguage(SyntaxLanguage(fenceLanguage: newLabel), for: block)
            })
            SettingsChoice(
                selection: selection,
                options: custom ? [(label, label)] + Self.options : Self.options,
                searchable: true,
                triggerSize: .compact,
                menuRows: AgentMenuLayout.rows,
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
        private(set) var symbol = "copy"
        private let symbolSize = DSSizing.glyph
        private var hovered = false
        private var trackingClick = false
        private var scheme: ColorScheme = .light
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
            let label = L10n.text("复制代码")
            toolTip = label
            setAccessibilityLabel(label)
            (cell as? NSButtonCell)?.highlightsBy = []
            target = self
            action = #selector(run)
            wantsLayer = true
            layer?.cornerCurve = .continuous
            layer?.cornerRadius = DSRadius.sm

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
            CATransaction.commit()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow !== window {
                trackingClick = false
                ButtonPressFeedback.applyLayerScale(to: self, pressed: false, animated: false)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            trackingClick = true
            ButtonPressFeedback.applyLayerScale(to: self, pressed: true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard trackingClick else { return }
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            ButtonPressFeedback.applyLayerScale(to: self, pressed: inside)
        }

        override func mouseUp(with event: NSEvent) {
            let inside = trackingClick && bounds.contains(convert(event.locationInWindow, from: nil))
            trackingClick = false
            ButtonPressFeedback.applyLayerScale(to: self, pressed: false)
            guard inside else { return }
            run()
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .arrow)
        }

        override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }

        override func mouseEntered(with event: NSEvent) {
            hovered = true
            NSCursor.arrow.set()
            applyColors()
        }

        override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set() }

        override func mouseExited(with event: NSEvent) {
            hovered = false
            applyColors()
        }

        private var lastRenderedSymbol = ""
        private var lastRenderedTint: NSColor?

        func updateAppearance(scheme: ColorScheme) {
            self.scheme = scheme
            applyColors()
        }

        private func applyColors() {
            layer?.backgroundColor = hovered ? resolvedColor(DSColor.Interaction.hover).cgColor : nil
            renderIcon()
        }

        // Layer contents are cached, so resolve dynamic colors before comparing tints.
        private func resolvedColor(_ color: Color) -> NSColor {
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            return NSColor(cgColor: color.resolve(in: environment).cgColor) ?? NSColor(color)
        }

        private func renderIcon(force: Bool = false) {
            let tint = resolvedColor(hovered || isShowingCopied ? DSColor.Icon.primary : DSColor.Icon.tertiary)
            if !force, lastRenderedSymbol == symbol, lastRenderedTint == tint {
                return
            }
            lastRenderedSymbol = symbol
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

        func showCopied() {
            resetCopiedWorkItem?.cancel()
            toolTip = L10n.text("已复制代码")
            symbol = "checkmark"
            renderIcon()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.symbol = "copy"
                self.toolTip = L10n.text("复制代码")
                self.renderIcon()
            }
            resetCopiedWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
        }
    }
}
