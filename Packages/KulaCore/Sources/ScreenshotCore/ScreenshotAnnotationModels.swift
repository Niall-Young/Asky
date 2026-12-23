import CoreGraphics
import CoreText
import Foundation

public enum ScreenshotAnnotationTool: String, CaseIterable, Sendable {
    case select, rectangle, roundedRectangle, ellipse, line, arrow, pen, highlighter
    case text, stepNumber, mosaic, spotlight, magnifier
}

public enum ScreenshotAnnotationColor: CaseIterable, Sendable {
    case red, orange, yellow, green, blue, violet, white, black

    public var cgColor: CGColor {
        let rgb: Int = switch self {
        case .red: 0xff3548
        case .orange: 0xff8a1c
        case .yellow: 0xffdc24
        case .green: 0x14c77a
        case .blue: 0x147aff
        case .violet: 0xa550fa
        case .white: 0xffffff
        case .black: 0x121318
        }
        return CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    var contrast: CGColor {
        switch self {
        case .yellow, .green, .orange, .white: Self.black.cgColor
        default: Self.white.cgColor
        }
    }
}

public struct ScreenshotAnnotationStyle: Equatable, Sendable {
    public enum Arrow: CaseIterable, Sendable { case solid, hollow, curve, elbow, callout }
    public enum Privacy: Sendable { case pixelate, blur }

    public var color: ScreenshotAnnotationColor = .red
    public var lineWidth: CGFloat = 3
    public var fontSize: CGFloat = 20
    public var strength: CGFloat = 12
    public var filled = false
    public var textBackground = false
    public var arrow: Arrow = .solid
    public var privacy: Privacy = .pixelate
    public var brush = false

    public init() {}
}

/// All geometry lives in logical points, Y up, with the origin at the image's lower left.
/// A crop may retain its original display coordinates by using a nonzero renderer viewport.
public struct ScreenshotAnnotation: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let tool: ScreenshotAnnotationTool
    public var style: ScreenshotAnnotationStyle
    public var start: CGPoint
    public var end: CGPoint
    public var bend: CGPoint?
    public var samples: [CGPoint] = []
    public var text = ""
    public fileprivate(set) var number = 0

    public init(tool: ScreenshotAnnotationTool, start: CGPoint, end: CGPoint? = nil,
                style: ScreenshotAnnotationStyle = .init()) {
        id = UUID()
        self.tool = tool
        self.start = start
        self.end = end ?? start
        self.style = style
    }

    public var isStroke: Bool {
        tool == .pen || tool == .highlighter || (tool == .mosaic && style.brush)
    }

    public var hasText: Bool { tool == .text || (tool == .arrow && style.arrow == .callout) }

    public var strokeWidth: CGFloat {
        switch tool {
        case .highlighter: style.lineWidth * 5
        case .mosaic: style.lineWidth * 8
        default: style.lineWidth
        }
    }

    var line: CTLine {
        let size = max(1, style.fontSize)
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let value = tool == .stepNumber ? String(number) : text
        return CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
    }

    public var textRect: CGRect {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let size = CGSize(width: ceil(width) + 12, height: ceil(ascent + descent) + 6)
        let x = tool == .arrow && end.x > start.x ? start.x - size.width : start.x
        return CGRect(x: x, y: start.y - size.height / 2, width: size.width, height: size.height)
    }

    public var control: CGPoint {
        if let bend { return bend }
        if style.arrow == .elbow { return CGPoint(x: start.x, y: end.y) }
        return CGPoint(x: (start.x + end.x) / 2 - (end.y - start.y) / 3,
                       y: (start.y + end.y) / 2 + (end.x - start.x) / 3)
    }

    var path: CGPath {
        let p = CGMutablePath()
        p.move(to: start)
        if isStroke {
            for sample in samples { p.addLine(to: sample) }
        } else if tool == .arrow {
            switch style.arrow {
            case .curve:
                p.addQuadCurve(to: end, control: control)
                return p
            case .elbow: p.addLine(to: control)
            default: break
            }
        }
        p.addLine(to: end)
        return p
    }

    var arrowHead: CGPath {
        let from = style.arrow == .curve || style.arrow == .elbow ? control : start
        let base = from == end ? start : from
        let angle = atan2(end.y - base.y, end.x - base.x)
        let length = min(max(10, style.lineWidth * 4.5), hypot(end.x - start.x, end.y - start.y) * 0.7)
        let head = CGMutablePath()
        head.move(to: end)
        for a in [angle - 0.48, angle + 0.48] {
            head.addLine(to: CGPoint(x: end.x - cos(a) * length, y: end.y - sin(a) * length))
        }
        head.closeSubpath()
        return head
    }

    public var bounds: CGRect {
        switch tool {
        case .text: return textRect
        case .stepNumber:
            let r = max(style.fontSize * 0.84, textRect.width / 2)
            return CGRect(x: start.x - r, y: start.y - r, width: r * 2, height: r * 2)
        case .line, .arrow, .pen, .highlighter: return path.boundingBoxOfPath
        case .mosaic where style.brush: return path.boundingBoxOfPath
        case .magnifier:
            let r = hypot(end.x - start.x, end.y - start.y)
            return CGRect(x: start.x - r, y: start.y - r, width: 2 * r, height: 2 * r)
        default:
            return CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        }
    }

