import AppKit
import CoreText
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

    func commitCornerRadius(_ item: ScreenshotAnnotation) {
        document.put(item)
        presets[.roundedRectangle] = item.style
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

private final class AnnotationTextView: NSTextView {
    var finish: (() -> Void)?
    var discard: (() -> Void)?

    override func cursorUpdate(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }
        super.mouseMoved(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 36, 76:
            if event.modifierFlags.contains(.shift) { insertNewlineIgnoringFieldEditor(nil) }
            else { insertNewline(nil) }
        case 53: cancelOperation(nil)
        default: super.keyDown(with: event)
        }
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        insertText("\n", replacementRange: selectedRange())
    }

    override func insertNewline(_ sender: Any?) {
        if !hasMarkedText() { finish?() }
    }

    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender) } else { discard?() }
    }
}

final class ScreenshotAnnotationCanvasView: NSView, NSTextViewDelegate {
    private enum Drag {
        case create
        case cornerRadius(ScreenshotAnnotation)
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
    private var field: AnnotationTextView?
    private let baseImageLayer = CALayer()
    private var resizeRedraw: Task<Void, Never>?
    private var showsBaseImage: Bool { draft == nil && editing == nil && session.document.annotations.isEmpty }
    private var viewport: CGRect { renderer.viewport }
    private var hasViewport: Bool {
        viewport.width > 0 && viewport.height > 0 && viewport.width.isFinite && viewport.height.isFinite
    }
    private var scale: CGFloat { hasViewport ? max(0.001, bounds.width / viewport.width) : 1 }
    var isEditingText: Bool { field != nil }
    var onBeginText: (() -> Void)?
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
        if !inOverlay {
            layer?.isOpaque = false
            layer?.backgroundColor = CGColor.clear
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            layerContentsPlacement = .scaleAxesIndependently
            baseImageLayer.contentsGravity = .resize
            layer?.addSublayer(baseImageLayer)
            updateBaseImageLayer()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    private func updateBaseImageLayer() {
        guard !inOverlay else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseImageLayer.frame = bounds
        baseImageLayer.contents = renderer.image
        baseImageLayer.isHidden = !showsBaseImage
        CATransaction.commit()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard !inOverlay, changed else { return }
        updateBaseImageLayer()
        resizeRedraw?.cancel()
        guard !showsBaseImage else { return }
        // Stretch the current backing store during a slider drag, then redraw at native resolution.
        resizeRedraw = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            self?.needsDisplay = true
        }
    }

    func recrop(image: CGImage, viewport: CGRect) {
        commitText()
        renderer = ScreenshotAnnotationRenderer(image: image, viewport: viewport)
        updateBaseImageLayer()
        needsDisplay = true
    }

    func output() -> CGImage? {
        commitText()
        return renderer.render(session.document)
    }

    private func logical(_ point: CGPoint) -> CGPoint {
        guard hasViewport else { return .zero }
        return CGPoint(x: viewport.minX + point.x / scale, y: viewport.minY + point.y * viewport.height / max(1, bounds.height))
    }

    private func handle(at point: CGPoint) -> Int? {
        session.document.selected?.handles.firstIndex { hypot($0.x - point.x, $0.y - point.y) <= 7 / scale }
    }

    private func hitsRadius(_ point: CGPoint) -> Bool {
        guard let handle = session.document.selected?.cornerRadiusHandle(minInset: 14 / scale) else { return false }
        return hypot(handle.x - point.x, handle.y - point.y) <= 7 / scale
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
        if field != nil || hitsRadius(p) || handle(at: p) != nil || session.document.hitTest(at: p, tolerance: 5 / scale) != nil {
            return self
        }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hasViewport, let graphics = NSGraphicsContext.current, !bounds.isEmpty else { return }
        if !inOverlay {
            updateBaseImageLayer()
            if showsBaseImage && graphics.isDrawingToScreen { return }
        }
        let ctx = graphics.cgContext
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
            ctx.setStrokeColor(DSColor.Overlay.annotationGuide)
            ctx.setLineWidth(DSBorderWidth.regular)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(field.frame.insetBy(dx: -0.5, dy: -0.5))
        }
    }

