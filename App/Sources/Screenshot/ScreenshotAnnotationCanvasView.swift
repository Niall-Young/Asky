import AppKit
import Observation
import ScreenshotCore

/// Kept in memory with a preview or pin. Only the flattened image goes to disk,
/// the clipboard, drag destinations, OCR and chat.
struct ScreenshotArtwork {
    let image: CGImage
    let viewport: CGRect
    let document: ScreenshotAnnotationDocument
    var beautify = ScreenshotBeautifySettings()
}

@MainActor @Observable
final class ScreenshotAnnotationSession {
    private(set) var tool: ScreenshotAnnotationTool? = nil
    var document: ScreenshotAnnotationDocument
    private var presets: [ScreenshotAnnotationTool: ScreenshotAnnotationStyle] = [:]
    @ObservationIgnored weak var canvas: ScreenshotAnnotationCanvasView?
    @ObservationIgnored var onChange: (() -> Void)?

    init(document: ScreenshotAnnotationDocument) {
        self.document = document
        var marker = ScreenshotAnnotationStyle()
        marker.color = .yellow
        presets[.highlighter] = marker
    }

    var editingTool: ScreenshotAnnotationTool? { document.selected?.tool ?? tool }
    var style: ScreenshotAnnotationStyle { document.selected?.style ?? editingTool.flatMap { presets[$0] } ?? .init() }
    var showsInspector: Bool { editingTool != nil && editingTool != .magnifier }

    func activate(_ newTool: ScreenshotAnnotationTool?) {
        canvas?.commitText()
        tool = tool == newTool ? nil : newTool
        document.select(nil)
        changed()
    }

    func modify(_ edit: (inout ScreenshotAnnotationStyle) -> Void) {
        canvas?.commitText()
        guard let editingTool else { return }
        var value = style
        edit(&value)
        presets[editingTool] = value
        if let id = document.selectedID { document.updateStyle(id: id, style: value) }
        changed()
    }

    func undo() {
        canvas?.commitText()
        document.undo()
        changed()
    }

    func redo() {
        canvas?.commitText()
        document.redo()
        changed()
    }

    func changed() {
        canvas?.needsDisplay = true
        onChange?()
    }
}

final class ScreenshotAnnotationCanvasView: NSView, NSTextFieldDelegate {
    private enum Drag {
        case create
        case move(ScreenshotAnnotation)
        case resize(ScreenshotAnnotation, Int)
    }

    let session: ScreenshotAnnotationSession
    private var renderer: ScreenshotAnnotationRenderer
    private let inOverlay: Bool
    private var drag: Drag?
    private var anchor = CGPoint.zero
    private var draft: ScreenshotAnnotation?
    private var editing: ScreenshotAnnotation?
    private var field: NSTextField?
    private var viewport: CGRect { renderer.viewport }
    private var scale: CGFloat { max(0.001, bounds.width / viewport.width) }
    var isEditingText: Bool { field != nil }
    var artwork: ScreenshotArtwork {
        ScreenshotArtwork(image: renderer.image, viewport: viewport, document: session.document)
    }

