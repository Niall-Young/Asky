import CoreGraphics
import Foundation
import os
import Testing
@testable import Contracts

@Suite("MermaidDiagram")
struct MermaidDiagramTests {
    @Test("Parses and lays out TD flowchart with multiple node shapes, subgraphs, and solid/dashed labeled edges")
    func flowchartTopDownLayout() {
        let source = """
        %% Comment header
        flowchart TD
            subgraph Core["Processing Core"]
                A([Start]) --> B{Valid?}
                B -->|Yes| C[(Database)]
                B -.->|Retry| D[Worker]
                D ==> E((Done))
            end
        """

        let diagram = MermaidDiagram.parse(source)
        #expect(diagram != nil)
        #expect(diagram?.kind == .flowchart)

        let scene = diagram!.layout()
        #expect(scene.shapes.count == 5)
        #expect(scene.paths.count == 4)
        #expect(scene.clusters.count == 1)
        #expect(scene.clusters.first?.title == "Processing Core")
        #expect(scene.labels.map(\.text).contains("Yes"))
        #expect(scene.labels.map(\.text).contains("Retry"))

        // Verify top-down rank ordering: Start is above Valid?, which is above Database and Worker.
        let rectByID = Dictionary(uniqueKeysWithValues: scene.shapes.map { ($0.id, $0.rect) })
        #expect(rectByID["A"]!.midY < rectByID["B"]!.midY)
        #expect(rectByID["B"]!.midY < rectByID["C"]!.midY)
        #expect(rectByID["B"]!.midY < rectByID["D"]!.midY)
        #expect(rectByID["D"]!.midY < rectByID["E"]!.midY)

        // Verify no two nodes overlap.
        for i in 0..<scene.shapes.count {
            for j in (i + 1)..<scene.shapes.count {
                #expect(!scene.shapes[i].rect.intersects(scene.shapes[j].rect))
            }
        }
    }

    @Test("Respects LR, RL, and BT flowchart orientations")
    func flowchartDirections() {
        let lr = MermaidDiagram.parse("graph LR\nA[Input] --> B[Output]")!.layout()
        let lrMap = Dictionary(uniqueKeysWithValues: lr.shapes.map { ($0.id, $0.rect) })
        #expect(lrMap["A"]!.midX < lrMap["B"]!.midX)

        let rl = MermaidDiagram.parse("graph RL\nA[Input] --> B[Output]")!.layout()
        let rlMap = Dictionary(uniqueKeysWithValues: rl.shapes.map { ($0.id, $0.rect) })
        #expect(rlMap["A"]!.midX > rlMap["B"]!.midX)

        let bt = MermaidDiagram.parse("flowchart BT\nA[Bottom] --> B[Top]")!.layout()
        let btMap = Dictionary(uniqueKeysWithValues: bt.shapes.map { ($0.id, $0.rect) })
        #expect(btMap["A"]!.midY > btMap["B"]!.midY)
    }

    @Test("Handles cyclic graphs gracefully without infinite loops")
    func cyclicFlowchart() {
        let source = """
        flowchart TD
            A[Fetch] --> B[Validate]
            B --> C[Commit]
            B -->|Retry| A
        """
        let diagram = MermaidDiagram.parse(source)
        #expect(diagram != nil)
        let scene = diagram!.layout()
        #expect(scene.shapes.count == 3)
        #expect(scene.paths.count == 3)
    }

    @Test("Parses and lays out sequenceDiagram with participants, actors, notes, activation, and alt/else grouping frame")
    func sequenceDiagramLayout() {
        let source = """
        sequenceDiagram
            autonumber
            actor U as User
            participant S as Server
            U->>+S: POST /chat
            Note right of S: Validate token
            alt Authorized
                S-->>-U: 200 OK
            else Denied
                S--xU: 401 Unauthorized
            end
        """
        let diagram = MermaidDiagram.parse(source)
        #expect(diagram?.kind == .sequence)
        let scene = diagram!.layout()

        #expect(scene.clusters.count == 1)
        #expect(scene.clusters.first?.operatorTag == "alt")
        #expect(scene.clusters.first?.dividers.count == 1)
        #expect(scene.clusters.first?.dividers.first?.label == "Denied")
        #expect(scene.shapes.contains(where: { $0.kind == .note && $0.label == "Validate token" }))
        #expect(scene.shapes.contains(where: { $0.kind == .actor && $0.label == "User" }))
        #expect(scene.labels.contains(where: { $0.text == "1. POST /chat" }))
    }

