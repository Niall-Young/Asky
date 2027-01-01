import CoreGraphics
import CoreText
import Foundation

// MARK: - Core Value Types & Text Measurement

public enum MermaidFontRole: String, Sendable, Equatable, Hashable {
    case title
    case node
    case nodeBold
    case mono
    case edge
    case caption
}

public enum MermaidSemanticTone: String, Sendable, Equatable, Hashable {
    case neutral
    case primary
    case subtle
    case positive
    case warning
    case negative
    case accentBlue
    case accentPurple
    case accentTeal
}

/// Pure text measurement callback used during layout so both `ContractsTests` and `App`
/// share identical CoreText metrics.
public struct MermaidTextMeasurer: Sendable {
    // Copies of a measurer share metrics. New font/measurement settings get a new identity.
    fileprivate let cacheID = UUID()
    private let measureBlock: @Sendable (String, MermaidFontRole, CGFloat) -> CGSize

    public init(_ block: @escaping @Sendable (String, MermaidFontRole, CGFloat) -> CGSize) {
        self.measureBlock = block
    }

    public func measure(_ text: String, role: MermaidFontRole, maxWidth: CGFloat = 240) -> CGSize {
        measureBlock(text, role, maxWidth)
    }

    public static func fontSize(for role: MermaidFontRole) -> CGFloat {
        switch role {
        case .title: 14.5
        case .node, .nodeBold: 13
        case .mono: 11.5
        case .edge: 11.5
        case .caption: 11
        }
    }

    public static func lineHeight(for role: MermaidFontRole) -> CGFloat {
        ceil(fontSize(for: role) * 1.38)
    }

    public static let coreText = MermaidTextMeasurer { rawText, role, maxWidth in
        let lines = rawText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard !lines.isEmpty else { return CGSize(width: 0, height: lineHeight(for: role)) }

        let size = fontSize(for: role)
        let font: CTFont
        switch role {
        case .title, .nodeBold:
            font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
                ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        case .mono:
            font = CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        case .node, .edge, .caption:
            font = CTFontCreateUIFontForLanguage(.system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        }

        let attrs: [CFString: Any] = [kCTFontAttributeName: font]
        var maxLineWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        let singleLineHeight = lineHeight(for: role)

        for line in lines {
            if line.isEmpty {
                totalHeight += singleLineHeight
                continue
            }
            let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, line as CFString, attrs as CFDictionary)!
            let ctLine = CTLineCreateWithAttributedString(attrStr)
            let naturalWidth = ceil(CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil)))
            if naturalWidth <= maxWidth || maxWidth <= 0 {
                maxLineWidth = max(maxLineWidth, naturalWidth)
                totalHeight += singleLineHeight
            } else {
                let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
                let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                    framesetter,
                    CFRange(location: 0, length: 0),
                    nil,
                    CGSize(width: maxWidth, height: 2000),
                    nil
                )
                maxLineWidth = max(maxLineWidth, ceil(suggested.width))
                totalHeight += max(singleLineHeight, ceil(suggested.height))
            }
        }
        return CGSize(width: maxLineWidth, height: max(singleLineHeight, totalHeight))
    }
}

// MARK: - Unified Vector Scene Graph

public enum MermaidShapeKind: Sendable, Equatable {
    case rectangle
    case rounded
    case stadium
    case subroutine
    case cylinder
    case circle
    case doubleCircle
    case bullseye
    case diamond
    case hexagon
    case parallelogram
    case trapezoid
    case asymmetric
    case note
    case actor
    case compartmentBox(sections: [[String]], headerLines: [String])
    case pieSlice(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat)
}

public enum MermaidLineStyle: Sendable, Equatable {
    case solid
    case dashed
    case thick
}

public enum MermaidMarkerKind: Sendable, Equatable {
    case none
    case arrow
    case openArrow
    case hollowTriangle
    case filledDiamond
    case hollowDiamond
    case circle
    case cross
    case crowsFootOne
    case crowsFootZeroOrOne
    case crowsFootMany
    case crowsFootZeroOrMany
}

public enum MermaidTextAlignment: Sendable, Equatable {
    case leading
    case center
    case trailing
}

public struct MermaidClusterPrimitive: Sendable, Equatable {
    public let id: String
    public let rect: CGRect
    public let title: String
    public let operatorTag: String?
    public let dividers: [(y: CGFloat, label: String?)]
    public let tone: MermaidSemanticTone

    public init(
        id: String,
        rect: CGRect,
        title: String,
        operatorTag: String? = nil,
        dividers: [(y: CGFloat, label: String?)] = [],
        tone: MermaidSemanticTone = .neutral
    ) {
        self.id = id
        self.rect = rect
        self.title = title
        self.operatorTag = operatorTag
        self.dividers = dividers
        self.tone = tone
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.rect == rhs.rect && lhs.title == rhs.title
            && lhs.operatorTag == rhs.operatorTag && lhs.tone == rhs.tone
            && lhs.dividers.count == rhs.dividers.count
            && zip(lhs.dividers, rhs.dividers).allSatisfy { $0.y == $1.y && $0.label == $1.label }
    }
}

