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
    private(set) var tool: ScreenshotAnnotationTool = .select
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

    var editingTool: ScreenshotAnnotationTool { document.selected?.tool ?? tool }
    var style: ScreenshotAnnotationStyle { document.selected?.style ?? presets[tool] ?? .init() }
    var showsInspector: Bool { editingTool != .select && editingTool != .magnifier }

    func activate(_ newTool: ScreenshotAnnotationTool) {
        canvas?.commitText()
        if newTool != .select || tool == .select { document.select(nil) }
        tool = newTool
        changed()
    }

    func modify(_ edit: (inout ScreenshotAnnotationStyle) -> Void) {
        canvas?.commitText()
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
        let local = convert(point, from: superview)
        let p = logical(local)
        if session.tool != .select { return self }
        if cropHandles.contains(where: { hypot($0.x - local.x, $0.y - local.y) <= 9 }) { return nil }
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
            if session.tool == .select {
                for point in cropHandles {
                    ctx.addRect(bounds)
                    ctx.addEllipse(in: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                    ctx.clip(using: .evenOdd)
                }
            }
        }
        ctx.scaleBy(x: scale, y: bounds.height / viewport.height)
        ctx.translateBy(x: -viewport.minX, y: -viewport.minY)
        var items = session.document.annotations
        if let draft {
            if let index = items.firstIndex(where: { $0.id == draft.id }) { items[index] = draft }
            else { items.append(draft) }
        }
        if let editing {
            items.removeAll { $0.id == editing.id }
            if editing.tool == .arrow {
                var leader = editing
                leader.text = ""
                items.append(leader)
            }
        }
        renderer.draw(items, in: ctx)
        guard session.tool == .select, editing == nil, let item = draft ?? session.document.selected else { return }
        let unit = 1 / scale
        ctx.setLineWidth(unit)
        let border = ScreenshotAnnotationColor.blue.cgColor
        ctx.setStrokeColor(border)
        ctx.setFillColor(ScreenshotAnnotationColor.white.cgColor)
        ctx.setLineDash(phase: 0, lengths: [4 * unit, 3 * unit])
        if item.tool == .arrow || item.tool == .line {
            if item.handles.count == 3 { ctx.strokeLineSegments(between: [item.start, item.control, item.control, item.end]) }
        } else {
            ctx.stroke(item.bounds.insetBy(dx: -2 * unit, dy: -2 * unit))
        }
        if item.tool == .arrow && item.hasText { ctx.stroke(item.textRect) }
        ctx.setLineDash(phase: 0, lengths: [])
        for point in item.handles {
            let dot = CGRect(x: point.x - 4 * unit, y: point.y - 4 * unit, width: 8 * unit, height: 8 * unit)
            ctx.fillEllipse(in: dot)
            ctx.strokeEllipse(in: dot)
        }
    }

    override func mouseDown(with event: NSEvent) {
        commitText()
        window?.makeFirstResponder(self)
        anchor = logical(convert(event.locationInWindow, from: nil))
        let hit = session.document.hitTest(at: anchor, tolerance: 5 / scale)
        if event.clickCount == 2, session.tool == .select || session.tool == .text || session.tool == .arrow, let hit,
           let item = session.document.annotations.first(where: { $0.id == hit }), item.hasText {
            session.document.select(hit)
            beginText(item)
            return
        }
        if session.tool == .select, let selected = session.document.selected, let index = handle(at: anchor) {
            drag = .resize(selected, index)
            draft = selected
            return
        }
        if session.tool == .select {
            session.document.select(hit)
            if let item = session.document.selected {
                drag = .move(item)
                draft = item
            }
        } else {
            session.document.select(nil)
            let item = ScreenshotAnnotation(tool: session.tool, start: anchor, style: session.style)
            switch session.tool {
            case .stepNumber: session.document.put(item)
            case .text: beginText(item)
            default:
                drag = .create
                draft = item
            }
        }
        session.changed()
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
            if item.hasText { beginText(item); return }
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
        if event.keyCode == 49 { session.activate(.select); return true }
        return false
    }

    private func beginText(_ item: ScreenshotAnnotation) {
        let input = NSTextField(string: item.text)
        editing = item
        field = input
        input.delegate = self
        input.usesSingleLineMode = true
        input.isBezeled = true
        input.bezelStyle = .roundedBezel
        addSubview(input)
        layoutTextField()
        window?.makeKey()
        window?.makeFirstResponder(input)
        // Asking the field to selectText again ends the editor we just opened.
        input.currentEditor()?.selectAll(nil)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutTextField()
    }

    private func layoutTextField() {
        guard let field, let item = editing else { return }
        field.font = .systemFont(ofSize: max(10, item.style.fontSize * scale), weight: .semibold)
        let size = field.fittingSize
        let width = min(bounds.width, max(140, size.width + 32))
        let height = max(24, size.height)
        let x = (item.start.x - viewport.minX) * scale - (item.tool == .arrow && item.end.x > item.start.x ? width : 0)
        let y = (item.start.y - viewport.minY) * scale - height / 2
        field.frame = CGRect(x: max(0, min(x, bounds.width - width)), y: max(0, min(y, bounds.height - height)),
                             width: width, height: height)
    }

    func controlTextDidChange(_ obj: Notification) { layoutTextField() }
    func controlTextDidEndEditing(_ obj: Notification) { commitText() }

    func commitText() {
        guard let field, var item = editing else { return }
        item.text = field.currentEditor()?.string ?? field.stringValue
        self.field = nil
        editing = nil
        field.delegate = nil
        field.removeFromSuperview()
        if item.tool == .text {
            let rect = item.textRect
            let x = max(viewport.minX, min(rect.minX, viewport.maxX - rect.width))
            let y = max(viewport.minY, min(rect.minY, viewport.maxY - rect.height))
            item.translate(by: CGSize(width: x - rect.minX, height: y - rect.minY))
        }
        if !item.text.trimmingCharacters(in: .whitespaces).isEmpty || item.tool == .arrow {
            session.document.put(item)
        } else {
            session.document.delete(id: item.id)
        }
        session.changed()
    }
}