    private func drawSelection(for item: ScreenshotAnnotation, in ctx: CGContext) {
        let creating = if case .create = drag { true } else { false }
        if creating && item.tool != .text { return }
        let unit = 1 / scale
        ctx.setLineWidth(unit)
        let border = ScreenshotAnnotationColor.blue.cgColor
        ctx.setStrokeColor(border)
        let handles = item.handles
        if item.tool == .text || handles.isEmpty {
            ctx.saveGState()
            ctx.setLineDash(phase: 0, lengths: [4 * unit, 3 * unit])
            let outline = creating ? CGRect(origin: item.start, size: CGSize(
                width: item.end.x - item.start.x, height: item.end.y - item.start.y)).standardized
                : item.bounds.insetBy(dx: -2 * unit, dy: -2 * unit)
            ctx.stroke(outline)
            ctx.restoreGState()
            if creating { return }
        }
        ctx.setFillColor(DSColor.Overlay.screenshotEdge)
        func drawHandle(_ point: CGPoint) {
            let dot = CGRect(x: point.x - 4 * unit, y: point.y - 4 * unit, width: 8 * unit, height: 8 * unit)
            ctx.fillEllipse(in: dot)
            ctx.strokeEllipse(in: dot)
        }
        for point in handles { drawHandle(point) }
        if let point = item.cornerRadiusHandle(minInset: 14 * unit) {
            drawHandle(point)
            ctx.setFillColor(border)
            ctx.fillEllipse(in: CGRect(x: point.x - 2 * unit, y: point.y - 2 * unit, width: 4 * unit, height: 4 * unit))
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
        if let selected = session.document.selected, hitsRadius(anchor) {
            drag = .cornerRadius(selected)
            draft = selected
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
        case .cornerRadius(var item):
            if point != anchor { item.adjustCornerRadius(to: point) }
            draft = item
        case .create:
            if draft?.tool == .text {
                draft?.end = point
            } else if draft?.isStroke == true {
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
        if case .cornerRadius = drag {
            session.commitCornerRadius(item)
            return
        }
        if case .create = drag {
            if item.tool == .text {
                beginText(newTextRegion(item))
                return
            }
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

    private func newTextRegion(_ draft: ScreenshotAnnotation) -> ScreenshotAnnotation {
        var item = draft
        let dx = draft.end.x - anchor.x
        let dy = draft.end.y - anchor.y
        if max(abs(dx), abs(dy)) * scale < 12 {
            let minimum = min(bounds.width, max(120, item.style.fontSize * scale * 5))
            item.start.x = min(anchor.x, viewport.maxX - minimum / scale)
            item.end = item.start
            item.textMaxWidth = viewport.maxX - item.start.x
        } else {
            let rect = CGRect(origin: anchor, size: CGSize(width: dx, height: dy)).standardized.intersection(viewport)
            let width = min(viewport.width, max(item.minTextBoxWidth, rect.width))
            let height = min(viewport.height, max(item.singleLineHeight, rect.height))
            let x = min(rect.minX, viewport.maxX - width)
            let y = max(rect.maxY, viewport.minY + height)
            item.start = CGPoint(x: x, y: y)
            item.end = CGPoint(x: x + width, y: y - height)
        }
        return item
    }

    private func beginText(_ item: ScreenshotAnnotation) {
        let input = AnnotationTextView(frame: .zero)
        editing = item
        field = input
        input.isRichText = false
        input.isHorizontallyResizable = false
        input.isVerticallyResizable = true
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.heightTracksTextView = false
        input.textContainer?.lineFragmentPadding = 0
        input.textContainer?.lineBreakMode = .byWordWrapping
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byWordWrapping
        input.defaultParagraphStyle = paragraph
        input.string = item.text
        input.drawsBackground = false
        input.backgroundColor = .clear
        input.focusRingType = .none
        input.textColor = NSColor(cgColor: item.style.textBackground ? item.style.color.contrast : item.style.color.cgColor)
            ?? .labelColor
        input.insertionPointColor = input.textColor ?? .labelColor
        if item.style.textBackground {
            input.wantsLayer = true
            input.layer?.backgroundColor = item.style.color.cgColor
        }
        addSubview(input)
        layoutTextEditor()
        input.finish = { [weak self] in self?.commitText() }
        input.discard = { [weak self] in self?.endText(commit: false) }
        input.delegate = self
        onBeginText?()
        window?.makeFirstResponder(input)
        input.selectAll(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(markedSelectionChanged(_:)),
                                               name: NSTextView.didChangeSelectionNotification, object: input)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutTextEditor()
    }

    private func layoutTextEditor() {
        guard hasViewport, let field, var item = editing, !bounds.isEmpty else { return }
        let size = max(10, item.style.fontSize * scale)
        if field.font?.pointSize != size {
            field.font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) as NSFont?
        }
        let inset = NSSize(width: ScreenshotAnnotation.textPaddingX * scale,
                           height: ScreenshotAnnotation.textPaddingY * scale)
        if field.textContainerInset != inset { field.textContainerInset = inset }
        // Match the annotation renderer's image-space radius even at fractional zoom.
        if item.style.textBackground { field.layer?.cornerRadius = DSRadius.annotationText * scale }
        item.text = field.string
        let rect = item.textRect
        let width = min(bounds.width, max(item.start == item.end ? 28 : 0, rect.width * scale))
        let x = (rect.minX - viewport.minX) * scale
        let top = (rect.maxY - viewport.minY) * bounds.height / viewport.height
        let height = min(bounds.height, rect.height * scale)
        let frame = CGRect(x: max(0, min(x, bounds.width - width)), y: max(0, min(top - height, bounds.height - height)),
                           width: width, height: height)
        // Keep AppKit's vertical autoresizing from shrinking the user's empty region.
        if field.frame != frame {
            field.minSize = NSSize(width: 0, height: height)
            field.maxSize = NSSize(width: bounds.width, height: bounds.height)
            field.frame = frame
            needsDisplay = true
        }
    }

    @objc private func markedSelectionChanged(_ notification: Notification) {
        if field?.hasMarkedText() == true { layoutTextEditor() }
    }

    func textDidChange(_ notification: Notification) { layoutTextEditor() }
    func textDidEndEditing(_ notification: Notification) { commitText() }

    func commitText() { endText(commit: true) }

    private func endText(commit: Bool) {
        guard let field, var item = editing else { return }
        NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: field)
        item.text = field.string
        self.field = nil
        editing = nil
        field.delegate = nil
        field.removeFromSuperview()
        defer { session.changed() }
        guard commit else { return }
        if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rect = item.textRect
            let x = max(viewport.minX, min(rect.minX, viewport.maxX - rect.width))
            let y = max(viewport.minY, min(rect.minY, viewport.maxY - rect.height))
            item.translate(by: CGSize(width: x - rect.minX, height: y - rect.minY))
            session.document.put(item)
        } else {
            session.document.delete(id: item.id)
        }
    }
}
