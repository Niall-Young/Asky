import CoreGraphics
import CoreText
import Foundation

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
        let total: Double

        fileprivate init?(title: String?, showData: Bool, slices: [PieSlice]) {
            let total = slices.reduce(0) { $0 + $1.value }
            guard total.isFinite, total > 0 else { return nil }
            self.title = title
            self.showData = showData
            self.slices = slices
            self.total = total
        }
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

    private static let directivePattern = try? NSRegularExpression(pattern: #"%%\{[\s\S]*?\}%%"#)

    private static func preprocessLines(_ source: String) -> [String] {
        var cleaned = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        // Strip %%{init: ...}%% directives (single or multi-line).
        if let regex = directivePattern {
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
        // Pseudostates share the public model's String IDs. Reserve explicit names
        // even when they occur after [*] so node registration cannot merge them.
        var reservedIDs: Set<String> = []
        for line in lines where line.contains("__start_") || line.contains("__end_") {
            for token in line.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }) {
                reservedIDs.insert(String(token))
            }
        }
        var startCounter = 0
        var endCounter = 0

        func ensureNode(_ rawID: String, isStart: Bool = false, isEnd: Bool = false) -> String {
            let id: String
            let shape: NodeShape
            let label: String
            if rawID == "[*]" {
                if isStart {
                    repeat { startCounter += 1 } while reservedIDs.contains("__start_\(startCounter)")
                    id = "__start_\(startCounter)"
                    shape = .startCircle
                    label = ""
                } else {
                    repeat { endCounter += 1 } while reservedIDs.contains("__end_\(endCounter)")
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

    private static let multiplicityPattern = try? NSRegularExpression(pattern: #""[^"]*""#)

    private static func stripQuotedMultiplicity(_ raw: String, keepFirst: Bool) -> String {
        var cleaned = raw
        if let regex = multiplicityPattern {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }
        let tokens = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        return (keepFirst ? tokens.first : tokens.last) ?? ""
    }

    // MARK: - ER Diagram Parser

    private static let erPattern = try? NSRegularExpression(
        pattern: #"^([A-Za-z0-9_\-]+)\s+(\|\||\|o|o\||\}\||\}\{?|o\{|\|?\{|o\|)(--|\.\.)(\|\||\|o|o\||\{\||o\{|\|\{|\}o|\}\|)\s+([A-Za-z0-9_\-]+)(?:\s*:\s*(.*))?$"#
    )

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
                if let val = Double(rawVal), val.isFinite, val > 0 {
                    let label = decodeLabel(rawLabel)
                    if !label.isEmpty {
                        slices.append(PieSlice(label: label, value: val))
                    }
                }
            }
        }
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
