import CoreGraphics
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
}