    public var handles: [CGPoint] {
        switch tool {
        case .text, .stepNumber, .select: return []
        case .magnifier: return [end]
        case .line: return [start, end]
        case .arrow:
            return style.arrow == .curve || style.arrow == .elbow ? [start, end, control] : [start, end]
        default:
            let r = bounds
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        }
    }

    public mutating func translate(by delta: CGSize) {
        transformPoints { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) }
    }

    private mutating func transformPoints(_ transform: (CGPoint) -> CGPoint) {
        start = transform(start)
        end = transform(end)
        bend = bend.map(transform)
        samples = samples.map(transform)
    }

    public static func constrained(_ point: CGPoint, from anchor: CGPoint, angle: Bool) -> CGPoint {
        let dx = point.x - anchor.x
        let dy = point.y - anchor.y
        if angle {
            let step = CGFloat.pi / 4
            let theta = (atan2(dy, dx) / step).rounded() * step
            let length = hypot(dx, dy)
            return CGPoint(x: anchor.x + length * cos(theta), y: anchor.y + length * sin(theta))
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: anchor.x + (dx < 0 ? -side : side), y: anchor.y + (dy < 0 ? -side : side))
    }

    public mutating func adjust(handle: Int, to point: CGPoint, constrained: Bool = false) {
        let corners = handles
        guard corners.indices.contains(handle) else { return }
        if tool == .magnifier { end = point; return }
        if tool == .line || tool == .arrow {
            if handle == 2 { bend = point; return }
            let target = constrained ? Self.constrained(point, from: corners[1 - handle], angle: true) : point
            if handle == 0 { start = target } else { end = target }
            return
        }
        let fixed = corners[(handle + 2) % 4]
        let target = constrained ? Self.constrained(point, from: fixed, angle: false) : point
        if !isStroke { start = fixed; end = target; return }
        let dx = corners[handle].x - fixed.x
        let dy = corners[handle].y - fixed.y
        let sx = dx == 0 ? 1 : (target.x - fixed.x) / dx
        let sy = dy == 0 ? 1 : (target.y - fixed.y) / dy
        transformPoints { CGPoint(x: fixed.x + ($0.x - fixed.x) * sx, y: fixed.y + ($0.y - fixed.y) * sy) }
    }

    func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        if hasText && textRect.contains(point) { return true }
        if tool == .arrow && arrowHead.contains(point) { return true }
        if isStroke || tool == .line || tool == .arrow {
            return path.copy(strokingWithWidth: strokeWidth + 2 * tolerance, lineCap: .round,
                             lineJoin: .round, miterLimit: 1).contains(point)
        }
        let rect = bounds.insetBy(dx: -tolerance, dy: -tolerance)
        switch tool {
        case .ellipse, .magnifier, .stepNumber: return CGPath(ellipseIn: rect, transform: nil).contains(point)
        default: return rect.contains(point)
        }
    }
}

public struct ScreenshotAnnotationDocument: Equatable, Sendable {
    private struct State: Equatable, Sendable {
        var items: [ScreenshotAnnotation] = []
        var selection: UUID?
    }

    private var state = State()
    private var past: [State] = []
    private var future: [State] = []

    public init() {}
    public var annotations: [ScreenshotAnnotation] { state.items }
    public var selectedID: UUID? { state.selection }
    public var selected: ScreenshotAnnotation? { annotations.first { $0.id == selectedID } }
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public func hitTest(at point: CGPoint, tolerance: CGFloat = 5) -> UUID? {
        annotations.last { $0.contains(point, tolerance: tolerance) }?.id
    }

    public mutating func select(_ id: UUID?) {
        state.selection = annotations.first { $0.id == id }?.id
    }

    /// Commit once on mouse-up. Drag previews never enter history.
    public mutating func put(_ annotation: ScreenshotAnnotation) {
        guard annotation.tool != .select else { return }
        var next = state
        if let i = next.items.firstIndex(where: { $0.id == annotation.id }) {
            guard next.items[i] != annotation else { return }
            next.items[i] = annotation
        } else {
            next.items.append(annotation)
        }
        next.selection = annotation.id
        commit(next)
    }

    public mutating func delete(id: UUID) {
        guard annotations.contains(where: { $0.id == id }) else { return }
        var next = state
        next.items.removeAll { $0.id == id }
        if next.selection == id { next.selection = nil }
        commit(next)
    }

    public mutating func translate(id: UUID, delta: CGSize) {
        guard var item = annotations.first(where: { $0.id == id }) else { return }
        item.translate(by: delta)
        put(item)
    }

    public mutating func adjust(id: UUID, handle: Int, to point: CGPoint, constrained: Bool = false) {
        guard var item = annotations.first(where: { $0.id == id }) else { return }
        item.adjust(handle: handle, to: point, constrained: constrained)
        put(item)
    }

    public mutating func updateStyle(id: UUID, style: ScreenshotAnnotationStyle) {
        guard var item = annotations.first(where: { $0.id == id }) else { return }
        item.style = style
        put(item)
    }

    private mutating func commit(_ next: State) {
        past.append(state)
        future.removeAll()
        state = next
        var number = 0
        for i in state.items.indices where state.items[i].tool == .stepNumber {
            number += 1
            state.items[i].number = number
        }
    }

    public mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(state)
        state = previous
    }

    public mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(state)
        state = next
    }
}