public struct MermaidShapePrimitive: Sendable, Equatable {
    public let id: String
    public let kind: MermaidShapeKind
    public let rect: CGRect
    public let label: String
    public let tone: MermaidSemanticTone
    public let filled: Bool

    public init(
        id: String,
        kind: MermaidShapeKind,
        rect: CGRect,
        label: String = "",
        tone: MermaidSemanticTone = .neutral,
        filled: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.rect = rect
        self.label = label
        self.tone = tone
        self.filled = filled
    }
}

public struct MermaidPathPrimitive: Sendable, Equatable {
    public let id: String
    public let points: [CGPoint]
    public let style: MermaidLineStyle
    public let startMarker: MermaidMarkerKind
    public let endMarker: MermaidMarkerKind
    public let tone: MermaidSemanticTone
    public let smoothed: Bool

    public init(
        id: String,
        points: [CGPoint],
        style: MermaidLineStyle = .solid,
        startMarker: MermaidMarkerKind = .none,
        endMarker: MermaidMarkerKind = .arrow,
        tone: MermaidSemanticTone = .subtle,
        smoothed: Bool = true
    ) {
        self.id = id
        self.points = points
        self.style = style
        self.startMarker = startMarker
        self.endMarker = endMarker
        self.tone = tone
        self.smoothed = smoothed
    }
}

public struct MermaidLabelPrimitive: Sendable, Equatable {
    public let text: String
    public let rect: CGRect
    public let role: MermaidFontRole
    public let alignment: MermaidTextAlignment
    public let tone: MermaidSemanticTone
    public let hasPillBackground: Bool

    public init(
        text: String,
        rect: CGRect,
        role: MermaidFontRole = .node,
        alignment: MermaidTextAlignment = .center,
        tone: MermaidSemanticTone = .primary,
        hasPillBackground: Bool = false
    ) {
        self.text = text
        self.rect = rect
        self.role = role
        self.alignment = alignment
        self.tone = tone
        self.hasPillBackground = hasPillBackground
    }
}

public struct MermaidScene: Sendable, Equatable {
    public let kind: MermaidDiagram.Kind
    public let canvasSize: CGSize
    public let title: String?
    public let clusters: [MermaidClusterPrimitive]
    public let shapes: [MermaidShapePrimitive]
    public let paths: [MermaidPathPrimitive]
    public let labels: [MermaidLabelPrimitive]

    public init(
        kind: MermaidDiagram.Kind,
        canvasSize: CGSize,
        title: String?,
        clusters: [MermaidClusterPrimitive],
        shapes: [MermaidShapePrimitive],
        paths: [MermaidPathPrimitive],
        labels: [MermaidLabelPrimitive]
    ) {
        self.kind = kind
        self.canvasSize = canvasSize
        self.title = title
        self.clusters = clusters
        self.shapes = shapes
        self.paths = paths
        self.labels = labels
    }
}

// MARK: - Chat layout reuse

/// Keep the last measured scene per source. Style includes any presentation
/// parameters that can change metrics independently of the measurer.
@MainActor
public final class MermaidSceneCache<Style: Equatable> {
    private struct Entry {
        let diagram: MermaidDiagram?
        let style: Style
        let measurerID: UUID
        let scene: MermaidScene?
    }

    private let capacity: Int
    private let parse: (String) -> MermaidDiagram?
    private var entries: [String: Entry] = [:]
    private var recency: [String] = []

    public init(capacity: Int = 24, parse: @escaping (String) -> MermaidDiagram? = MermaidDiagram.parse) {
        self.capacity = max(1, capacity)
        self.parse = parse
    }

    public func scene(for source: String, style: Style, measurer: MermaidTextMeasurer = .coreText) -> MermaidScene? {
        guard source.utf8.count <= 64 * 1024 else { return parse(source)?.layout(measurer: measurer) }

        let diagram: MermaidDiagram?
        if let entry = entries[source] {
            recency.removeAll { $0 == source }
            recency.append(source)
            if entry.style == style, entry.measurerID == measurer.cacheID { return entry.scene }
            diagram = entry.diagram
        } else {
            diagram = parse(source)
        }

        let scene = diagram?.layout(measurer: measurer)
        // Fan-out and long edges can amplify even a short source into a large scene.
        if let scene, scene.shapes.count + scene.labels.count + scene.clusters.count
            + scene.paths.reduce(0, { $0 + $1.points.count }) > 8192 {
            return scene
        }
        if entries[source] == nil {
            if recency.count == capacity { entries.removeValue(forKey: recency.removeFirst()) }
            recency.append(source)
        }
        entries[source] = Entry(diagram: diagram, style: style, measurerID: measurer.cacheID, scene: scene)
        return scene
    }
}