    init(artwork: ScreenshotArtwork, inOverlay: Bool) {
        renderer = ScreenshotAnnotationRenderer(image: artwork.image, viewport: artwork.viewport)
        session = ScreenshotAnnotationSession(document: artwork.document)
        self.inOverlay = inOverlay
        super.init(frame: CGRect(origin: .zero, size: artwork.viewport.size))
        session.canvas = self
        wantsLayer = true
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    func recrop(image: CGImage, viewport: CGRect) {
        commitText()
        renderer = ScreenshotAnnotationRenderer(image: image, viewport: viewport)
        needsDisplay = true
    }

    func output() -> CGImage? {
        commitText()
        return renderer.render(session.document)
    }

    private func logical(_ point: CGPoint) -> CGPoint {
        CGPoint(x: viewport.minX + point.x / scale, y: viewport.minY + point.y * viewport.height / max(1, bounds.height))
    }

    private func handle(at point: CGPoint) -> Int? {
        session.document.selected?.handles.firstIndex { hypot($0.x - point.x, $0.y - point.y) <= 7 / scale }
    }

    private var cropHandles: [CGPoint] {
        [bounds.minX, bounds.midX, bounds.maxX].flatMap { x in
            [bounds.minY, bounds.midY, bounds.maxY].compactMap { y in
                x == bounds.midX && y == bounds.midY ? nil : CGPoint(x: x, y: y)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        guard target === self, inOverlay else { return target }
        if session.tool != nil { return self }
        let local = convert(point, from: superview)
        if cropHandles.contains(where: { hypot($0.x - local.x, $0.y - local.y) <= 9 }) { return nil }
        let p = logical(local)
        if field != nil || handle(at: p) != nil || session.document.hitTest(at: p, tolerance: 5 / scale) != nil {
            return self
        }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !bounds.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if inOverlay {
            // Leave the selection frame and the eight resize handles above the frozen crop.
            guard draft != nil || editing != nil || !session.document.annotations.isEmpty else { return }
            ctx.clip(to: bounds.insetBy(dx: 1.5, dy: 1.5))
            if session.tool == nil {
                for point in cropHandles {
                    ctx.addRect(bounds)
                    ctx.addEllipse(in: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                    ctx.clip(using: .evenOdd)
                }
            }
        }
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: bounds.height / viewport.height)
        ctx.translateBy(x: -viewport.minX, y: -viewport.minY)
        var items = session.document.annotations
        if let draft {
            if let index = items.firstIndex(where: { $0.id == draft.id }) { items[index] = draft }
            else { items.append(draft) }
        }
        if let editing {
            items.removeAll { $0.id == editing.id }
        }
        renderer.draw(items, in: ctx)
        if editing == nil, let item = draft ?? session.document.selected {
            drawSelection(for: item, in: ctx)
        }
        ctx.restoreGState()
        if let field, editing?.style.textBackground == false {
            ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.65).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(field.frame.insetBy(dx: -0.5, dy: -0.5))
        }
    }

    private func drawSelection(for item: ScreenshotAnnotation, in ctx: CGContext) {
        if case .create = drag { return }
        let unit = 1 / scale
        ctx.setLineWidth(unit)
        let border = ScreenshotAnnotationColor.blue.cgColor
        ctx.setStrokeColor(border)
        let handles = item.handles
        if handles.isEmpty {
            ctx.setLineDash(phase: 0, lengths: [4 * unit, 3 * unit])
            ctx.stroke(item.bounds.insetBy(dx: -2 * unit, dy: -2 * unit))
            return
        }
        ctx.setFillColor(ScreenshotAnnotationColor.white.cgColor)
        for point in handles {
            let dot = CGRect(x: point.x - 4 * unit, y: point.y - 4 * unit, width: 8 * unit, height: 8 * unit)
            ctx.fillEllipse(in: dot)
            ctx.strokeEllipse(in: dot)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let wasEditingText = isEditingText
        let hadSelection = session.document.selectedID != nil
        commitText()
        window?.makeFirstResponder(self)
        anchor = logical(convert(event.locationInWindow, from: nil))
        let hit = session.document.hitTest(at: anchor, tolerance: 5 / scale)
        if event.clickCount == 2, let hit,
           let item = session.document.annotations.first(where: { $0.id == hit }), item.tool == .text {
            session.document.select(hit)
            beginText(item)
            return
        }
        if let selected = session.document.selected, let index = handle(at: anchor) {
            drag = .resize(selected, index)
            draft = selected
            return
        }
        if let hit {
            session.document.select(hit)
            if let item = session.document.selected {
                drag = .move(item)
                draft = item
            }
            session.changed()
            return
        }
        session.document.select(nil)
        defer { session.changed() }
        guard let tool = session.tool else { return }
        // The click that finishes typing or clears a selection must not insert a second box.
        if tool == .text && (wasEditingText || hadSelection) { return }
        if tool == .stepNumber && wasEditingText { return }
        let item = ScreenshotAnnotation(tool: tool, start: anchor, style: session.style)
        switch tool {
        case .stepNumber: session.document.put(item)
        case .text: beginText(item)
        default:
            drag = .create
            draft = item
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = logical(convert(event.locationInWindow, from: nil))
        let shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .create:
            if draft?.isStroke == true {
                if let end = draft?.end, hypot(point.x - end.x, point.y - end.y) > 0.5 / scale {
                    draft?.samples.append(end)
                }
                draft?.end = point
            } else {
                let angle = session.tool == .line || session.tool == .arrow
                draft?.end = shift && session.tool != .magnifier
                    ? ScreenshotAnnotation.constrained(point, from: anchor, angle: angle) : point
            }
        case .move(var item):
            item.translate(by: CGSize(width: point.x - anchor.x, height: point.y - anchor.y))
            draft = item
        case .resize(var item, let handle):
            item.adjust(handle: handle, to: point, constrained: shift)
            draft = item
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        mouseDragged(with: event)
        self.drag = nil
        guard var item = draft else { return }
        draft = nil
        defer { session.changed() }
        if case .create = drag {
            if item.isStroke && item.start == item.end && item.samples.isEmpty { item.end.x += 0.01 }
            if item.tool == .magnifier && item.bounds.width < 4 { item.end.x += 36 }
            if !item.isStroke && max(item.bounds.width, item.bounds.height) * scale < 2 { return }
        }
        session.document.put(item)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard !isEditingText, drag == nil else { return false }
        let key = event.charactersIgnoringModifiers?.uppercased()
        let flags = event.modifierFlags
        if flags.contains(.command) {
            guard key == "Z" else { return false }
            if flags.contains(.shift) { session.redo() } else { session.undo() }
            return true
        }
        guard flags.intersection([.control, .option]).isEmpty else { return false }
        if event.keyCode == 51 || event.keyCode == 117 {
            if let id = session.document.selectedID {
                session.document.delete(id: id)
                session.changed()
            }
            return true
        }
        if let tool = ScreenshotAnnotationTool.allCases.first(where: { $0.shortcut == key }) {
            session.activate(tool)
            return true
        }
        return false
    }

    private func beginText(_ item: ScreenshotAnnotation) {
        let input = NSTextField(string: item.text)
        editing = item
        field = input
        input.delegate = self
        input.cell?.wraps = false
        input.cell?.isScrollable = true
        input.usesSingleLineMode = true
        input.isBezeled = false
        input.isBordered = false
        input.drawsBackground = false
        input.backgroundColor = .clear
        input.focusRingType = .none
        input.textColor = NSColor(cgColor: item.style.textBackground ? item.style.color.contrast : item.style.color.cgColor)
            ?? .labelColor
        if item.style.textBackground {
            input.wantsLayer = true
            input.layer?.backgroundColor = item.style.color.cgColor
            input.layer?.cornerRadius = 5
        } else {
            input.layer?.backgroundColor = nil
        }
        addSubview(input)
        layoutTextField()
        window?.makeKey()
        window?.makeFirstResponder(input)
        // Asking the field to selectText again ends the editor we just opened.
        if let editor = input.currentEditor() as? NSTextView {
            editor.drawsBackground = false
            editor.backgroundColor = .clear
            editor.insertionPointColor = input.textColor ?? .labelColor
            editor.selectAll(nil)
            // IME composition can move the selection without sending controlTextDidChange.
            NotificationCenter.default.addObserver(self, selector: #selector(markedSelectionChanged(_:)),
                                                   name: NSTextView.didChangeSelectionNotification, object: editor)
            layoutTextField()
        }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutTextField()
    }

    private func layoutTextField() {
        guard let field, let item = editing else { return }
        let font = NSFont.systemFont(ofSize: max(10, item.style.fontSize * scale), weight: .semibold)
        if field.font?.pointSize != font.pointSize { field.font = font }

        // The field editor owns the live string, including uncommitted input method text.
        let editor = field.currentEditor() as? NSTextView
        let liveText = editor?.string ?? field.stringValue
        let size = NSAttributedString(string: liveText, attributes: [.font: font]).size()
        var textWidth = size.width
        if !liveText.isEmpty, let editor, let manager = editor.layoutManager, let container = editor.textContainer {
            manager.ensureLayout(for: container)
            textWidth = max(textWidth, manager.usedRect(for: container).width)
        }
        let padding = max(16, 2 * (editor?.textContainer?.lineFragmentPadding ?? 0) + 6)
        let desiredWidth = max(28, ceil(font.pointSize * 1.4), ceil(textWidth + padding))
        let width = min(bounds.width, desiredWidth)
        let height = max(24, ceil(max(size.height, font.ascender - font.descender + font.leading)) + 4)
        let x = (item.start.x - viewport.minX) * scale
        let y = (item.start.y - viewport.minY) * bounds.height / viewport.height - height / 2
        field.frame = CGRect(x: max(0, min(x, bounds.width - width)), y: max(0, min(y, bounds.height - height)),
                             width: width, height: height)
        field.layoutSubtreeIfNeeded()
        needsDisplay = true

        // AppKit may have scrolled the caret into view before the field grew.
        guard desiredWidth <= bounds.width, let editor else { return }
        editor.isHorizontallyResizable = true
        if let clip = editor.superview as? NSClipView {
            editor.frame.size.width = max(editor.frame.width, clip.bounds.width)
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY))
        }
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    @objc private func markedSelectionChanged(_ notification: Notification) {
        guard let editor = notification.object as? NSTextView, editor.hasMarkedText() else { return }
        layoutTextField()
    }

    func controlTextDidChange(_ obj: Notification) { layoutTextField() }
    func controlTextDidEndEditing(_ obj: Notification) { commitText() }

    func commitText() {
        guard let field, var item = editing else { return }
        NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification,
                                                  object: field.currentEditor())
        item.text = field.currentEditor()?.string ?? field.stringValue
        self.field = nil
        editing = nil
        field.delegate = nil
        field.removeFromSuperview()
        if !item.text.trimmingCharacters(in: .whitespaces).isEmpty {
            let rect = item.textRect
            let x = max(viewport.minX, min(rect.minX, viewport.maxX - rect.width))
            let y = max(viewport.minY, min(rect.minY, viewport.maxY - rect.height))
            item.translate(by: CGSize(width: x - rect.minX, height: y - rect.minY))
            session.document.put(item)
        } else {
            session.document.delete(id: item.id)
        }
        session.changed()
    }
}
