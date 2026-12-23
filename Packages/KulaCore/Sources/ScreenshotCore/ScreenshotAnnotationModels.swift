import CoreGraphics
import CoreText
import Foundation

public enum ScreenshotAnnotationTool: String, CaseIterable, Sendable {
    case rectangle, roundedRectangle, ellipse, line, arrow, pen, highlighter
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

    public var contrast: CGColor {
        switch self {
        case .yellow, .green, .orange, .white: Self.black.cgColor
        default: Self.white.cgColor
        }
    }
}

public struct ScreenshotAnnotationStyle: Equatable, Sendable {
    public enum Privacy: Sendable { case pixelate, blur }

    public var color: ScreenshotAnnotationColor = .red
    public var lineWidth: CGFloat = 3
    public var fontSize: CGFloat = 20
    public var strength: CGFloat = 12
    public var filled = false
    public var textBackground = false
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
        return CGRect(x: start.x, y: start.y - size.height / 2, width: size.width, height: size.height)
    }

    var path: CGPath {
        let p = CGMutablePath()
        p.move(to: start)
        if isStroke {
            for sample in samples { p.addLine(to: sample) }
        }
        p.addLine(to: end)
        return p
    }

    var shapePath: CGPath {
        let rect = bounds
        switch tool {
        case .ellipse:
            return CGPath(ellipseIn: rect, transform: nil)
        case .roundedRectangle:
            let radius = min(14, min(rect.width, rect.height) / 4)
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        default:
            return CGPath(rect: rect, transform: nil)
        }
    }

    /// A single filled outline keeps the tapered shaft and head seamless at any scale.
    var arrowPath: CGPath {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        let outline = CGMutablePath()
        outline.move(to: start)
        guard length > 0 else { return outline }
        let head = min(max(10, strokeWidth * 5.5), length * 0.6)
        let ux = dx / length
        let uy = dy / length
        func point(back: CGFloat, side: CGFloat) -> CGPoint {
            CGPoint(x: end.x - ux * back - uy * side, y: end.y - uy * back + ux * side)
        }
        outline.addLine(to: point(back: head * 0.78, side: head * 0.17))
        outline.addLine(to: point(back: head, side: head * 0.48))
        outline.addLine(to: end)
        outline.addLine(to: point(back: head, side: -head * 0.48))
        outline.addLine(to: point(back: head * 0.78, side: -head * 0.17))
        outline.closeSubpath()
        return outline
    }

    public var bounds: CGRect {
        switch tool {
        case .text: return textRect
        case .stepNumber:
            let r = max(style.fontSize * 0.84, textRect.width / 2)
            return CGRect(x: start.x - r, y: start.y - r, width: r * 2, height: r * 2)
        case .arrow: return arrowPath.boundingBoxOfPath
        case .line, .pen, .highlighter: return path.boundingBoxOfPath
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
        case .text, .stepNumber: return []
        case .magnifier: return [end]
        case .line, .arrow: return [start, end]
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
        if tool == .arrow {
            let outline = arrowPath
            return outline.contains(point) || (tolerance > 0 && outline.copy(
                strokingWithWidth: 2 * tolerance, lineCap: .round, lineJoin: .round, miterLimit: 1
            ).contains(point))
        }
        func hitsStroke(_ outline: CGPath) -> Bool {
            outline.copy(strokingWithWidth: strokeWidth + 2 * tolerance, lineCap: .round,
                         lineJoin: .round, miterLimit: 1).contains(point)
        }
        if isStroke || tool == .line { return hitsStroke(path) }
        switch tool {
        case .rectangle, .roundedRectangle, .ellipse, .spotlight:
            let outline = shapePath
            return (style.filled && outline.contains(point)) || hitsStroke(outline)
        default: break
        }
        let rect = bounds.insetBy(dx: -tolerance, dy: -tolerance)
        switch tool {
        case .magnifier, .stepNumber: return CGPath(ellipseIn: rect, transform: nil).contains(point)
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