    @Test("Parses and lays out stateDiagram-v2 with start/end pseudostates and descriptions")
    func stateDiagramLayout() {
        let source = """
        stateDiagram-v2
            [*] --> Idle
            Idle --> Running : start
            Running : Active worker
            Running --> [*]
        """
        let diagram = MermaidDiagram.parse(source)
        #expect(diagram?.kind == .state)
        let scene = diagram!.layout()

        #expect(scene.shapes.contains(where: { $0.kind == .circle }))
        #expect(scene.shapes.contains(where: { $0.kind == .bullseye }))
        #expect(scene.shapes.contains(where: {
            if case let .compartmentBox(sections, headers) = $0.kind {
                return headers == ["Running"] && sections.first == ["Active worker"]
            }
            return false
        }))
    }

    @Test("Parses and lays out classDiagram and erDiagram compartment boxes")
    func classAndERDiagramLayout() {
        let classSource = """
        classDiagram
            class Animal {
                <<abstract>>
                +String name
                +speak() void
            }
            class Dog {
                +bark() void
            }
            Animal <|-- Dog : inherits
        """
        let classDiagram = MermaidDiagram.parse(classSource)
        #expect(classDiagram?.kind == .classDiagram)
        let classScene = classDiagram!.layout()
        #expect(classScene.shapes.count == 2)
        #expect(classScene.paths.first?.startMarker == .hollowTriangle)

        let erSource = """
        erDiagram
            CUSTOMER ||--o{ ORDER : places
            CUSTOMER {
                string id PK
                string email UK
            }
            ORDER {
                string id PK
                int total
            }
        """
        let erDiagram = MermaidDiagram.parse(erSource)
        #expect(erDiagram?.kind == .erDiagram)
        let erScene = erDiagram!.layout()
        #expect(erScene.shapes.count == 2)
        #expect(erScene.paths.first?.startMarker == .crowsFootOne)
        #expect(erScene.paths.first?.endMarker == .crowsFootZeroOrMany)
    }

    @Test("Parses and lays out pie chart with slices summing to full circle")
    func pieChartLayout() {
        let source = """
        pie showData
            title Language Share
            "Swift" : 60
            "Python" : 25
            "Shell" : 15
        """
        let diagram = MermaidDiagram.parse(source)
        #expect(diagram?.kind == .pie)
        let scene = diagram!.layout()
        let sweeps: [CGFloat] = scene.shapes.compactMap {
            if case let .pieSlice(_, _, start, end) = $0.kind { return end - start }
            return nil
        }
        #expect(sweeps.count == 3)
        let totalAngle = sweeps.reduce(0, +)
        #expect(abs(totalAngle - (.pi * 2)) < 0.01)
        #expect(scene.title == "Language Share")
    }

    @Test("Parses and lays out timeline with sections and continuation events")
    func timelineLayout() {
        let source = """
        timeline
            title Release Plan
            section Wave 1
                Q1 : Capture Engine : Native Mermaid
                : SVG Sandbox
            section Wave 2
                Q2 : Context Cards
        """
        let diagram = MermaidDiagram.parse(source)
        #expect(diagram?.kind == .timeline)
        let scene = diagram!.layout()
        #expect(scene.clusters.count == 2)
        #expect(scene.shapes.contains(where: { $0.label == "SVG Sandbox" }))
        #expect(scene.title == "Release Plan")
    }

    @Test("Returns nil gracefully for unclosed blocks or unsupported syntax so chat falls back to code block")
    func gracefulFallbackOnIncompleteOrUnsupported() {
        #expect(MermaidDiagram.parse("") == nil)
        #expect(MermaidDiagram.parse("gantt\n    title A Gantt Diagram") == nil)
        #expect(MermaidDiagram.parse("flowchart TD\n    subgraph Unclosed\n        A --> B") == nil)
        #expect(MermaidDiagram.parse("sequenceDiagram\n    alt Incomplete\n        A->>B: hi") == nil)
    }

    private func expectFinite(_ scene: MermaidScene) {
        func finite(_ rect: CGRect) -> Bool {
            rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite
        }
        #expect(scene.canvasSize.width.isFinite && scene.canvasSize.height.isFinite)
        #expect(scene.clusters.allSatisfy { finite($0.rect) && $0.dividers.allSatisfy { $0.y.isFinite } })
        #expect(scene.labels.allSatisfy { finite($0.rect) })
        #expect(scene.paths.allSatisfy { $0.points.allSatisfy { $0.x.isFinite && $0.y.isFinite } })
        #expect(scene.shapes.allSatisfy { shape in
            guard finite(shape.rect) else { return false }
            if case let .pieSlice(center, radius, start, end) = shape.kind {
                return center.x.isFinite && center.y.isFinite && radius.isFinite && start.isFinite && end.isFinite
            }
            return true
        })
    }

    @Test("Pie legends stay compact across the signed integer boundary")
    func pieShowDataRange() throws {
        for (raw, displayed) in [
            ("1e20", "1e+20"),
            ("9223372036854774784", "9223372036854774784"),
            (String(Int.max), "9.22337e+18"), // Double rounds Int.max up to 2^63.
            ("9223372036854775808", "9.22337e+18"),
            ("9223372036854777856", "9.22337e+18"),
            (String(Double.greatestFiniteMagnitude), "1.79769e+308"),
            ("42", "42"), ("3.2", "3.2")
        ] {
            let diagram = try #require(MermaidDiagram.parse("pie showData\n\"Total\" : \(raw)"))
            let scene = diagram.layout()
            expectFinite(scene)
            #expect(scene.labels.map(\.text) == ["100%", "Total  \(displayed) (100%)"])
        }
    }

    @Test("Nonpositive and nonfinite slices are ignored, overflowing totals fall back to source")
    func pieInvalidTotals() throws {
        let invalid = "pie showData\nA: inf\nB: NaN\nC: -2\nD: 0\nE: -inf\nF: 1e999"
        #expect(MermaidDiagram.parse(invalid) == nil)
        let valid = try #require(MermaidDiagram.parse(invalid + "\nGood: 2.5"))
        let scene = valid.layout()
        expectFinite(scene)
        #expect(scene.labels.map(\.text) == ["100%", "Good  2.5 (100%)"])
        let huge = Double.greatestFiniteMagnitude
        #expect(MermaidDiagram.parse("pie showData\nA: \(huge)\nB: \(huge)") == nil)
        let pair = try #require(MermaidDiagram.parse("pie\nA: \(huge / 2)\nB: \(huge / 2)"))
        expectFinite(pair.layout())
        #expect(pair.layout().labels.map(\.text) == ["50%", "A (50%)", "50%", "B (50%)"])
    }

    @Test("A user node with the former placeholder name retains its own rank")
    func flowchartDummyCollision() throws {
        let source = "flowchart TD\nA --> B\nB --> C\nA --> C\n__dummy_1[Other]"
        let diagram = try #require(MermaidDiagram.parse(source))
        let scene = diagram.layout()
        expectFinite(scene)
        #expect(scene.shapes.map(\.id) == ["A", "B", "C", "__dummy_1"])
        #expect(scene.shapes.last?.label == "Other")
        #expect(scene.shapes.last?.rect.midY == scene.shapes.first?.rect.midY)
        #expect(scene.paths.map { $0.points.count } == [2, 2, 3])
    }

    @Test("Reserved-looking IDs preserve all routes, loops and subgraph bounds")
    func layeredNamespaces() throws {
        let source = """
        flowchart TD
        subgraph __dummy_1[Group]
        A --> B --> C --> D
        A --> D
        D --> A
        A --> __dummy_1[One] --> __dummy_2[Two] --> __dummy_3[Three]
        __dummy_2 --> __dummy_2
        end
        """
        let diagram = try #require(MermaidDiagram.parse(source))
        let scene = diagram.layout()
        let renamed = try #require(MermaidDiagram.parse(source.replacingOccurrences(of: "__dummy_", with: "User")))
        let reference = renamed.layout()
        expectFinite(scene)
        #expect(scene.shapes.map(\.id) == ["A", "B", "C", "D", "__dummy_1", "__dummy_2", "__dummy_3"])
        #expect(scene.shapes.map(\.rect) == reference.shapes.map(\.rect))
        #expect(scene.shapes.map(\.label) == reference.shapes.map(\.label))
        #expect(scene.paths.count == 9)
        #expect(scene.paths == reference.paths)
        #expect(scene.clusters.count == 1)
        #expect(scene.clusters.map(\.rect) == reference.clusters.map(\.rect))
        for (index, shape) in scene.shapes.enumerated() {
            #expect(!scene.shapes.dropFirst(index + 1).contains { shape.rect.intersects($0.rect) })
        }
    }

    @Test("Explicit state names stay distinct even if declared after pseudostates")
    func stateNamespace() throws {
        let source = "stateDiagram-v2\n[*] --> Ready\nReady --> [*]\n__start_1 --> __end_1"
        let diagram = try #require(MermaidDiagram.parse(source))
        let scene = diagram.layout()
        expectFinite(scene)
        #expect(Set(scene.shapes.map(\.id)).count == 5)
        #expect(scene.shapes.filter { $0.kind == .rounded }.map(\.id) == ["Ready", "__start_1", "__end_1"])
        #expect(scene.paths.count == 3)
    }

    private static let fixed = MermaidTextMeasurer { _, _, _ in CGSize(width: 10, height: 10) }

    @Test("Multiple sources, an isolated node and a back edge retain baseline order and geometry")
    func layeredBaseline() throws {
        let source = "flowchart TD\nA --> B\nB --> C\nD --> C\nC --> A\nA --> C\nE"
        let diagram = try #require(MermaidDiagram.parse(source))
        let scene = diagram.layout(measurer: Self.fixed)
        expectFinite(scene)
        #expect(scene.shapes.map(\.id) == ["A", "B", "C", "D", "E"])
        #expect(scene.shapes.map(\.rect) == [(62, 24), (24, 110), (108, 196), (210, 110), (172, 24)].map {
            CGRect(x: $0.0, y: $0.1, width: 76, height: 38)
        })
        #expect(scene.canvasSize == CGSize(width: 310, height: 258))
        #expect(scene.paths.map { $0.points.count } == [2, 2, 2, 3, 3])
        #expect(scene == diagram.layout(measurer: Self.fixed))
    }

    @Test("A deep chain has one ordered node per layer and two points per edge")
    func deepChain() throws {
        let count = 4096
        let ids = (0..<count).map { "N\($0)" }
        let lines = zip(ids, ids.dropFirst()).map { "\($0) --> \($1)" }
        let diagram = try #require(MermaidDiagram.parse("flowchart TD\n" + lines.joined(separator: "\n")))
        let scene = diagram.layout(measurer: Self.fixed)
        expectFinite(scene)
        #expect(scene.shapes.map(\.id) == ids)
        #expect(scene.shapes.enumerated().allSatisfy { index, shape in
            shape.rect == CGRect(x: 24, y: 24 + index * 86, width: 76, height: 38)
        })
        #expect(scene.paths.count == count - 1)
        #expect(scene.paths.allSatisfy { $0.points.count == 2 })
    }

    @MainActor
    @Test("The scene cache reuses parsing and measurement, invalidating on source, style or metrics")
    func sceneCacheKeys() throws {
        var parses = 0
        let cache = MermaidSceneCache<String> { source in
            parses += 1
            return MermaidDiagram.parse(source)
        }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let metric = MermaidTextMeasurer { _, _, _ in
            calls.withLock { $0 += 1 }
            return CGSize(width: 100, height: 20)
        }
        let source = "graph TD\nA"
        let first = try #require(cache.scene(for: source, style: "light", measurer: metric))
        #expect(cache.scene(for: source, style: "light", measurer: metric) == first)
        #expect(calls.withLock { $0 } == 1)
        #expect(cache.scene(for: source, style: "dark", measurer: metric) == first)
        #expect(calls.withLock { $0 } == 2)
        #expect(cache.scene(for: source, style: "dark", measurer: Self.fixed) != first)
        #expect(parses == 1)
        #expect(cache.scene(for: source + "B", style: "dark", measurer: metric) != first)
        #expect(parses == 2)
        #expect(calls.withLock { $0 } == 3)
    }

    @MainActor
    @Test("The cache evicts cold sources, remembers parse failures and bypasses oversized sources")
    func sceneCacheLimits() {
        var parses = 0
        let cache = MermaidSceneCache<Int>(capacity: 2) { source in
            parses += 1
            return MermaidDiagram.parse(source)
        }
        for source in ["graph TD\nA", "graph TD\nB", "graph TD\nA", "bad", "bad", "graph TD\nA"] {
            _ = cache.scene(for: source, style: 1, measurer: Self.fixed)
        }
        #expect(parses == 3)
        _ = cache.scene(for: "graph TD\nB", style: 1, measurer: Self.fixed)
        #expect(parses == 4)
        let oversized = String(repeating: " ", count: 65537)
        for _ in 0..<2 { _ = cache.scene(for: oversized, style: 1) }
        #expect(parses == 6)
    }
}
