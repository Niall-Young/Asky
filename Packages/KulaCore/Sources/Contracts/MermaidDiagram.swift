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

// MARK: - Mermaid AST

public struct MermaidDiagram: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case flowchart
        case sequence
        case state
        case classDiagram
        case erDiagram
        case pie
        case timeline
    }

    public enum Direction: String, Sendable, Equatable {
        case topDown = "TD"
        case bottomTop = "BT"
        case leftRight = "LR"
        case rightLeft = "RL"

        public var isHorizontal: Bool { self == .leftRight || self == .rightLeft }
        public var isReversed: Bool { self == .bottomTop || self == .rightLeft }
    }

    public enum NodeShape: Sendable, Equatable {
        case rectangle, rounded, stadium, subroutine, cylinder, circle, doubleCircle
        case diamond, hexagon, parallelogram, trapezoid, asymmetric
        case startCircle, endBullseye
    }

    public struct FlowNode: Sendable, Equatable {
        public let id: String
        public var label: String
        public var shape: NodeShape
        public var subgraphID: String?
        public var descriptionLines: [String]
    }

    public struct FlowEdge: Sendable, Equatable {
        public let from: String
        public let to: String
        public let label: String?
        public let style: MermaidLineStyle
        public let startMarker: MermaidMarkerKind
        public let endMarker: MermaidMarkerKind
    }

    public struct FlowSubgraph: Sendable, Equatable {
        public let id: String
        public let title: String
        public var nodeIDs: [String]
    }

    public struct FlowchartModel: Sendable, Equatable {
        public let direction: Direction
        public let nodes: [FlowNode]
        public let edges: [FlowEdge]
        public let subgraphs: [FlowSubgraph]
    }

    public struct SequenceParticipant: Sendable, Equatable {
        public let id: String
        public let label: String
        public let isActor: Bool
    }

    public enum SequenceEvent: Sendable, Equatable {
        case message(
            from: String,
            to: String,
            text: String,
            style: MermaidLineStyle,
            marker: MermaidMarkerKind,
            activateTarget: Bool,
            deactivateSource: Bool
        )
        case note(placement: NotePlacement, participants: [String], text: String)
        case activate(participant: String)
        case deactivate(participant: String)
        case groupStart(kind: String, label: String)
        case groupBranch(kind: String, label: String)
        case groupEnd
    }

    public enum NotePlacement: Sendable, Equatable {
        case leftOf, rightOf, over
    }

    public struct SequenceModel: Sendable, Equatable {
        public let autonumber: Bool
        public let participants: [SequenceParticipant]
        public let events: [SequenceEvent]
    }

    public struct CompartmentNode: Sendable, Equatable {
        public let id: String
        public var title: String
        public var stereotype: String?
        public var attributes: [String]
        public var methods: [String]
    }

    public struct CompartmentModel: Sendable, Equatable {
        public let isER: Bool
        public let direction: Direction
        public let nodes: [CompartmentNode]
        public let edges: [FlowEdge]
    }

    public struct PieSlice: Sendable, Equatable {
        public let label: String
        public let value: Double
    }

    public struct PieModel: Sendable, Equatable {
        public let title: String?
        public let showData: Bool
        public let slices: [PieSlice]
    }

    public struct TimelinePeriod: Sendable, Equatable {
        public let period: String
        public let events: [String]
        public let section: String?
    }

    public struct TimelineModel: Sendable, Equatable {
        public let title: String?
        public let periods: [TimelinePeriod]
    }

    public enum Content: Sendable, Equatable {
        case flowchart(FlowchartModel)
        case sequence(SequenceModel)
        case state(FlowchartModel)
        case classDiagram(CompartmentModel)
        case erDiagram(CompartmentModel)
        case pie(PieModel)
        case timeline(TimelineModel)
    }

    public let kind: Kind
    public let content: Content

    public static func parse(_ source: String) -> MermaidDiagram? {
        let lines = preprocessLines(source)
        guard let first = lines.first else { return nil }
        let rest = Array(lines.dropFirst())
        let lower = first.lowercased()

        if lower.hasPrefix("flowchart") || lower.hasPrefix("graph") {
            guard let model = parseFlowchart(header: first, lines: rest) else { return nil }
            return MermaidDiagram(kind: .flowchart, content: .flowchart(model))
        }
        if lower == "sequencediagram" || lower.hasPrefix("sequencediagram ") {
            guard let model = parseSequence(lines: rest) else { return nil }
            return MermaidDiagram(kind: .sequence, content: .sequence(model))
        }
        if lower.hasPrefix("statediagram") {
            guard let model = parseStateDiagram(lines: rest) else { return nil }
            return MermaidDiagram(kind: .state, content: .state(model))
        }
        if lower.hasPrefix("classdiagram") {
            guard let model = parseClassDiagram(lines: rest) else { return nil }
            return MermaidDiagram(kind: .classDiagram, content: .classDiagram(model))
        }
        if lower.hasPrefix("erdiagram") {
            guard let model = parseERDiagram(lines: rest) else { return nil }
            return MermaidDiagram(kind: .erDiagram, content: .erDiagram(model))
        }
        if lower == "pie" || lower.hasPrefix("pie ") {
            guard let model = parsePie(header: first, lines: rest) else { return nil }
            return MermaidDiagram(kind: .pie, content: .pie(model))
        }
        if lower == "timeline" || lower.hasPrefix("timeline ") {
            guard let model = parseTimeline(lines: rest) else { return nil }
            return MermaidDiagram(kind: .timeline, content: .timeline(model))
        }
        return nil
    }

    public func layout(measurer: MermaidTextMeasurer = .coreText) -> MermaidScene {
        switch content {
        case .flowchart(let model):
            return MermaidLayeredLayout.layoutFlowchart(model, kind: .flowchart, measurer: measurer)
        case .state(let model):
            return MermaidLayeredLayout.layoutFlowchart(model, kind: .state, measurer: measurer)
        case .sequence(let model):
            return MermaidSequenceLayout.layout(model, measurer: measurer)
        case .classDiagram(let model):
            return MermaidLayeredLayout.layoutCompartments(model, kind: .classDiagram, measurer: measurer)
        case .erDiagram(let model):
            return MermaidLayeredLayout.layoutCompartments(model, kind: .erDiagram, measurer: measurer)
        case .pie(let model):
            return MermaidPieLayout.layout(model, measurer: measurer)
        case .timeline(let model):
            return MermaidTimelineLayout.layout(model, measurer: measurer)
        }
    }

    // MARK: - Line Preprocessing

    private static func preprocessLines(_ source: String) -> [String] {
        var cleaned = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        // Strip %%{init: ...}%% directives (single or multi-line).
        if let regex = try? NSRegularExpression(pattern: #"%%\{[\s\S]*?\}%%"#) {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }

        var result: [String] = []
        for rawLine in cleaned.split(separator: "\n", omittingEmptySubsequences: false) {
            let stripped = stripLineComment(String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stripped.isEmpty else { continue }
            result.append(stripped)
        }
        return result
    }

    private static func stripLineComment(_ line: String) -> String {
        var inQuote: Character?
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if let q = inQuote {
                if ch == "\\" && i + 1 < chars.count { i += 2; continue }
                if ch == q { inQuote = nil }
            } else {
                if ch == "\"" { inQuote = ch }
                else if ch == "%", i + 1 < chars.count, chars[i + 1] == "%" {
                    return String(chars[..<i])
                }
            }
            i += 1
        }
        return line
    }

    private static func decodeLabel(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 2, text.first == "\"", text.last == "\"" {
            text = String(text.dropFirst().dropLast())
        }
        text = text
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseDirection(_ token: String?) -> Direction {
        switch token?.uppercased() {
        case "BT": .bottomTop
        case "LR": .leftRight
        case "RL": .rightLeft
        default: .topDown
        }
    }

    // MARK: - Flowchart / Graph Parser

    private static func parseFlowchart(header: String, lines: [String]) -> FlowchartModel? {
        let headerTokens = header.split(whereSeparator: \.isWhitespace).map(String.init)
        var direction = parseDirection(headerTokens.count > 1 ? headerTokens[1] : nil)

        var nodeOrder: [String] = []
        var nodeMap: [String: FlowNode] = [:]
        var edges: [FlowEdge] = []
        var subgraphs: [FlowSubgraph] = []
        var subgraphStack: [Int] = []

        func registerNode(id: String, label: String?, shape: NodeShape?) {
            let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty else { return }
            let currentSG = subgraphStack.last.map { subgraphs[$0].id }
            if var existing = nodeMap[cleanID] {
                if let label, !label.isEmpty { existing.label = label }
                if let shape { existing.shape = shape }
                if existing.subgraphID == nil, let currentSG { existing.subgraphID = currentSG }
                nodeMap[cleanID] = existing
            } else {
                nodeOrder.append(cleanID)
                nodeMap[cleanID] = FlowNode(
                    id: cleanID,
                    label: (label?.isEmpty == false ? label! : cleanID),
                    shape: shape ?? .rectangle,
                    subgraphID: currentSG,
                    descriptionLines: []
                )
            }
            if let sgIdx = subgraphStack.last, !subgraphs[sgIdx].nodeIDs.contains(cleanID) {
                subgraphs[sgIdx].nodeIDs.append(cleanID)
            }
        }

        // Split semicolon-separated statements outside quotes.
        var statements: [String] = []
        for line in lines {
            statements.append(contentsOf: splitStatementsOutsideQuotes(line, delimiter: ";"))
        }

        for stmt in statements {
            let trimmed = stmt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()

            // Skip styling/interaction directives gracefully.
            if lower.hasPrefix("style ") || lower.hasPrefix("classdef ") || lower.hasPrefix("class ")
                || lower.hasPrefix("click ") || lower.hasPrefix("linkstyle ") {
                continue
            }
            if lower.hasPrefix("direction ") {
                let dirToken = trimmed.split(whereSeparator: \.isWhitespace).dropFirst().first.map(String.init)
                if subgraphStack.isEmpty { direction = parseDirection(dirToken) }
                continue
            }
            if lower.hasPrefix("subgraph ") || lower == "subgraph" {
                let rest = String(trimmed.dropFirst(min(trimmed.count, 8))).trimmingCharacters(in: .whitespaces)
                let (sgID, sgTitle) = parseSubgraphHeader(rest, fallbackIndex: subgraphs.count + 1)
                subgraphs.append(FlowSubgraph(id: sgID, title: sgTitle, nodeIDs: []))
                subgraphStack.append(subgraphs.count - 1)
                continue
            }
            if lower == "end" {
                if !subgraphStack.isEmpty { subgraphStack.removeLast() }
                continue
            }

            // Try parsing edge chains (including `&` fan-out).
            let segments = splitFlowEdgeChain(trimmed)
            if segments.edges.isEmpty {
                // Standalone node definition.
                for part in splitStatementsOutsideQuotes(trimmed, delimiter: "&") {
                    if let parsed = parseNodeToken(part) {
                        registerNode(id: parsed.id, label: parsed.label, shape: parsed.shape)
                    }
                }
            } else {
                var groupNodeIDs: [[String]] = []
                for groupRaw in segments.nodeGroups {
                    var ids: [String] = []
                    for token in splitStatementsOutsideQuotes(groupRaw, delimiter: "&") {
                        if let parsed = parseNodeToken(token) {
                            registerNode(id: parsed.id, label: parsed.label, shape: parsed.shape)
                            ids.append(parsed.id)
                        }
                    }
                    groupNodeIDs.append(ids)
                }
                for (idx, edgeOp) in segments.edges.enumerated() where idx + 1 < groupNodeIDs.count {
                    for src in groupNodeIDs[idx] {
                        for dst in groupNodeIDs[idx + 1] {
                            edges.append(FlowEdge(
                                from: src,
                                to: dst,
                                label: edgeOp.label,
                                style: edgeOp.style,
                                startMarker: edgeOp.startMarker,
                                endMarker: edgeOp.endMarker
                            ))
                        }
                    }
                }
            }
        }

        // Unclosed subgraph indicates streaming/truncated syntax; fall back to code block.
        guard subgraphStack.isEmpty else { return nil }
        let nodes = nodeOrder.compactMap { nodeMap[$0] }
        guard !nodes.isEmpty else { return nil }
        return FlowchartModel(direction: direction, nodes: nodes, edges: edges, subgraphs: subgraphs)
    }

    private static func parseSubgraphHeader(_ rest: String, fallbackIndex: Int) -> (id: String, title: String) {
        if rest.isEmpty {
            return ("sg_\(fallbackIndex)", "Group \(fallbackIndex)")
        }
        if let openBracket = rest.firstIndex(of: "["), rest.hasSuffix("]") {
            let id = String(rest[..<openBracket]).trimmingCharacters(in: .whitespaces)
            let title = decodeLabel(String(rest[rest.index(after: openBracket)..<rest.index(before: rest.endIndex)]))
            return (id.isEmpty ? "sg_\(fallbackIndex)" : id, title.isEmpty ? id : title)
        }
        let decoded = decodeLabel(rest)
        let id = decoded.replacingOccurrences(of: " ", with: "_")
        return (id.isEmpty ? "sg_\(fallbackIndex)" : id, decoded)
    }

    private struct ParsedFlowEdgeOp {
        let style: MermaidLineStyle
        let startMarker: MermaidMarkerKind
        let endMarker: MermaidMarkerKind
        let label: String?
    }

    private static func splitFlowEdgeChain(_ line: String) -> (nodeGroups: [String], edges: [ParsedFlowEdgeOp]) {
        // Scan outside quotes and brackets for Mermaid edge connectors.
        let chars = Array(line)
        let n = chars.count
        var groups: [String] = []
        var ops: [ParsedFlowEdgeOp] = []
        var segStart = 0
        var i = 0
        var inQuote = false
        var parenDepth = 0
        var bracketDepth = 0
        var braceDepth = 0

        while i < n {
            let ch = chars[i]
            if inQuote {
                if ch == "\\" && i + 1 < n { i += 2; continue }
                if ch == "\"" { inQuote = false }
                i += 1
                continue
            }
            if ch == "\"" { inQuote = true; i += 1; continue }
            if ch == "(" { parenDepth += 1; i += 1; continue }
            if ch == ")" { parenDepth = max(0, parenDepth - 1); i += 1; continue }
            if ch == "[" { bracketDepth += 1; i += 1; continue }
            if ch == "]" { bracketDepth = max(0, bracketDepth - 1); i += 1; continue }
            if ch == "{" { braceDepth += 1; i += 1; continue }
            if ch == "}" { braceDepth = max(0, braceDepth - 1); i += 1; continue }

            if parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 {
                if let matched = matchFlowEdgeOperator(in: chars, at: i) {
                    let left = String(chars[segStart..<i]).trimmingCharacters(in: .whitespaces)
                    if !left.isEmpty {
                        groups.append(left)
                        ops.append(matched.op)
                        i = matched.nextIndex
                        segStart = i
                        continue
                    }
                }
            }
            i += 1
        }

        if !ops.isEmpty {
            let tail = String(chars[segStart..<n]).trimmingCharacters(in: .whitespaces)
            groups.append(tail)
        }
        return (groups, ops)
    }

    private static func matchFlowEdgeOperator(
        in chars: [Character],
        at start: Int
    ) -> (op: ParsedFlowEdgeOp, nextIndex: Int)? {
        let n = chars.count
        var idx = start
        var startMarker: MermaidMarkerKind = .none

        // Optional start head (<, o, x) when followed by -, =
        if idx < n, chars[idx] == "<" {
            startMarker = .arrow
            idx += 1
        } else if idx + 2 < n, (chars[idx] == "o" || chars[idx] == "x"),
                  (chars[idx + 1] == "-" || chars[idx + 1] == "="),
                  (start == 0 || chars[start - 1].isWhitespace) {
            startMarker = chars[idx] == "o" ? .circle : .cross
            idx += 1
        }

        guard idx + 1 < n else { return nil }

        // Dotted forms: -.-> / -..-> / -.- / -. label .-> / -. label .-
        if chars[idx] == "-", chars[idx + 1] == "." {
            // Check inline dotted label `-. text .->`, `-.->`, `-..->`, or `-.-`
            if let dotDash = findSequence([".", "-"], in: chars, from: idx + 1) {
                let rawBetween = dotDash > idx + 2
                    ? String(chars[(idx + 2)..<dotDash]).trimmingCharacters(in: .whitespaces)
                    : ""
                var endIdx = dotDash + 2
                var endMarker: MermaidMarkerKind = .none
                if endIdx < n, chars[endIdx] == ">" { endMarker = .arrow; endIdx += 1 }
                else if endIdx < n, chars[endIdx] == "o" { endMarker = .circle; endIdx += 1 }
                else if endIdx < n, chars[endIdx] == "x" { endMarker = .cross; endIdx += 1 }
                let (pipeLabel, afterPipe) = parseTrailingPipeLabel(in: chars, from: endIdx)
                let finalLabel = pipeLabel ?? (rawBetween.allSatisfy({ $0 == "." || $0 == "-" }) ? nil : decodeLabel(rawBetween))
                return (
                    ParsedFlowEdgeOp(style: .dashed, startMarker: startMarker, endMarker: endMarker, label: finalLabel),
                    afterPipe
                )
            }
            return nil
        }

        // Thick forms: ==> / === / == label ==>
        if chars[idx] == "=", chars[idx + 1] == "=" {
            var j = idx
            while j < n, chars[j] == "=" { j += 1 }
            if j < n, chars[j] == ">" {
                let (pipeLabel, afterPipe) = parseTrailingPipeLabel(in: chars, from: j + 1)
                return (ParsedFlowEdgeOp(style: .thick, startMarker: startMarker, endMarker: .arrow, label: pipeLabel), afterPipe)
            }
            if j - idx >= 3 {
                let (pipeLabel, afterPipe) = parseTrailingPipeLabel(in: chars, from: j)
                return (ParsedFlowEdgeOp(style: .thick, startMarker: startMarker, endMarker: .none, label: pipeLabel), afterPipe)
            }
            // Inline label: `== label ==>` or `== label ===`
            if let closeEq = findSequence(["=", "="], in: chars, from: j) {
                let between = String(chars[j..<closeEq]).trimmingCharacters(in: .whitespaces)
                var k = closeEq
                while k < n, chars[k] == "=" { k += 1 }
                var endMarker: MermaidMarkerKind = .none
                if k < n, chars[k] == ">" { endMarker = .arrow; k += 1 }
                let label = between.isEmpty ? nil : decodeLabel(between)
                return (ParsedFlowEdgeOp(style: .thick, startMarker: startMarker, endMarker: endMarker, label: label), k)
            }
            return nil
        }

        // Solid forms: --> / ---> / --- / --o / --x / -- label --> / -- label ---
        if chars[idx] == "-", chars[idx + 1] == "-" {
            var j = idx
            while j < n, chars[j] == "-" { j += 1 }
            if j < n, chars[j] == ">" {
                let (pipeLabel, afterPipe) = parseTrailingPipeLabel(in: chars, from: j + 1)
                return (ParsedFlowEdgeOp(style: .solid, startMarker: startMarker, endMarker: .arrow, label: pipeLabel), afterPipe)
            }
            if j < n, (chars[j] == "o" || chars[j] == "x"), (j + 1 >= n || chars[j + 1].isWhitespace || chars[j + 1] == "|") {
                let endMarker: MermaidMarkerKind = chars[j] == "o" ? .circle : .cross
                let (pipeLabel, afterPipe) = parseTrailingPipeLabel(in: chars, from: j + 1)
                return (ParsedFlowEdgeOp(style: .solid, startMarker: startMarker, endMarker: endMarker, label: pipeLabel), afterPipe)
            }
            if j - idx >= 3 {
                let (pipeLabel, afterPipe) = parseTrailingPipeLabel(in: chars, from: j)
                return (ParsedFlowEdgeOp(style: .solid, startMarker: startMarker, endMarker: .none, label: pipeLabel), afterPipe)
            }
            // Inline solid label: `-- text -->` or `-- text ---`
            if j < n, chars[j].isWhitespace {
                if let closeDash = findSequence(["-", "-"], in: chars, from: j + 1) {
                    let between = String(chars[j..<closeDash]).trimmingCharacters(in: .whitespaces)
                    var k = closeDash
                    while k < n, chars[k] == "-" { k += 1 }
                    var endMarker: MermaidMarkerKind = .none
                    if k < n, chars[k] == ">" { endMarker = .arrow; k += 1 }
                    let label = between.isEmpty ? nil : decodeLabel(between)
                    if endMarker != .none || (k - closeDash) >= 3 {
                        return (ParsedFlowEdgeOp(style: .solid, startMarker: startMarker, endMarker: endMarker, label: label), k)
                    }
                }
            }
        }

        return nil
    }

    private static func findSequence(_ seq: [Character], in chars: [Character], from start: Int) -> Int? {
        guard !seq.isEmpty, start + seq.count <= chars.count else { return nil }
        for i in start...(chars.count - seq.count) {
            var matched = true
            for k in 0..<seq.count where chars[i + k] != seq[k] {
                matched = false
                break
            }
            if matched { return i }
        }
        return nil
    }

    private static func parseTrailingPipeLabel(in chars: [Character], from index: Int) -> (String?, Int) {
        var i = index
        while i < chars.count, chars[i].isWhitespace { i += 1 }
        guard i < chars.count, chars[i] == "|" else { return (nil, index) }
        var j = i + 1
        while j < chars.count, chars[j] != "|" { j += 1 }
        guard j < chars.count else { return (nil, index) }
        let raw = String(chars[(i + 1)..<j])
        let decoded = decodeLabel(raw)
        return (decoded.isEmpty ? nil : decoded, j + 1)
    }

    private static func parseNodeToken(_ raw: String) -> (id: String, label: String?, shape: NodeShape?)? {
        // Strip optional `:::className` suffix.
        var token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let classRange = token.range(of: ":::") {
            token = String(token[..<classRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        guard !token.isEmpty else { return nil }

        // Match ID prefix (alphanumeric, _, -, .)
        var idEnd = token.startIndex
        while idEnd < token.endIndex {
            let ch = token[idEnd]
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "." {
                idEnd = token.index(after: idEnd)
            } else {
                break
            }
        }
        let id = String(token[..<idEnd])
        guard !id.isEmpty else { return nil }
        let rest = String(token[idEnd...]).trimmingCharacters(in: .whitespaces)
        if rest.isEmpty {
            return (id, nil, nil)
        }

        // Order longest delimiters first!
        let pairs: [(open: String, close: String, shape: NodeShape)] = [
            ("(((", ")))", .doubleCircle),
            ("([", "])", .stadium),
            ("[[", "]]", .subroutine),
            ("[(", ")]", .cylinder),
            ("((", "))", .circle),
            ("{{", "}}", .hexagon),
            ("[/", "/]", .parallelogram),
            ("[\\", "\\]", .parallelogram),
            ("[/", "\\]", .trapezoid),
            ("[\\", "/]", .trapezoid),
            (">", "]", .asymmetric),
            ("[", "]", .rectangle),
            ("(", ")", .rounded),
            ("{", "}", .diamond),
        ]
        for pair in pairs {
            if rest.hasPrefix(pair.open), rest.hasSuffix(pair.close), rest.count >= pair.open.count + pair.close.count {
                let innerStart = rest.index(rest.startIndex, offsetBy: pair.open.count)
                let innerEnd = rest.index(rest.endIndex, offsetBy: -pair.close.count)
                let label = decodeLabel(String(rest[innerStart..<innerEnd]))
                return (id, label.isEmpty ? id : label, pair.shape)
            }
        }
        return (id, nil, nil)
    }

    private static func splitStatementsOutsideQuotes(_ line: String, delimiter: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuote = false
        var depth = 0
        for ch in line {
            if ch == "\"" { inQuote.toggle(); current.append(ch); continue }
            if !inQuote {
                if ch == "(" || ch == "[" || ch == "{" { depth += 1 }
                else if ch == ")" || ch == "]" || ch == "}" { depth = max(0, depth - 1) }
                else if ch == delimiter && depth == 0 {
                    parts.append(current)
                    current = ""
                    continue
                }
            }
            current.append(ch)
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    // MARK: - Sequence Diagram Parser

    private static func parseSequence(lines: [String]) -> SequenceModel? {
        var autonumber = false
        var participantOrder: [String] = []
        var participantMap: [String: SequenceParticipant] = [:]
        var events: [SequenceEvent] = []
        var openGroups = 0

        func ensureParticipant(id: String, label: String? = nil, isActor: Bool? = nil) {
            let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanID.isEmpty else { return }
            if let existing = participantMap[cleanID] {
                participantMap[cleanID] = SequenceParticipant(
                    id: cleanID,
                    label: (label?.isEmpty == false ? label! : existing.label),
                    isActor: isActor ?? existing.isActor
                )
            } else {
                participantOrder.append(cleanID)
                participantMap[cleanID] = SequenceParticipant(
                    id: cleanID,
                    label: (label?.isEmpty == false ? label! : cleanID),
                    isActor: isActor ?? false
                )
            }
        }

        let arrowTokens: [(token: String, style: MermaidLineStyle, marker: MermaidMarkerKind)] = [
            ("-->>", .dashed, .arrow),
            ("->>", .solid, .arrow),
            ("--x", .dashed, .cross),
            ("-x", .solid, .cross),
            ("--)", .dashed, .openArrow),
            ("-)", .solid, .openArrow),
            ("-->", .dashed, .openArrow),
            ("->", .solid, .openArrow),
        ]

        for line in lines {
            let lower = line.lowercased()
            if lower == "autonumber" {
                autonumber = true
                continue
            }
            if lower.hasPrefix("participant ") || lower.hasPrefix("actor ") {
                let isActor = lower.hasPrefix("actor ")
                let body = String(line.dropFirst(isActor ? 6 : 12)).trimmingCharacters(in: .whitespaces)
                if let asRange = body.range(of: " as ", options: .caseInsensitive) {
                    let id = String(body[..<asRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let label = decodeLabel(String(body[asRange.upperBound...]))
                    ensureParticipant(id: id, label: label, isActor: isActor)
                } else {
                    ensureParticipant(id: body, label: decodeLabel(body), isActor: isActor)
                }
                continue
            }
            if lower.hasPrefix("activate ") {
                let target = String(line.dropFirst(9)).trimmingCharacters(in: .whitespaces)
                ensureParticipant(id: target)
                events.append(.activate(participant: target))
                continue
            }
            if lower.hasPrefix("deactivate ") {
                let target = String(line.dropFirst(11)).trimmingCharacters(in: .whitespaces)
                ensureParticipant(id: target)
                events.append(.deactivate(participant: target))
                continue
            }
            if lower.hasPrefix("note ") {
                if let colon = line.firstIndex(of: ":") {
                    let header = String(line[line.index(line.startIndex, offsetBy: 5)..<colon]).trimmingCharacters(in: .whitespaces)
                    let text = decodeLabel(String(line[line.index(after: colon)...]))
                    let hLower = header.lowercased()
                    if hLower.hasPrefix("left of ") {
                        let target = String(header.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                        ensureParticipant(id: target)
                        events.append(.note(placement: .leftOf, participants: [target], text: text))
                    } else if hLower.hasPrefix("right of ") {
                        let target = String(header.dropFirst(9)).trimmingCharacters(in: .whitespaces)
                        ensureParticipant(id: target)
                        events.append(.note(placement: .rightOf, participants: [target], text: text))
                    } else if hLower.hasPrefix("over ") {
                        let targets = String(header.dropFirst(5))
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                        targets.forEach { ensureParticipant(id: $0) }
                        if !targets.isEmpty {
                            events.append(.note(placement: .over, participants: targets, text: text))
                        }
                    }
                }
                continue
            }
            if let groupOp = ["loop", "alt", "opt", "par", "critical", "break", "rect"].first(where: {
                lower == $0 || lower.hasPrefix($0 + " ")
            }) {
                let label = String(line.dropFirst(groupOp.count)).trimmingCharacters(in: .whitespaces)
                openGroups += 1
                events.append(.groupStart(kind: groupOp, label: decodeLabel(label)))
                continue
            }
            if let branchOp = ["else", "and", "option"].first(where: { lower == $0 || lower.hasPrefix($0 + " ") }) {
                let label = String(line.dropFirst(branchOp.count)).trimmingCharacters(in: .whitespaces)
                events.append(.groupBranch(kind: branchOp, label: decodeLabel(label)))
                continue
            }
            if lower == "end" {
                if openGroups > 0 {
                    openGroups -= 1
                    events.append(.groupEnd)
                }
                continue
            }

            // Message: `A->>+B: Hello`
            var matchedMessage = false
            for arrow in arrowTokens {
                if let range = line.range(of: arrow.token) {
                    let from = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let afterArrow = String(line[range.upperBound...])
                    let colonParts = afterArrow.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    var rawTo = String(colonParts[0]).trimmingCharacters(in: .whitespaces)
                    let messageText = colonParts.count > 1 ? decodeLabel(String(colonParts[1])) : ""
                    var activateTarget = false
                    var deactivateSource = false
                    if rawTo.hasPrefix("+") {
                        activateTarget = true
                        rawTo = String(rawTo.dropFirst()).trimmingCharacters(in: .whitespaces)
                    } else if rawTo.hasPrefix("-") {
                        deactivateSource = true
                        rawTo = String(rawTo.dropFirst()).trimmingCharacters(in: .whitespaces)
                    }
                    guard !from.isEmpty, !rawTo.isEmpty else { break }
                    ensureParticipant(id: from)
                    ensureParticipant(id: rawTo)
                    events.append(.message(
                        from: from,
                        to: rawTo,
                        text: messageText,
                        style: arrow.style,
                        marker: arrow.marker,
                        activateTarget: activateTarget,
                        deactivateSource: deactivateSource
                    ))
                    matchedMessage = true
                    break
                }
            }
            if matchedMessage { continue }
        }

        guard openGroups == 0 else { return nil }
        let participants = participantOrder.compactMap { participantMap[$0] }
        guard !participants.isEmpty else { return nil }
        return SequenceModel(autonumber: autonumber, participants: participants, events: events)
    }

    // MARK: - State Diagram Parser

    private static func parseStateDiagram(lines: [String]) -> FlowchartModel? {
        var direction: Direction = .topDown
        var nodeOrder: [String] = []
        var nodeMap: [String: FlowNode] = [:]
        var edges: [FlowEdge] = []
        var subgraphs: [FlowSubgraph] = []
        var subgraphStack: [Int] = []
        var startCounter = 0
        var endCounter = 0

        func ensureNode(_ rawID: String, isStart: Bool = false, isEnd: Bool = false) -> String {
            let id: String
            let shape: NodeShape
            let label: String
            if rawID == "[*]" {
                if isStart {
                    startCounter += 1
                    id = "__start_\(startCounter)"
                    shape = .startCircle
                    label = ""
                } else {
                    endCounter += 1
                    id = "__end_\(endCounter)"
                    shape = .endBullseye
                    label = ""
                }
            } else {
                id = rawID
                shape = .rounded
                label = rawID
            }
            let currentSG = subgraphStack.last.map { subgraphs[$0].id }
            if nodeMap[id] == nil {
                nodeOrder.append(id)
                nodeMap[id] = FlowNode(
                    id: id,
                    label: label,
                    shape: shape,
                    subgraphID: currentSG,
                    descriptionLines: []
                )
            } else if nodeMap[id]?.subgraphID == nil, let currentSG {
                nodeMap[id]?.subgraphID = currentSG
            }
            if let sgIdx = subgraphStack.last, !subgraphs[sgIdx].nodeIDs.contains(id) {
                subgraphs[sgIdx].nodeIDs.append(id)
            }
            return id
        }

        for line in lines {
            let lower = line.lowercased()
            if lower.hasPrefix("direction ") {
                direction = parseDirection(line.split(whereSeparator: \.isWhitespace).dropFirst().first.map(String.init))
                continue
            }
            if lower.hasPrefix("note ") || lower.hasPrefix("end note") {
                continue
            }
            if line == "}" {
                if !subgraphStack.isEmpty { subgraphStack.removeLast() }
                continue
            }
            if lower.hasPrefix("state "), line.hasSuffix("{") {
                let body = String(line.dropFirst(6).dropLast()).trimmingCharacters(in: .whitespaces)
                let (sgID, sgTitle) = parseStateAlias(body)
                subgraphs.append(FlowSubgraph(id: sgID, title: sgTitle, nodeIDs: []))
                subgraphStack.append(subgraphs.count - 1)
                continue
            }
            if lower.hasPrefix("state ") {
                let body = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                if body.contains("<<choice>>") {
                    let id = body.replacingOccurrences(of: "<<choice>>", with: "").trimmingCharacters(in: .whitespaces)
                    let resolved = ensureNode(id)
                    nodeMap[resolved]?.shape = .diamond
                } else {
                    let (id, label) = parseStateAlias(body)
                    let resolved = ensureNode(id)
                    nodeMap[resolved]?.label = label
                }
                continue
            }
            if let arrowRange = line.range(of: "-->") {
                let left = String(line[..<arrowRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rightRaw = String(line[arrowRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                let parts = rightRaw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let right = String(parts[0]).trimmingCharacters(in: .whitespaces)
                let label = parts.count > 1 ? decodeLabel(String(parts[1])) : nil
                guard !left.isEmpty, !right.isEmpty else { continue }
                let src = ensureNode(left, isStart: true)
                let dst = ensureNode(right, isEnd: true)
                edges.append(FlowEdge(
                    from: src,
                    to: dst,
                    label: label?.isEmpty == true ? nil : label,
                    style: .solid,
                    startMarker: .none,
                    endMarker: .arrow
                ))
                continue
            }
            if let colon = line.firstIndex(of: ":") {
                let id = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let desc = decodeLabel(String(line[line.index(after: colon)...]))
                if !id.isEmpty, !desc.isEmpty {
                    let resolved = ensureNode(id)
                    nodeMap[resolved]?.descriptionLines.append(desc)
                }
            }
        }

        guard subgraphStack.isEmpty else { return nil }
        let nodes = nodeOrder.compactMap { nodeMap[$0] }
        guard !nodes.isEmpty else { return nil }
        return FlowchartModel(direction: direction, nodes: nodes, edges: edges, subgraphs: subgraphs)
    }

    private static func parseStateAlias(_ body: String) -> (id: String, title: String) {
        if let asRange = body.range(of: " as ", options: .caseInsensitive) {
            let title = decodeLabel(String(body[..<asRange.lowerBound]))
            let id = String(body[asRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            return (id.isEmpty ? title : id, title.isEmpty ? id : title)
        }
        let decoded = decodeLabel(body)
        return (decoded, decoded)
    }

    // MARK: - Class Diagram Parser

    private static func parseClassDiagram(lines: [String]) -> CompartmentModel? {
        var direction: Direction = .topDown
        var order: [String] = []
        var map: [String: CompartmentNode] = [:]
        var edges: [FlowEdge] = []
        var activeClassID: String?

        func ensureClass(_ rawID: String) -> String {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return "" }
            if map[id] == nil {
                order.append(id)
                map[id] = CompartmentNode(id: id, title: id, stereotype: nil, attributes: [], methods: [])
            }
            return id
        }

        let relOps: [(token: String, style: MermaidLineStyle, start: MermaidMarkerKind, end: MermaidMarkerKind)] = [
            ("<|--", .solid, .hollowTriangle, .none),
            ("--|>", .solid, .none, .hollowTriangle),
            ("<|..", .dashed, .hollowTriangle, .none),
            ("..|>", .dashed, .none, .hollowTriangle),
            ("*--", .solid, .filledDiamond, .none),
            ("--*", .solid, .none, .filledDiamond),
            ("o--", .solid, .hollowDiamond, .none),
            ("--o", .solid, .none, .hollowDiamond),
            ("<--", .solid, .arrow, .none),
            ("-->", .solid, .none, .arrow),
            ("<..", .dashed, .arrow, .none),
            ("..>", .dashed, .none, .arrow),
            ("--", .solid, .none, .none),
            ("..", .dashed, .none, .none),
        ]

        for line in lines {
            let lower = line.lowercased()
            if let clsID = activeClassID {
                if line == "}" {
                    activeClassID = nil
                    continue
                }
                if line.hasPrefix("<<"), line.hasSuffix(">>") {
                    map[clsID]?.stereotype = line
                } else if line.contains("(") {
                    map[clsID]?.methods.append(line)
                } else {
                    map[clsID]?.attributes.append(line)
                }
                continue
            }

            if lower.hasPrefix("direction ") {
                direction = parseDirection(line.split(whereSeparator: \.isWhitespace).dropFirst().first.map(String.init))
                continue
            }
            if lower.hasPrefix("class ") {
                let body = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                if body.hasSuffix("{") {
                    let namePart = String(body.dropLast()).trimmingCharacters(in: .whitespaces)
                    let id = ensureClass(namePart.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? namePart)
                    activeClassID = id.isEmpty ? nil : id
                } else {
                    let id = ensureClass(body.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? body)
                    _ = id
                }
                continue
            }

            // Relationship line: `A <|-- B : extends`
            var matchedRel = false
            for op in relOps {
                if let range = line.range(of: op.token) {
                    let leftRaw = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let rightAndLabel = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    let parts = rightAndLabel.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    let rightRaw = String(parts[0]).trimmingCharacters(in: .whitespaces)
                    let label = parts.count > 1 ? decodeLabel(String(parts[1])) : nil

                    let leftID = stripQuotedMultiplicity(leftRaw, keepFirst: true)
                    let rightID = stripQuotedMultiplicity(rightRaw, keepFirst: false)
                    guard !leftID.isEmpty, !rightID.isEmpty else { break }
                    let src = ensureClass(leftID)
                    let dst = ensureClass(rightID)
                    edges.append(FlowEdge(
                        from: src,
                        to: dst,
                        label: label?.isEmpty == true ? nil : label,
                        style: op.style,
                        startMarker: op.start,
                        endMarker: op.end
                    ))
                    matchedRel = true
                    break
                }
            }
            if matchedRel { continue }

            // Inline member: `Animal : +int age`
            if let colon = line.firstIndex(of: ":") {
                let clsName = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let member = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                guard !clsName.isEmpty, !member.isEmpty else { continue }
                let id = ensureClass(clsName)
                if member.hasPrefix("<<"), member.hasSuffix(">>") {
                    map[id]?.stereotype = member
                } else if member.contains("(") {
                    map[id]?.methods.append(member)
                } else {
                    map[id]?.attributes.append(member)
                }
            }
        }

        guard activeClassID == nil else { return nil }
        let nodes = order.compactMap { map[$0] }
        guard !nodes.isEmpty else { return nil }
        return CompartmentModel(isER: false, direction: direction, nodes: nodes, edges: edges)
    }

    private static func stripQuotedMultiplicity(_ raw: String, keepFirst: Bool) -> String {
        var cleaned = raw
        if let regex = try? NSRegularExpression(pattern: #""[^"]*""#) {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }
        let tokens = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        return (keepFirst ? tokens.first : tokens.last) ?? ""
    }

    // MARK: - ER Diagram Parser

    private static func parseERDiagram(lines: [String]) -> CompartmentModel? {
        var order: [String] = []
        var map: [String: CompartmentNode] = [:]
        var edges: [FlowEdge] = []
        var activeEntityID: String?

        func ensureEntity(_ rawID: String) -> String {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return "" }
            if map[id] == nil {
                order.append(id)
                map[id] = CompartmentNode(id: id, title: id, stereotype: nil, attributes: [], methods: [])
            }
            return id
        }

        let erRegex = try? NSRegularExpression(
            pattern: #"^([A-Za-z0-9_\-]+)\s+([|o}\]{]{2})(--|\.\.)([|o{\[]]{2}|[|o{\[]{2})\s+([A-Za-z0-9_\-]+)\s*:\s*(.*)$"#
        )
        let erPattern = try? NSRegularExpression(
            pattern: #"^([A-Za-z0-9_\-]+)\s+(\|\||\|o|o\||\}\||\}\{?|o\{|\|?\{|o\|)(--|\.\.)(\|\||\|o|o\||\{\||o\{|\|\{|\}o|\}\|)\s+([A-Za-z0-9_\-]+)(?:\s*:\s*(.*))?$"#
        )
        _ = erRegex

        for line in lines {
            if let entityID = activeEntityID {
                if line == "}" {
                    activeEntityID = nil
                    continue
                }
                let collapsed = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !collapsed.isEmpty {
                    map[entityID]?.attributes.append(collapsed)
                }
                continue
            }

            if line.hasSuffix("{") {
                let name = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !name.contains(" ") {
                    activeEntityID = ensureEntity(name)
                    continue
                }
            }

            if let regex = erPattern {
                let ns = line as NSString
                if let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                    let left = ns.substring(with: match.range(at: 1))
                    let leftCard = ns.substring(with: match.range(at: 2))
                    let lineKind = ns.substring(with: match.range(at: 3))
                    let rightCard = ns.substring(with: match.range(at: 4))
                    let right = ns.substring(with: match.range(at: 5))
                    let label: String?
                    if match.range(at: 6).location != NSNotFound {
                        let rawLabel = decodeLabel(ns.substring(with: match.range(at: 6)))
                        label = rawLabel.isEmpty ? nil : rawLabel
                    } else {
                        label = nil
                    }
                    let src = ensureEntity(left)
                    let dst = ensureEntity(right)
                    edges.append(FlowEdge(
                        from: src,
                        to: dst,
                        label: label,
                        style: lineKind == ".." ? .dashed : .solid,
                        startMarker: crowsFootMarker(for: leftCard),
                        endMarker: crowsFootMarker(for: rightCard)
                    ))
                    continue
                }
            }
        }

        guard activeEntityID == nil else { return nil }
        let nodes = order.compactMap { map[$0] }
        guard !nodes.isEmpty else { return nil }
        return CompartmentModel(isER: true, direction: .leftRight, nodes: nodes, edges: edges)
    }

    private static func crowsFootMarker(for token: String) -> MermaidMarkerKind {
        let hasMany = token.contains("{") || token.contains("}")
        let hasZero = token.contains("o")
        if hasMany {
            return hasZero ? .crowsFootZeroOrMany : .crowsFootMany
        }
        return hasZero ? .crowsFootZeroOrOne : .crowsFootOne
    }

    // MARK: - Pie Parser

    private static func parsePie(header: String, lines: [String]) -> PieModel? {
        var showData = header.lowercased().contains("showdata")
        var title: String?
        if let titleRange = header.range(of: "title ", options: .caseInsensitive) {
            let candidate = decodeLabel(String(header[titleRange.upperBound...]))
            if !candidate.isEmpty { title = candidate }
        }

        var slices: [PieSlice] = []
        for line in lines {
            let lower = line.lowercased()
            if lower == "showdata" {
                showData = true
                continue
            }
            if lower.hasPrefix("title ") {
                let candidate = decodeLabel(String(line.dropFirst(6)))
                if !candidate.isEmpty { title = candidate }
                continue
            }
            if let colon = line.lastIndex(of: ":") {
                let rawLabel = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let rawVal = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if let val = Double(rawVal), val > 0 {
                    let label = decodeLabel(rawLabel)
                    if !label.isEmpty {
                        slices.append(PieSlice(label: label, value: val))
                    }
                }
            }
        }
        guard !slices.isEmpty else { return nil }
        return PieModel(title: title, showData: showData, slices: slices)
    }

    // MARK: - Timeline Parser

    private static func parseTimeline(lines: [String]) -> TimelineModel? {
        var title: String?
        var currentSection: String?
        var periods: [TimelinePeriod] = []

        for line in lines {
            let lower = line.lowercased()
            if lower.hasPrefix("title ") {
                title = decodeLabel(String(line.dropFirst(6)))
                continue
            }
            if lower.hasPrefix("section ") {
                currentSection = decodeLabel(String(line.dropFirst(8)))
                continue
            }
            if line.hasPrefix(":") {
                let event = decodeLabel(String(line.dropFirst()))
                if !event.isEmpty, !periods.isEmpty {
                    let last = periods.removeLast()
                    periods.append(TimelinePeriod(
                        period: last.period,
                        events: last.events + [event],
                        section: last.section
                    ))
                }
                continue
            }
            let segments = line.split(separator: ":", omittingEmptySubsequences: false)
                .map { decodeLabel(String($0)) }
            guard let periodLabel = segments.first, !periodLabel.isEmpty else { continue }
            let events = segments.dropFirst().filter { !$0.isEmpty }
            periods.append(TimelinePeriod(period: periodLabel, events: events, section: currentSection))
        }
        guard !periods.isEmpty else { return nil }
        return TimelineModel(title: title, periods: periods)
    }
}

// MARK: - Brandes-Köpf Layered Orthogonal Layout Engine (Flowchart / State / Class / ER)

private enum MermaidLayeredLayout {
    private struct LayoutItem {
        let id: String
        let width: CGFloat
        let height: CGFloat
        let isDummy: Bool
        let shapeKind: MermaidShapeKind
        let label: String
        let tone: MermaidSemanticTone
        let subgraphID: String?
    }

    private struct LayoutEdge {
        let originalIndex: Int
        let from: String
        let to: String
        let reversed: Bool
        let edge: MermaidDiagram.FlowEdge
    }

    static func layoutFlowchart(
        _ model: MermaidDiagram.FlowchartModel,
        kind: MermaidDiagram.Kind,
        measurer: MermaidTextMeasurer
    ) -> MermaidScene {
        var items: [LayoutItem] = []
        items.reserveCapacity(model.nodes.count)

        for node in model.nodes {
            let shapeKind: MermaidShapeKind
            let size: CGSize
            var tone: MermaidSemanticTone = .neutral

            switch node.shape {
            case .startCircle:
                shapeKind = .circle
                size = CGSize(width: 22, height: 22)
                tone = .primary
            case .endBullseye:
                shapeKind = .bullseye
                size = CGSize(width: 26, height: 26)
                tone = .primary
            default:
                if !node.descriptionLines.isEmpty {
                    let headerSize = measurer.measure(node.label, role: .nodeBold, maxWidth: 200)
                    let descSizes = node.descriptionLines.map { measurer.measure($0, role: .caption, maxWidth: 210) }
                    let width = max(120, max(headerSize.width, descSizes.map(\.width).max() ?? 0) + 28)
                    let height = headerSize.height + 16 + descSizes.reduce(0) { $0 + $1.height + 4 } + 12
                    shapeKind = .compartmentBox(sections: [node.descriptionLines], headerLines: [node.label])
                    size = CGSize(width: width, height: height)
                } else {
                    let textSize = measurer.measure(node.label, role: .node, maxWidth: 200)
                    shapeKind = mapShape(node.shape)
                    size = nodeSize(for: shapeKind, textSize: textSize)
                }
            }

            items.append(LayoutItem(
                id: node.id,
                width: size.width,
                height: size.height,
                isDummy: false,
                shapeKind: shapeKind,
                label: node.label,
                tone: tone,
                subgraphID: node.subgraphID
            ))
        }

        return runLayeredLayout(
            items: items,
            edges: model.edges,
            subgraphs: model.subgraphs,
            direction: model.direction,
            kind: kind,
            measurer: measurer
        )
    }

    static func layoutCompartments(
        _ model: MermaidDiagram.CompartmentModel,
        kind: MermaidDiagram.Kind,
        measurer: MermaidTextMeasurer
    ) -> MermaidScene {
        var items: [LayoutItem] = []
        items.reserveCapacity(model.nodes.count)

        for node in model.nodes {
            var headerLines: [String] = []
            if let stereo = node.stereotype, !stereo.isEmpty {
                headerLines.append(stereo)
            }
            headerLines.append(node.title)

            var sections: [[String]] = []
            if !node.attributes.isEmpty { sections.append(node.attributes) }
            if !node.methods.isEmpty { sections.append(node.methods) }

            let headerWidths = headerLines.enumerated().map { idx, text in
                measurer.measure(text, role: idx == headerLines.count - 1 ? .nodeBold : .caption, maxWidth: 240).width
            }
            let sectionWidths = sections.flatMap { lines in
                lines.map { measurer.measure($0, role: .mono, maxWidth: 240).width }
            }
            let contentWidth = max(136, max(headerWidths.max() ?? 0, sectionWidths.max() ?? 0) + 28)

            let headerHeight = CGFloat(headerLines.count) * MermaidTextMeasurer.lineHeight(for: .nodeBold) + 14
            let lineH = MermaidTextMeasurer.lineHeight(for: .mono)
            let bodyHeight = sections.reduce(CGFloat(0)) { acc, lines in
                acc + CGFloat(lines.count) * (lineH + 2) + 14
            }
            let totalHeight = max(44, headerHeight + bodyHeight)

            items.append(LayoutItem(
                id: node.id,
                width: contentWidth,
                height: totalHeight,
                isDummy: false,
                shapeKind: .compartmentBox(sections: sections, headerLines: headerLines),
                label: node.title,
                tone: .neutral,
                subgraphID: nil
            ))
        }

        return runLayeredLayout(
            items: items,
            edges: model.edges,
            subgraphs: [],
            direction: model.direction,
            kind: kind,
            measurer: measurer
        )
    }

    private static func mapShape(_ shape: MermaidDiagram.NodeShape) -> MermaidShapeKind {
        switch shape {
        case .rectangle: .rectangle
        case .rounded: .rounded
        case .stadium: .stadium
        case .subroutine: .subroutine
        case .cylinder: .cylinder
        case .circle, .startCircle: .circle
        case .doubleCircle: .doubleCircle
        case .endBullseye: .bullseye
        case .diamond: .diamond
        case .hexagon: .hexagon
        case .parallelogram: .parallelogram
        case .trapezoid: .trapezoid
        case .asymmetric: .asymmetric
        }
    }

    private static func nodeSize(for kind: MermaidShapeKind, textSize: CGSize) -> CGSize {
        let padX: CGFloat = 26
        let padY: CGFloat = 16
        switch kind {
        case .diamond:
            let w = max(92, textSize.width * 1.48 + 36)
            let h = max(56, textSize.height * 1.65 + 26)
            return CGSize(width: ceil(w), height: ceil(h))
        case .circle, .doubleCircle:
            let side = max(48, ceil(hypot(textSize.width, textSize.height) + 22))
            return CGSize(width: side, height: side)
        case .hexagon:
            return CGSize(width: max(92, textSize.width + 44), height: max(40, textSize.height + 18))
        case .cylinder:
            return CGSize(width: max(88, textSize.width + 30), height: max(48, textSize.height + 26))
        case .stadium:
            return CGSize(width: max(80, textSize.width + 34), height: max(38, textSize.height + 16))
        case .subroutine:
            return CGSize(width: max(92, textSize.width + 40), height: max(38, textSize.height + 16))
        default:
            return CGSize(width: max(76, textSize.width + padX), height: max(38, textSize.height + padY))
        }
    }

    private static func runLayeredLayout(
        items originalItems: [LayoutItem],
        edges originalEdges: [MermaidDiagram.FlowEdge],
        subgraphs: [MermaidDiagram.FlowSubgraph],
        direction: MermaidDiagram.Direction,
        kind: MermaidDiagram.Kind,
        measurer: MermaidTextMeasurer
    ) -> MermaidScene {
        let isHorizontal = direction.isHorizontal
        let isReversed = direction.isReversed

        // Swap width/height in canonical top-down space when laying out horizontally.
        func majorExtent(_ item: LayoutItem) -> CGFloat { isHorizontal ? item.width : item.height }
        func minorExtent(_ item: LayoutItem) -> CGFloat { isHorizontal ? item.height : item.width }

        var itemMap: [String: LayoutItem] = [:]
        var nodeIDs: [String] = []
        for item in originalItems {
            itemMap[item.id] = item
            nodeIDs.append(item.id)
        }

        // 1. Cycle removal via DFS back-edge reversal (skip self-loops for layering).
        var selfLoops: [MermaidDiagram.FlowEdge] = []
        var nonLoopEdges: [(index: Int, edge: MermaidDiagram.FlowEdge)] = []
        for (idx, edge) in originalEdges.enumerated() {
            if edge.from == edge.to {
                selfLoops.append(edge)
            } else if itemMap[edge.from] != nil, itemMap[edge.to] != nil {
                nonLoopEdges.append((idx, edge))
            }
        }

        var adjOut: [String: [(index: Int, edge: MermaidDiagram.FlowEdge)]] = [:]
        for entry in nonLoopEdges {
            adjOut[entry.edge.from, default: []].append(entry)
        }

        var visited: Set<String> = []
        var onStack: Set<String> = []
        var reversedEdgeIndices: Set<Int> = []

        func dfsCycle(_ u: String) {
            visited.insert(u)
            onStack.insert(u)
            for entry in adjOut[u] ?? [] {
                let v = entry.edge.to
                if onStack.contains(v) {
                    reversedEdgeIndices.insert(entry.index)
                } else if !visited.contains(v) {
                    dfsCycle(v)
                }
            }
            onStack.remove(u)
        }
        for id in nodeIDs where !visited.contains(id) {
            dfsCycle(id)
        }

        let dagEdges: [LayoutEdge] = nonLoopEdges.map { entry in
            let rev = reversedEdgeIndices.contains(entry.index)
            return LayoutEdge(
                originalIndex: entry.index,
                from: rev ? entry.edge.to : entry.edge.from,
                to: rev ? entry.edge.from : entry.edge.to,
                reversed: rev,
                edge: entry.edge
            )
        }

        // 2. Layer assignment (longest path from sources).
        var inDegree: [String: Int] = Dictionary(uniqueKeysWithValues: nodeIDs.map { ($0, 0) })
        var dagAdj: [String: [String]] = [:]
        for e in dagEdges {
            dagAdj[e.from, default: []].append(e.to)
            inDegree[e.to, default: 0] += 1
        }

        var rank: [String: Int] = Dictionary(uniqueKeysWithValues: nodeIDs.map { ($0, 0) })
        var queue = nodeIDs.filter { inDegree[$0] == 0 }
        var topoOrder: [String] = []
        var head = 0
        while head < queue.count {
            let u = queue[head]
            head += 1
            topoOrder.append(u)
            for v in dagAdj[u] ?? [] {
                rank[v] = max(rank[v] ?? 0, (rank[u] ?? 0) + 1)
                inDegree[v, default: 1] -= 1
                if inDegree[v] == 0 {
                    queue.append(v)
                }
            }
        }
        for id in nodeIDs where !topoOrder.contains(id) {
            topoOrder.append(id)
        }

        // Pull source nodes closer to their children when they only feed deeper ranks.
        for u in topoOrder.reversed() {
            let children = dagAdj[u] ?? []
            if !children.isEmpty, dagEdges.allSatisfy({ $0.to != u }) {
                if let minChildRank = children.compactMap({ rank[$0] }).min(), minChildRank > (rank[u] ?? 0) + 1 {
                    rank[u] = minChildRank - 1
                }
            }
        }

        // 3. Insert dummy nodes for edges spanning > 1 rank.
        var expandedEdges: [(from: String, to: String)] = []
        var edgeChains: [(edge: LayoutEdge, chain: [String])] = []
        var dummyCounter = 0

        for e in dagEdges {
            let rFrom = rank[e.from] ?? 0
            let rTo = rank[e.to] ?? 0
            if rTo - rFrom <= 1 {
                expandedEdges.append((e.from, e.to))
                edgeChains.append((e, [e.from, e.to]))
            } else {
                var chain: [String] = [e.from]
                var prev = e.from
                for r in (rFrom + 1)..<rTo {
                    dummyCounter += 1
                    let dummyID = "__dummy_\(dummyCounter)"
                    itemMap[dummyID] = LayoutItem(
                        id: dummyID,
                        width: 4,
                        height: 4,
                        isDummy: true,
                        shapeKind: .rectangle,
                        label: "",
                        tone: .neutral,
                        subgraphID: nil
                    )
                    rank[dummyID] = r
                    expandedEdges.append((prev, dummyID))
                    chain.append(dummyID)
                    prev = dummyID
                }
                expandedEdges.append((prev, e.to))
                chain.append(e.to)
                edgeChains.append((e, chain))
            }
        }

        let maxRank = rank.values.max() ?? 0
        var layers: [[String]] = Array(repeating: [], count: maxRank + 1)
        for id in nodeIDs {
            layers[rank[id] ?? 0].append(id)
        }
        if dummyCounter > 0 {
            for dummyIdx in 1...dummyCounter {
                let dummyID = "__dummy_\(dummyIdx)"
                if let r = rank[dummyID] {
                    layers[r].append(dummyID)
                }
            }
        }

        // 4. Crossing minimization (4 barycenter sweeps alternating down and up).
        var parentsOf: [String: [String]] = [:]
        var childrenOf: [String: [String]] = [:]
        for (u, v) in expandedEdges {
            childrenOf[u, default: []].append(v)
            parentsOf[v, default: []].append(u)
        }

        if layers.count > 1 {
            for pass in 0..<4 {
                let down = (pass % 2 == 0)
                let layerRange: [Int] = down ? Array(1..<layers.count) : Array((0..<(layers.count - 1)).reversed())
            for r in layerRange {
                let refLayer = down ? layers[r - 1] : layers[r + 1]
                let refPos = Dictionary(uniqueKeysWithValues: refLayer.enumerated().map { ($0.element, Double($0.offset)) })
                let currentIndex = Dictionary(uniqueKeysWithValues: layers[r].enumerated().map { ($0.element, Double($0.offset)) })

                layers[r].sort { a, b in
                    let neighborsA = (down ? parentsOf[a] : childrenOf[a]) ?? []
                    let neighborsB = (down ? parentsOf[b] : childrenOf[b]) ?? []
                    let scoreA = neighborsA.isEmpty
                        ? (currentIndex[a] ?? 0)
                        : neighborsA.compactMap { refPos[$0] }.reduce(0, +) / Double(neighborsA.count)
                    let scoreB = neighborsB.isEmpty
                        ? (currentIndex[b] ?? 0)
                        : neighborsB.compactMap { refPos[$0] }.reduce(0, +) / Double(neighborsB.count)
                    if abs(scoreA - scoreB) > 0.001 { return scoreA < scoreB }
                    return (currentIndex[a] ?? 0) < (currentIndex[b] ?? 0)
                }
            }
        }
        }

        // 5. Brandes-Köpf horizontal coordinate assignment (4 directional alignments + median combination).
        let nodeGap: CGFloat = isHorizontal ? 28 : 34
        let rankGap: CGFloat = isHorizontal ? 58 : 48

        let minorCoords = brandesKopfCoordinates(
            layers: layers,
            parentsOf: parentsOf,
            childrenOf: childrenOf,
            minorExtent: { minorExtent(itemMap[$0]!) },
            nodeGap: nodeGap
        )

        // Compute major (rank) coordinates.
        var layerDepths: [CGFloat] = Array(repeating: 0, count: layers.count)
        for (r, layer) in layers.enumerated() {
            layerDepths[r] = layer.compactMap { itemMap[$0] }.map(majorExtent).max() ?? 36
        }

        var layerMajorCenters: [CGFloat] = Array(repeating: 0, count: layers.count)
        var cursorMajor: CGFloat = 0
        for r in 0..<layers.count {
            let depth = layerDepths[r]
            layerMajorCenters[r] = cursorMajor + depth / 2
            cursorMajor += depth + rankGap
        }
        let totalMajorSpan = max(1, cursorMajor - rankGap)

        // Build final node rects in output orientation.
        var nodeRects: [String: CGRect] = [:]
        for (r, layer) in layers.enumerated() {
            let rawMajor = layerMajorCenters[r]
            let finalMajor = isReversed ? (totalMajorSpan - rawMajor) : rawMajor
            for id in layer {
                guard let item = itemMap[id] else { continue }
                let minor = minorCoords[id] ?? 0
                let center = isHorizontal
                    ? CGPoint(x: finalMajor, y: minor)
                    : CGPoint(x: minor, y: finalMajor)
                nodeRects[id] = CGRect(
                    x: center.x - item.width / 2,
                    y: center.y - item.height / 2,
                    width: item.width,
                    height: item.height
                )
            }
        }

        // Normalize origin with padding (+ extra margin for subgraphs and self-loops).
        let padding: CGFloat = 24
        var clusters: [MermaidClusterPrimitive] = []
        let sgPadX: CGFloat = 18
        let sgPadTop: CGFloat = 34
        let sgPadBottom: CGFloat = 16

        for sg in subgraphs {
            let memberRects = sg.nodeIDs.compactMap { nodeRects[$0] }
            guard var union = memberRects.first else { continue }
            for r in memberRects.dropFirst() { union = union.union(r) }
            let box = CGRect(
                x: union.minX - sgPadX,
                y: union.minY - sgPadTop,
                width: union.width + sgPadX * 2,
                height: union.height + sgPadTop + sgPadBottom
            )
            clusters.append(MermaidClusterPrimitive(id: sg.id, rect: box, title: sg.title))
        }

        // Compute global bounds across all real nodes and clusters.
        var bounds = CGRect.null
        for item in originalItems {
            if let r = nodeRects[item.id] { bounds = bounds.union(r) }
        }
        for c in clusters {
            bounds = bounds.union(c.rect)
        }
        if bounds.isNull { bounds = CGRect(x: 0, y: 0, width: 200, height: 120) }

        let shiftX = padding - bounds.minX
        let shiftY = padding - bounds.minY

        for id in nodeRects.keys {
            nodeRects[id] = nodeRects[id]!.offsetBy(dx: shiftX, dy: shiftY)
        }
        clusters = clusters.map {
            MermaidClusterPrimitive(
                id: $0.id,
                rect: $0.rect.offsetBy(dx: shiftX, dy: shiftY),
                title: $0.title,
                operatorTag: $0.operatorTag,
                dividers: $0.dividers,
                tone: $0.tone
            )
        }

        // Build shapes.
        var shapes: [MermaidShapePrimitive] = []
        shapes.reserveCapacity(originalItems.count)
        for item in originalItems {
            guard let rect = nodeRects[item.id] else { continue }
            shapes.append(MermaidShapePrimitive(
                id: item.id,
                kind: item.shapeKind,
                rect: rect,
                label: item.label,
                tone: item.tone
            ))
        }

        // Route edges and place edge labels cleanly.
        var paths: [MermaidPathPrimitive] = []
        var labels: [MermaidLabelPrimitive] = []
        var usedLabelRects: [CGRect] = []

        for (idx, entry) in edgeChains.enumerated() {
            let chain = entry.edge.reversed ? Array(entry.chain.reversed()) : entry.chain
            guard chain.count >= 2,
                  let srcItem = itemMap[chain.first!],
                  let dstItem = itemMap[chain.last!],
                  let srcRect = nodeRects[chain.first!],
                  let dstRect = nodeRects[chain.last!] else { continue }

            var rawPoints: [CGPoint] = chain.compactMap { nodeRects[$0] }.map { CGPoint(x: $0.midX, y: $0.midY) }
            guard rawPoints.count >= 2 else { continue }

            // Clip start and end points to node boundaries.
            rawPoints[0] = boundaryPort(rect: srcRect, shape: srcItem.shapeKind, toward: rawPoints[1])
            rawPoints[rawPoints.count - 1] = boundaryPort(
                rect: dstRect,
                shape: dstItem.shapeKind,
                toward: rawPoints[rawPoints.count - 2]
            )

            // Offset parallel/back edges slightly so reciprocal edges don't overlap.
            if entry.edge.reversed {
                rawPoints = offsetPathSlightly(rawPoints, amount: 14, isHorizontal: isHorizontal)
            }

            paths.append(MermaidPathPrimitive(
                id: "edge_\(idx)",
                points: rawPoints,
                style: entry.edge.edge.style,
                startMarker: entry.edge.edge.startMarker,
                endMarker: entry.edge.edge.endMarker,
                tone: .subtle,
                smoothed: true
            ))

            if let text = entry.edge.edge.label, !text.isEmpty {
                let mid = midpointAlongPolyline(rawPoints)
                let measured = measurer.measure(text, role: .edge, maxWidth: 160)
                let pillSize = CGSize(width: measured.width + 12, height: measured.height + 6)
                var labelRect = CGRect(
                    x: mid.x - pillSize.width / 2,
                    y: mid.y - pillSize.height / 2,
                    width: pillSize.width,
                    height: pillSize.height
                )
                for _ in 0..<6 where usedLabelRects.contains(where: { $0.intersects(labelRect.insetBy(dx: -2, dy: -2)) }) {
                    labelRect = labelRect.offsetBy(dx: 0, dy: pillSize.height + 4)
                }
                usedLabelRects.append(labelRect)
                labels.append(MermaidLabelPrimitive(
                    text: text,
                    rect: labelRect,
                    role: .edge,
                    alignment: .center,
                    tone: .subtle,
                    hasPillBackground: true
                ))
            }
        }

        // Route self-loops cleanly to the right of the node.
        var maxExtraRight: CGFloat = 0
        for (idx, loop) in selfLoops.enumerated() {
            guard let rect = nodeRects[loop.from] else { continue }
            let loopSpan: CGFloat = 34
            let p0 = CGPoint(x: rect.maxX, y: rect.midY - min(10, rect.height * 0.22))
            let p1 = CGPoint(x: rect.maxX + loopSpan, y: p0.y - 10)
            let p2 = CGPoint(x: rect.maxX + loopSpan, y: rect.midY + min(10, rect.height * 0.22) + 10)
            let p3 = CGPoint(x: rect.maxX, y: rect.midY + min(10, rect.height * 0.22))
            paths.append(MermaidPathPrimitive(
                id: "loop_\(idx)",
                points: [p0, p1, p2, p3],
                style: loop.style,
                startMarker: loop.startMarker,
                endMarker: loop.endMarker,
                tone: .subtle,
                smoothed: true
            ))
            maxExtraRight = max(maxExtraRight, rect.maxX + loopSpan + 12)
            if let text = loop.label, !text.isEmpty {
                let measured = measurer.measure(text, role: .edge, maxWidth: 140)
                let labelRect = CGRect(
                    x: rect.maxX + loopSpan + 6,
                    y: rect.midY - (measured.height + 6) / 2,
                    width: measured.width + 12,
                    height: measured.height + 6
                )
                labels.append(MermaidLabelPrimitive(
                    text: text,
                    rect: labelRect,
                    role: .edge,
                    alignment: .leading,
                    tone: .subtle,
                    hasPillBackground: true
                ))
                maxExtraRight = max(maxExtraRight, labelRect.maxX + 12)
            }
        }

        var finalBounds = CGRect(
            x: 0,
            y: 0,
            width: bounds.width + padding * 2,
            height: bounds.height + padding * 2
        )
        for label in labels {
            finalBounds = finalBounds.union(label.rect.insetBy(dx: -12, dy: -12))
        }
        if maxExtraRight > finalBounds.width {
            finalBounds.size.width = maxExtraRight + padding
        }

        return MermaidScene(
            kind: kind,
            canvasSize: CGSize(width: ceil(max(180, finalBounds.maxX)), height: ceil(max(96, finalBounds.maxY))),
            title: nil,
            clusters: clusters,
            shapes: shapes,
            paths: paths,
            labels: labels
        )
    }

    /// Brandes-Köpf 4-alignment horizontal coordinate assignment with median combination.
    private static func brandesKopfCoordinates(
        layers: [[String]],
        parentsOf: [String: [String]],
        childrenOf: [String: [String]],
        minorExtent: (String) -> CGFloat,
        nodeGap: CGFloat
    ) -> [String: CGFloat] {
        var posInLayer: [String: Int] = [:]
        for layer in layers {
            for (idx, id) in layer.enumerated() { posInLayer[id] = idx }
        }

        func assignPass(down: Bool, leftToRight: Bool) -> [String: CGFloat] {
            var root: [String: String] = [:]
            var align: [String: String] = [:]
            for layer in layers {
                for id in layer {
                    root[id] = id
                    align[id] = id
                }
            }

            let rowIndices: [Int] = layers.count > 1
                ? (down ? Array(1..<layers.count) : Array((0..<(layers.count - 1)).reversed()))
                : []
            for r in rowIndices {
                var rBound = leftToRight ? -1 : Int.max
                let ordered = leftToRight ? layers[r] : Array(layers[r].reversed())
                for v in ordered {
                    let neighbors = ((down ? parentsOf[v] : childrenOf[v]) ?? [])
                        .sorted { (posInLayer[$0] ?? 0) < (posInLayer[$1] ?? 0) }
                    guard !neighbors.isEmpty else { continue }
                    let midLow = (neighbors.count - 1) / 2
                    let midHigh = neighbors.count / 2
                    let medians = leftToRight ? [midLow, midHigh] : [midHigh, midLow]
                    for m in medians {
                        guard align[v] == v else { break }
                        let u = neighbors[m]
                        let uPos = posInLayer[u] ?? 0
                        let valid = leftToRight ? (uPos > rBound) : (uPos < rBound)
                        if valid {
                            align[u] = v
                            root[v] = root[u]
                            align[v] = root[v]
                            rBound = uPos
                        }
                    }
                }
            }

            // Compact blocks cleanly while preserving intra-layer ordering & non-overlap.
            var x: [String: CGFloat] = [:]
            for layer in layers {
                var cursor: CGFloat = 0
                let ordered = leftToRight ? layer : Array(layer.reversed())
                for id in ordered {
                    let half = minorExtent(id) / 2
                    let r = root[id] ?? id
                    if let rootX = x[r] {
                        let desired = leftToRight ? max(cursor + half, rootX) : min(cursor - half, rootX)
                        x[id] = desired
                        cursor = leftToRight ? (desired + half + nodeGap) : (desired - half - nodeGap)
                    } else {
                        let pos = leftToRight ? (cursor + half) : (cursor - half)
                        x[id] = pos
                        x[r] = pos
                        cursor = leftToRight ? (pos + half + nodeGap) : (pos - half - nodeGap)
                    }
                }
            }

            // Re-center each block to its root when feasible without creating overlaps.
            for layer in layers {
                var prevMax: CGFloat = -.greatestFiniteMagnitude
                for id in layer {
                    let half = minorExtent(id) / 2
                    var cur = x[id] ?? 0
                    if cur - half < prevMax + nodeGap {
                        cur = prevMax + nodeGap + half
                        x[id] = cur
                    }
                    prevMax = cur + half
                }
            }

            // Normalize so minimum left edge is 0.
            let minLeft = x.map { $0.value - minorExtent($0.key) / 2 }.min() ?? 0
            for key in x.keys { x[key]! -= minLeft }
            return x
        }

        let passes = [
            assignPass(down: true, leftToRight: true),
            assignPass(down: true, leftToRight: false),
            assignPass(down: false, leftToRight: true),
            assignPass(down: false, leftToRight: false),
        ]

        // Align all 4 passes to the narrowest layout's midpoint, then take the average of the 2 middle values.
        let widths = passes.map { pass in
            pass.map { $0.value + minorExtent($0.key) / 2 }.max() ?? 0
        }
        let targetWidth = widths.min() ?? 0
        let alignedPasses: [[String: CGFloat]] = zip(passes, widths).map { pass, width in
            let offset = (targetWidth - width) / 2
            return pass.mapValues { $0 + offset }
        }

        var combined: [String: CGFloat] = [:]
        for layer in layers {
            for id in layer {
                let vals = alignedPasses.compactMap { $0[id] }.sorted()
                if vals.count == 4 {
                    combined[id] = (vals[1] + vals[2]) / 2
                } else {
                    combined[id] = vals.first ?? 0
                }
            }
            // Final strict non-overlap guarantee inside every layer!
            var prevRight: CGFloat = -.greatestFiniteMagnitude
            for id in layer {
                let half = minorExtent(id) / 2
                var cx = combined[id] ?? 0
                if cx - half < prevRight + nodeGap {
                    cx = prevRight + nodeGap + half
                    combined[id] = cx
                }
                prevRight = cx + half
            }
        }
        return combined
    }

    private static func boundaryPort(rect: CGRect, shape: MermaidShapeKind, toward target: CGPoint) -> CGPoint {
        let cx = rect.midX
        let cy = rect.midY
        let dx = target.x - cx
        let dy = target.y - cy
        let dist = hypot(dx, dy)
        guard dist > 0.001 else { return CGPoint(x: cx, y: cy) }

        switch shape {
        case .circle, .doubleCircle, .bullseye:
            let rx = rect.width / 2
            let ry = rect.height / 2
            let t = 1.0 / hypot(dx / max(1, rx), dy / max(1, ry))
            return CGPoint(x: cx + dx * t, y: cy + dy * t)
        case .diamond:
            let hw = max(1, rect.width / 2)
            let hh = max(1, rect.height / 2)
            let t = 1.0 / (abs(dx) / hw + abs(dy) / hh)
            return CGPoint(x: cx + dx * t, y: cy + dy * t)
        default:
            let hw = max(1, rect.width / 2)
            let hh = max(1, rect.height / 2)
            let tx = abs(dx) > 0.001 ? hw / abs(dx) : .greatestFiniteMagnitude
            let ty = abs(dy) > 0.001 ? hh / abs(dy) : .greatestFiniteMagnitude
            let t = min(tx, ty)
            return CGPoint(x: cx + dx * t, y: cy + dy * t)
        }
    }

    private static func offsetPathSlightly(_ points: [CGPoint], amount: CGFloat, isHorizontal: Bool) -> [CGPoint] {
        guard points.count >= 2 else { return points }
        if points.count == 2 {
            let mid = CGPoint(
                x: (points[0].x + points[1].x) / 2 + (isHorizontal ? 0 : amount),
                y: (points[0].y + points[1].y) / 2 + (isHorizontal ? amount : 0)
            )
            return [points[0], mid, points[1]]
        }
        var updated = points
        for idx in 1..<(updated.count - 1) {
            updated[idx] = CGPoint(
                x: updated[idx].x + (isHorizontal ? 0 : amount),
                y: updated[idx].y + (isHorizontal ? amount : 0)
            )
        }
        return updated
    }

    private static func midpointAlongPolyline(_ points: [CGPoint]) -> CGPoint {
        guard points.count >= 2 else { return points.first ?? .zero }
        var total: CGFloat = 0
        var lengths: [CGFloat] = []
        for i in 0..<(points.count - 1) {
            let len = hypot(points[i + 1].x - points[i].x, points[i + 1].y - points[i].y)
            lengths.append(len)
            total += len
        }
        let target = total / 2
        var walked: CGFloat = 0
        for i in 0..<lengths.count {
            let len = lengths[i]
            if walked + len >= target, len > 0.001 {
                let frac = (target - walked) / len
                return CGPoint(
                    x: points[i].x + (points[i + 1].x - points[i].x) * frac,
                    y: points[i].y + (points[i + 1].y - points[i].y) * frac
                )
            }
            walked += len
        }
        return points[points.count / 2]
    }
}

// MARK: - Sequence Diagram Layout Engine

private enum MermaidSequenceLayout {
    private struct OpenGroup {
        let id: String
        let kind: String
        let label: String
        let startY: CGFloat
        var dividers: [(y: CGFloat, label: String?)]
        var minX: CGFloat
        var maxX: CGFloat
    }

    static func layout(_ model: MermaidDiagram.SequenceModel, measurer: MermaidTextMeasurer) -> MermaidScene {
        let padding: CGFloat = 24
        let boxHeight: CGFloat = 38
        let actorHeight: CGFloat = 54
        let minColGap: CGFloat = 34

        let boxWidths: [CGFloat] = model.participants.map { p in
            let measured = measurer.measure(p.label, role: .nodeBold, maxWidth: 160)
            return max(92, measured.width + 28)
        }

        // Expand column spacing when adjacent messages carry long labels.
        let indexByID = Dictionary(uniqueKeysWithValues: model.participants.enumerated().map { ($0.element.id, $0.offset) })
        var colGaps = Array(repeating: minColGap, count: max(0, model.participants.count - 1))
        for event in model.events {
            if case let .message(from, to, text, _, _, _, _) = event,
               let i = indexByID[from], let j = indexByID[to], abs(i - j) == 1 {
                let needed = measurer.measure(text, role: .edge, maxWidth: 220).width + 36
                let left = min(i, j)
                let currentSpan = (boxWidths[left] + boxWidths[left + 1]) / 2 + colGaps[left]
                if needed > currentSpan {
                    colGaps[left] += (needed - currentSpan)
                }
            }
        }

        let headerHeight: CGFloat = model.participants.contains(where: \.isActor) ? actorHeight : boxHeight
        var centerX: [CGFloat] = []
        var cursorX = padding
        for i in 0..<model.participants.count {
            let w = boxWidths[i]
            centerX.append(cursorX + w / 2)
            cursorX += w
            if i < colGaps.count { cursorX += colGaps[i] }
        }
        var maxRight = cursorX + padding

        var shapes: [MermaidShapePrimitive] = []
        var paths: [MermaidPathPrimitive] = []
        var labels: [MermaidLabelPrimitive] = []
        var clusters: [MermaidClusterPrimitive] = []

        let topY = padding
        for (i, p) in model.participants.enumerated() {
            let h = p.isActor ? actorHeight : boxHeight
            let rect = CGRect(x: centerX[i] - boxWidths[i] / 2, y: topY + (headerHeight - h) / 2, width: boxWidths[i], height: h)
            shapes.append(MermaidShapePrimitive(
                id: "seq_top_\(p.id)",
                kind: p.isActor ? .actor : .rounded,
                rect: rect,
                label: p.label,
                tone: .neutral
            ))
        }

        var cursorY = topY + headerHeight + 28
        var groupStack: [OpenGroup] = []
        var activeStarts: [String: [CGFloat]] = [:]
        var activationBoxes: [(participantIdx: Int, startY: CGFloat, endY: CGFloat, depth: Int)] = []
        var messageCounter = 0

        func touchGroups(minX: CGFloat, maxX: CGFloat) {
            for idx in groupStack.indices {
                groupStack[idx].minX = min(groupStack[idx].minX, minX)
                groupStack[idx].maxX = max(groupStack[idx].maxX, maxX)
            }
        }

        for (eventIdx, event) in model.events.enumerated() {
            switch event {
            case let .message(from, to, text, style, marker, activateTarget, deactivateSource):
                guard let fromIdx = indexByID[from], let toIdx = indexByID[to] else { continue }
                messageCounter += 1
                let displayText = model.autonumber && !text.isEmpty ? "\(messageCounter). \(text)" : text
                let x1 = centerX[fromIdx]
                let x2 = centerX[toIdx]

                if fromIdx == toIdx {
                    let textSize = measurer.measure(displayText, role: .edge, maxWidth: 180)
                    let loopW: CGFloat = max(44, min(64, textSize.width * 0.4 + 28))
                    let loopH: CGFloat = 28
                    let y0 = cursorY
                    let y1 = y0 + loopH
                    paths.append(MermaidPathPrimitive(
                        id: "seq_msg_\(eventIdx)",
                        points: [
                            CGPoint(x: x1, y: y0),
                            CGPoint(x: x1 + loopW, y: y0),
                            CGPoint(x: x1 + loopW, y: y1),
                            CGPoint(x: x1, y: y1),
                        ],
                        style: style,
                        startMarker: .none,
                        endMarker: marker,
                        tone: .primary,
                        smoothed: false
                    ))
                    if !displayText.isEmpty {
                        let labelRect = CGRect(
                            x: x1 + loopW + 8,
                            y: y0 + (loopH - textSize.height) / 2,
                            width: textSize.width + 8,
                            height: textSize.height
                        )
                        labels.append(MermaidLabelPrimitive(
                            text: displayText,
                            rect: labelRect,
                            role: .edge,
                            alignment: .leading,
                            tone: .primary
                        ))
                        maxRight = max(maxRight, labelRect.maxX + padding)
                        touchGroups(minX: x1 - 24, maxX: labelRect.maxX + 12)
                    } else {
                        touchGroups(minX: x1 - 24, maxX: x1 + loopW + 16)
                    }
                    cursorY = y1 + 26
                } else {
                    let textSize = measurer.measure(displayText, role: .edge, maxWidth: max(120, abs(x2 - x1) - 16))
                    let y = cursorY + (displayText.isEmpty ? 4 : textSize.height + 6)
                    paths.append(MermaidPathPrimitive(
                        id: "seq_msg_\(eventIdx)",
                        points: [CGPoint(x: x1, y: y), CGPoint(x: x2, y: y)],
                        style: style,
                        startMarker: .none,
                        endMarker: marker,
                        tone: .primary,
                        smoothed: false
                    ))
                    if !displayText.isEmpty {
                        let labelRect = CGRect(
                            x: (x1 + x2) / 2 - (textSize.width + 8) / 2,
                            y: y - textSize.height - 6,
                            width: textSize.width + 8,
                            height: textSize.height
                        )
                        labels.append(MermaidLabelPrimitive(
                            text: displayText,
                            rect: labelRect,
                            role: .edge,
                            alignment: .center,
                            tone: .primary
                        ))
                    }
                    touchGroups(minX: min(x1, x2) - 24, maxX: max(x1, x2) + 24)
                    if activateTarget {
                        activeStarts[to, default: []].append(y)
                    }
                    if deactivateSource, let startY = activeStarts[from]?.popLast() {
                        activationBoxes.append((fromIdx, startY, y, activeStarts[from]?.count ?? 0))
                    }
                    cursorY = y + 26
                }

            case let .note(placement, participants, text):
                let indices = participants.compactMap { indexByID[$0] }
                guard let firstIdx = indices.first else { continue }
                let textSize = measurer.measure(text, role: .caption, maxWidth: 180)
                let noteW = max(84, textSize.width + 24)
                let noteH = max(30, textSize.height + 14)
                let noteX: CGFloat
                switch placement {
                case .leftOf:
                    noteX = max(padding, centerX[firstIdx] - noteW - 14)
                case .rightOf:
                    noteX = centerX[firstIdx] + 14
                case .over:
                    let minC = indices.map { centerX[$0] }.min() ?? centerX[firstIdx]
                    let maxC = indices.map { centerX[$0] }.max() ?? centerX[firstIdx]
                    let spanW = max(noteW, (maxC - minC) + 44)
                    noteX = (minC + maxC) / 2 - spanW / 2
                    let rect = CGRect(x: max(padding, noteX), y: cursorY, width: spanW, height: noteH)
                    shapes.append(MermaidShapePrimitive(id: "seq_note_\(eventIdx)", kind: .note, rect: rect, label: text, tone: .warning))
                    maxRight = max(maxRight, rect.maxX + padding)
                    touchGroups(minX: rect.minX - 12, maxX: rect.maxX + 12)
                    cursorY += noteH + 18
                    continue
                }
                let rect = CGRect(x: noteX, y: cursorY, width: noteW, height: noteH)
                shapes.append(MermaidShapePrimitive(id: "seq_note_\(eventIdx)", kind: .note, rect: rect, label: text, tone: .warning))
                maxRight = max(maxRight, rect.maxX + padding)
                touchGroups(minX: rect.minX - 12, maxX: rect.maxX + 12)
                cursorY += noteH + 18

            case .activate(let pid):
                activeStarts[pid, default: []].append(cursorY - 12)

            case .deactivate(let pid):
                if let idx = indexByID[pid], let startY = activeStarts[pid]?.popLast() {
                    activationBoxes.append((idx, startY, cursorY - 6, activeStarts[pid]?.count ?? 0))
                }

            case let .groupStart(kind, label):
                let defaultMin = (centerX.first ?? padding) - 32
                let defaultMax = (centerX.last ?? padding + 100) + 32
                groupStack.append(OpenGroup(
                    id: "seq_grp_\(eventIdx)",
                    kind: kind,
                    label: label,
                    startY: cursorY,
                    dividers: [],
                    minX: defaultMin,
                    maxX: defaultMax
                ))
                cursorY += 30

            case let .groupBranch(_, label):
                if !groupStack.isEmpty {
                    groupStack[groupStack.count - 1].dividers.append((y: cursorY, label: label.isEmpty ? nil : label))
                    cursorY += 26
                }

            case .groupEnd:
                if let closed = groupStack.popLast() {
                    let rect = CGRect(
                        x: max(padding * 0.5, closed.minX - 12),
                        y: closed.startY,
                        width: max(120, closed.maxX - closed.minX + 24),
                        height: max(36, cursorY - closed.startY + 8)
                    )
                    clusters.append(MermaidClusterPrimitive(
                        id: closed.id,
                        rect: rect,
                        title: closed.label,
                        operatorTag: closed.kind,
                        dividers: closed.dividers
                    ))
                    maxRight = max(maxRight, rect.maxX + padding)
                    cursorY += 18
                }
            }
        }

        // Close any still-open activation bars at bottom of lifelines.
        for (pid, stack) in activeStarts {
            guard let idx = indexByID[pid] else { continue }
            for (depth, startY) in stack.enumerated() {
                activationBoxes.append((idx, startY, cursorY, depth))
            }
        }

        let bottomBoxTop = cursorY + 12
        var lifelines: [MermaidPathPrimitive] = []
        for (i, p) in model.participants.enumerated() {
            let lineTop = topY + headerHeight
            lifelines.append(MermaidPathPrimitive(
                id: "seq_life_\(p.id)",
                points: [CGPoint(x: centerX[i], y: lineTop), CGPoint(x: centerX[i], y: bottomBoxTop)],
                style: .dashed,
                startMarker: .none,
                endMarker: .none,
                tone: .subtle,
                smoothed: false
            ))
            let h = p.isActor ? actorHeight : boxHeight
            let bottomRect = CGRect(x: centerX[i] - boxWidths[i] / 2, y: bottomBoxTop, width: boxWidths[i], height: h)
            shapes.append(MermaidShapePrimitive(
                id: "seq_bot_\(p.id)",
                kind: p.isActor ? .actor : .rounded,
                rect: bottomRect,
                label: p.label,
                tone: .neutral
            ))
        }

        for (idx, act) in activationBoxes.enumerated() {
            let barW: CGFloat = 10
            let rect = CGRect(
                x: centerX[act.participantIdx] - barW / 2 + CGFloat(act.depth) * 4,
                y: act.startY,
                width: barW,
                height: max(14, act.endY - act.startY)
            )
            shapes.append(MermaidShapePrimitive(
                id: "seq_act_\(idx)",
                kind: .rectangle,
                rect: rect,
                label: "",
                tone: .accentBlue
            ))
        }

        let totalHeight = bottomBoxTop + headerHeight + padding
        return MermaidScene(
            kind: .sequence,
            canvasSize: CGSize(width: ceil(max(240, maxRight)), height: ceil(max(160, totalHeight))),
            title: nil,
            clusters: clusters,
            shapes: shapes,
            paths: lifelines + paths,
            labels: labels
        )
    }
}

// MARK: - Pie Chart Layout Engine

private enum MermaidPieLayout {
    private static let tones: [MermaidSemanticTone] = [
        .accentBlue, .accentPurple, .accentTeal, .positive, .warning, .negative, .subtle,
    ]

    static func layout(_ model: MermaidDiagram.PieModel, measurer: MermaidTextMeasurer) -> MermaidScene {
        let padding: CGFloat = 24
        let titleHeight: CGFloat = model.title == nil ? 0 : 28
        let radius: CGFloat = 86
        let center = CGPoint(x: padding + radius + 8, y: padding + titleHeight + radius + 8)
        let total = max(0.0001, model.slices.reduce(0) { $0 + $1.value })

        var shapes: [MermaidShapePrimitive] = []
        var labels: [MermaidLabelPrimitive] = []
        var startAngle: CGFloat = -.pi / 2

        let legendX = center.x + radius + 36
        var legendY = padding + titleHeight + 14
        var maxLegendRight = legendX + 120

        for (idx, slice) in model.slices.enumerated() {
            let fraction = slice.value / total
            let sweep = CGFloat(fraction) * .pi * 2
            let endAngle = startAngle + sweep
            let tone = tones[idx % tones.count]

            shapes.append(MermaidShapePrimitive(
                id: "pie_slice_\(idx)",
                kind: .pieSlice(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle),
                rect: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2),
                label: "",
                tone: tone
            ))

            if fraction >= 0.06 {
                let midAngle = (startAngle + endAngle) / 2
                let pctText = "\(Int((fraction * 100).rounded()))%"
                let measured = measurer.measure(pctText, role: .caption, maxWidth: 60)
                let lx = center.x + cos(midAngle) * radius * 0.62 - measured.width / 2
                let ly = center.y + sin(midAngle) * radius * 0.62 - measured.height / 2
                labels.append(MermaidLabelPrimitive(
                    text: pctText,
                    rect: CGRect(x: lx, y: ly, width: measured.width + 6, height: measured.height + 2),
                    role: .caption,
                    alignment: .center,
                    tone: .primary,
                    hasPillBackground: true
                ))
            }

            // Legend row
            let swatchRect = CGRect(x: legendX, y: legendY + 3, width: 12, height: 12)
            shapes.append(MermaidShapePrimitive(
                id: "pie_swatch_\(idx)",
                kind: .rounded,
                rect: swatchRect,
                label: "",
                tone: tone
            ))
            let pctFormatted = String(format: "%.0f%%", fraction * 100)
            let legendText: String
            if model.showData {
                let num = slice.value.rounded() == slice.value ? String(Int(slice.value)) : String(format: "%.1f", slice.value)
                legendText = "\(slice.label) (\(num) · \(pctFormatted))"
            } else {
                legendText = "\(slice.label) · \(pctFormatted)"
            }
            let textSize = measurer.measure(legendText, role: .node, maxWidth: 220)
            let textRect = CGRect(x: legendX + 20, y: legendY, width: textSize.width + 6, height: max(18, textSize.height))
            labels.append(MermaidLabelPrimitive(
                text: legendText,
                rect: textRect,
                role: .node,
                alignment: .leading,
                tone: .primary
            ))
            maxLegendRight = max(maxLegendRight, textRect.maxX)
            legendY += max(22, textSize.height + 6)
            startAngle = endAngle
        }

        let canvasW = ceil(max(center.x + radius + padding, maxLegendRight + padding))
        let canvasH = ceil(max(center.y + radius + padding, legendY + padding))

        if let title = model.title, !title.isEmpty {
            let titleSize = measurer.measure(title, role: .title, maxWidth: canvasW - padding * 2)
            labels.append(MermaidLabelPrimitive(
                text: title,
                rect: CGRect(x: (canvasW - titleSize.width) / 2, y: padding * 0.65, width: titleSize.width, height: titleSize.height),
                role: .title,
                alignment: .center,
                tone: .primary
            ))
        }

        return MermaidScene(
            kind: .pie,
            canvasSize: CGSize(width: canvasW, height: canvasH),
            title: model.title,
            clusters: [],
            shapes: shapes,
            paths: [],
            labels: labels
        )
    }
}

// MARK: - Timeline Layout Engine

private enum MermaidTimelineLayout {
    private static let sectionTones: [MermaidSemanticTone] = [
        .accentBlue, .accentPurple, .accentTeal, .positive, .warning,
    ]

    static func layout(_ model: MermaidDiagram.TimelineModel, measurer: MermaidTextMeasurer) -> MermaidScene {
        let padding: CGFloat = 24
        let titleHeight: CGFloat = model.title == nil ? 0 : 30
        let colWidth: CGFloat = 156
        let colGap: CGFloat = 18
        let sectionHeaderH: CGFloat = model.periods.contains(where: { $0.section != nil }) ? 30 : 0
        let spineY = padding + titleHeight + sectionHeaderH + 46

        var clusters: [MermaidClusterPrimitive] = []
        var shapes: [MermaidShapePrimitive] = []
        var paths: [MermaidPathPrimitive] = []
        var labels: [MermaidLabelPrimitive] = []

        var sectionOrder: [String] = []
        var sectionRanges: [String: (minX: CGFloat, maxX: CGFloat)] = [:]
        var maxBottom: CGFloat = spineY + 48

        for (idx, item) in model.periods.enumerated() {
            let colX = padding + CGFloat(idx) * (colWidth + colGap)
            let midX = colX + colWidth / 2
            let sectionTone: MermaidSemanticTone
            if let sec = item.section {
                if !sectionOrder.contains(sec) { sectionOrder.append(sec) }
                let secIdx = sectionOrder.firstIndex(of: sec) ?? 0
                sectionTone = sectionTones[secIdx % sectionTones.count]
                if let existing = sectionRanges[sec] {
                    sectionRanges[sec] = (min(existing.minX, colX), max(existing.maxX, colX + colWidth))
                } else {
                    sectionRanges[sec] = (colX, colX + colWidth)
                }
            } else {
                sectionTone = sectionTones[idx % sectionTones.count]
            }

            // Period header above spine
            let periodSize = measurer.measure(item.period, role: .nodeBold, maxWidth: colWidth - 16)
            let periodRect = CGRect(
                x: colX + 4,
                y: spineY - periodSize.height - 22,
                width: colWidth - 8,
                height: periodSize.height + 10
            )
            shapes.append(MermaidShapePrimitive(
                id: "tl_period_\(idx)",
                kind: .rounded,
                rect: periodRect,
                label: item.period,
                tone: sectionTone
            ))

            // Milestone dot on spine
            let dotRect = CGRect(x: midX - 5, y: spineY - 5, width: 10, height: 10)
            shapes.append(MermaidShapePrimitive(
                id: "tl_dot_\(idx)",
                kind: .circle,
                rect: dotRect,
                label: "",
                tone: sectionTone
            ))

            // Event cards below spine
            var cardY = spineY + 20
            if !item.events.isEmpty {
                paths.append(MermaidPathPrimitive(
                    id: "tl_stem_\(idx)",
                    points: [CGPoint(x: midX, y: spineY + 5), CGPoint(x: midX, y: cardY)],
                    style: .dashed,
                    startMarker: .none,
                    endMarker: .none,
                    tone: .subtle,
                    smoothed: false
                ))
            }
            for (eIdx, eventText) in item.events.enumerated() {
                let textSize = measurer.measure(eventText, role: .caption, maxWidth: colWidth - 22)
                let cardH = max(30, textSize.height + 14)
                let cardRect = CGRect(x: colX, y: cardY, width: colWidth, height: cardH)
                shapes.append(MermaidShapePrimitive(
                    id: "tl_ev_\(idx)_\(eIdx)",
                    kind: .rounded,
                    rect: cardRect,
                    label: eventText,
                    tone: .neutral
                ))
                cardY += cardH + 8
                maxBottom = max(maxBottom, cardY)
            }
        }

        // Horizontal timeline spine
        let totalW = max(240, padding * 2 + CGFloat(model.periods.count) * colWidth + CGFloat(max(0, model.periods.count - 1)) * colGap)
        if model.periods.count >= 1 {
            let firstX = padding + colWidth / 2
            let lastX = padding + CGFloat(model.periods.count - 1) * (colWidth + colGap) + colWidth / 2
            paths.insert(MermaidPathPrimitive(
                id: "tl_spine",
                points: [CGPoint(x: max(padding, firstX - 24), y: spineY), CGPoint(x: min(totalW - padding, lastX + 24), y: spineY)],
                style: .solid,
                startMarker: .none,
                endMarker: .arrow,
                tone: .subtle,
                smoothed: false
            ), at: 0)
        }

        // Section banners
        for (idx, sec) in sectionOrder.enumerated() {
            guard let range = sectionRanges[sec] else { continue }
            let box = CGRect(
                x: range.minX - 6,
                y: padding + titleHeight,
                width: (range.maxX - range.minX) + 12,
                height: maxBottom - (padding + titleHeight) + 8
            )
            clusters.append(MermaidClusterPrimitive(
                id: "tl_sec_\(idx)",
                rect: box,
                title: sec,
                tone: sectionTones[idx % sectionTones.count]
            ))
        }

        if let title = model.title, !title.isEmpty {
            let titleSize = measurer.measure(title, role: .title, maxWidth: totalW - padding * 2)
            labels.append(MermaidLabelPrimitive(
                text: title,
                rect: CGRect(x: (totalW - titleSize.width) / 2, y: padding * 0.6, width: titleSize.width, height: titleSize.height),
                role: .title,
                alignment: .center,
                tone: .primary
            ))
        }

        return MermaidScene(
            kind: .timeline,
            canvasSize: CGSize(width: ceil(totalW), height: ceil(maxBottom + padding)),
            title: model.title,
            clusters: clusters,
            shapes: shapes,
            paths: paths,
            labels: labels
        )
    }
}
