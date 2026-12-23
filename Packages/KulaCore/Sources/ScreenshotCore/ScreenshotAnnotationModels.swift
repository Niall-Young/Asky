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
    public var cornerRadius: CGFloat = 14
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
    public var textMaxWidth: CGFloat?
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

    public static let textPaddingX: CGFloat = 6
    public static let textPaddingY: CGFloat = 4
    public var minTextBoxWidth: CGFloat { max(40, style.fontSize * 2) }

    private var textFont: CTFont {
        let size = max(1, style.fontSize)
        return CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    public var singleLineHeight: CGFloat {
        let font = textFont
        return ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)) + 2 * Self.textPaddingY
    }

    private var textAttributes: [NSAttributedString.Key: Any] {
        [.init(kCTFontAttributeName as String): textFont,
         .init(kCTForegroundColorFromContextAttributeName as String): true]
    }

    var numberLine: CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: textAttributes))
    }

    private static func paragraphStyle() -> CTParagraphStyle {
        var alignment = CTTextAlignment.left
        var wrapping = CTLineBreakMode.byWordWrapping
        return withUnsafePointer(to: &alignment) { align in
            withUnsafePointer(to: &wrapping) { mode in
                let settings = [
                    CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: align),
                    CTParagraphStyleSetting(spec: .lineBreakMode, valueSize: MemoryLayout<CTLineBreakMode>.size, value: mode),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
    }

    var textLayout: (rect: CGRect, framesetter: CTFramesetter) {
        var attributes = textAttributes
        attributes[.init(kCTParagraphStyleAttributeName as String)] = Self.paragraphStyle()
        // CoreText omits an empty final paragraph. Give it a zero-width glyph with the same font.
        let value = text.isEmpty || text.last?.isNewline == true ? text + "\u{200B}" : text
        let framesetter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        func measure(_ width: CGFloat) -> CGSize {
            CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), nil,
                CGSize(width: width, height: CGFloat.greatestFiniteMagnitude), nil)
        }
        let boxed = start != end
        let padding = 2 * Self.textPaddingX
        let width: CGFloat
        if boxed {
            width = max(minTextBoxWidth, abs(end.x - start.x))
        } else {
            let natural = ceil(measure(.greatestFiniteMagnitude).width) + padding
            width = min(natural, textMaxWidth ?? natural)
        }
        let size = measure(max(1, width - padding))
        let lineHeight = singleLineHeight
        let height = max(abs(end.y - start.y), lineHeight, ceil(size.height) + 2 * Self.textPaddingY)
        let top = boxed ? max(start.y, end.y) : start.y + lineHeight / 2
        return (CGRect(x: min(start.x, end.x), y: top - height, width: width, height: height), framesetter)
    }

    public var textRect: CGRect { textLayout.rect }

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
            let radius = effectiveCornerRadius
            guard radius > 0, !rect.isEmpty else { return CGPath(rect: rect, transform: nil) }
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
            let width = CGFloat(CTLineGetTypographicBounds(numberLine, nil, nil, nil))
            let r = max(style.fontSize * 0.84, ceil(width) / 2 + Self.textPaddingX)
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

    public var effectiveCornerRadius: CGFloat {
        guard tool == .roundedRectangle else { return 0 }
        let rect = bounds
        return min(max(0, style.cornerRadius), min(rect.width, rect.height) / 2)
    }

    public func cornerRadiusHandle(minInset: CGFloat = 12) -> CGPoint? {
        guard tool == .roundedRectangle else { return nil }
        let rect = bounds
        let size = min(rect.width, rect.height)
        guard size >= minInset * 2.5 else { return nil }
        let d = min(size / 2, max(minInset, effectiveCornerRadius))
        return CGPoint(x: rect.minX + d, y: rect.maxY - d)
    }

    public mutating func adjustCornerRadius(to point: CGPoint) {
        guard tool == .roundedRectangle else { return }
        let rect = bounds
        let projected = ((point.x - rect.minX) + (rect.maxY - point.y)) / 2
        style.cornerRadius = min(min(rect.width, rect.height) / 2, max(0, projected.rounded()))
    }

    private static let arcInsetFactor: CGFloat = 1 - sqrt(2) / 2

    private func corners(in r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    public var handles: [CGPoint] {
        switch tool {
        case .stepNumber: return []
        case .magnifier: return [end]
        case .line, .arrow: return [start, end]
        case .roundedRectangle:
            let inset = effectiveCornerRadius * Self.arcInsetFactor
            return corners(in: bounds.insetBy(dx: inset, dy: inset))
        default: return corners(in: bounds)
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
        let corners = tool == .roundedRectangle ? corners(in: bounds) : handles
        guard corners.indices.contains(handle) else { return }
        if tool == .magnifier { end = point; return }
        if tool == .line || tool == .arrow {
            let target = constrained ? Self.constrained(point, from: corners[1 - handle], angle: true) : point
            if handle == 0 { start = target } else { end = target }
            return
        }
        let fixed = corners[(handle + 2) % 4]
        if tool == .roundedRectangle || tool == .text {
            var w = abs(point.x - fixed.x)
            var h = abs(point.y - fixed.y)
            if tool == .roundedRectangle {
                // Invert the arc inset. When the radius is limited by the shorter side,
                // the pointer spans (1 - k/2) of that side.
                let k = Self.arcInsetFactor
                let radius = max(0, style.cornerRadius)
                let inset = min(w, h) + k * radius >= 2 * radius
                    ? k * radius : k * (min(w, h) / (1 - k / 2)) / 2
                w += inset
                h += inset
            } else {
                w = max(minTextBoxWidth, w)
                h = max(singleLineHeight, h)
                textMaxWidth = nil
            }
            if constrained { w = max(w, h); h = w }
            start = fixed
            end = CGPoint(x: fixed.x + (point.x < fixed.x ? -w : w),
                          y: fixed.y + (point.y < fixed.y ? -h : h))
            return
        }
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
