import Foundation
import Testing
@testable import ToolService

@Suite("WindowAccessibilitySnapshot")
struct WindowAccessibilitySnapshotTests {
    private final class MockTreeReader: WindowAccessibilitySnapshot.TreeReader, @unchecked Sendable {
        let windowTitle: String
        let focusedSelectedText: String?
        let rootID: Int
        let nodes: [Int: WindowAccessibilitySnapshot.RawNode]
        let perNodeDelaySeconds: TimeInterval

        init(
            windowTitle: String,
            focusedSelectedText: String? = nil,
            rootID: Int = 1,
            nodes: [Int: WindowAccessibilitySnapshot.RawNode],
            perNodeDelaySeconds: TimeInterval = 0
        ) {
            self.windowTitle = windowTitle
            self.focusedSelectedText = focusedSelectedText
            self.rootID = rootID
            self.nodes = nodes
            self.perNodeDelaySeconds = perNodeDelaySeconds
        }

        func readRoot() -> (windowTitle: String, focusedSelectedText: String?, rootID: Int)? {
            if perNodeDelaySeconds > 0 {
                Thread.sleep(forTimeInterval: perNodeDelaySeconds)
            }
            return (windowTitle, focusedSelectedText, rootID)
        }

        func readNode(id: Int, maxChildren: Int) -> WindowAccessibilitySnapshot.RawNode? {
            if perNodeDelaySeconds > 0 {
                Thread.sleep(forTimeInterval: perNodeDelaySeconds)
            }
            guard let node = nodes[id] else { return nil }
            return WindowAccessibilitySnapshot.RawNode(
                role: node.role,
                subrole: node.subrole,
                title: node.title,
                descriptionText: node.descriptionText,
                value: node.value,
                selectedText: node.selectedText,
                childIDs: Array(node.childIDs.prefix(maxChildren))
            )
        }
    }

    @Test("Extracts concise role·title·value Markdown outline, selectedText, and redacts SecureTextField")
    func extractsSemanticOutlineAndRedactsPasswords() async {
        let reader = MockTreeReader(
            windowTitle: "Asky — Design Review",
            focusedSelectedText: "Brandes-Köpf layout",
            nodes: [
                1: .init(role: "AXWindow", subrole: "AXStandardWindow", title: nil, descriptionText: nil, value: nil, selectedText: nil, childIDs: [2, 3, 4]),
                2: .init(role: "AXGroup", subrole: nil, title: nil, descriptionText: nil, value: nil, selectedText: nil, childIDs: [5]),
                3: .init(role: "AXSecureTextField", subrole: "AXSecureTextField", title: "API Token", descriptionText: nil, value: "sk-secret-value-1234", selectedText: nil, childIDs: []),
                4: .init(role: "AXButton", subrole: nil, title: "Deploy", descriptionText: nil, value: nil, selectedText: nil, childIDs: []),
                5: .init(role: "AXStaticText", subrole: nil, title: "Status", descriptionText: nil, value: "Ready", selectedText: nil, childIDs: []),
            ]
        )

        let snapshot = await WindowAccessibilitySnapshot.capture(
            pid: 4242,
            bundleIdentifier: "com.example.Editor",
            localizedName: "Editor",
            reader: reader
        )

        #expect(snapshot != nil)
        #expect(snapshot?.bundleIdentifier == "com.example.Editor")
        #expect(snapshot?.localizedName == "Editor")
        #expect(snapshot?.windowTitle == "Asky — Design Review")
        #expect(snapshot?.selectedText == "Brandes-Köpf layout")
        #expect(snapshot?.isTruncated == false)
        #expect(snapshot?.visitedNodeCount == 5)

        let outline = snapshot?.semanticOutlineMarkdown ?? ""
        #expect(outline.contains("- StaticText · Status · Ready"))
        #expect(outline.contains("- SecureTextField · API Token · [redacted]"))
        #expect(!outline.contains("sk-secret-value-1234"))
        #expect(outline.contains("- Button · Deploy"))
    }

    @Test("Enforces 1500-node upper bound on huge Accessibility trees")
    func enforces1500NodeCap() async {
        // Build a wide+deep tree with 2,500 nodes.
        var nodes: [Int: WindowAccessibilitySnapshot.RawNode] = [:]
        var nextID = 2
        var rootChildren: [Int] = []
        for branch in 0..<50 {
            let branchID = nextID
            nextID += 1
            rootChildren.append(branchID)
            var leaves: [Int] = []
            for leaf in 0..<49 {
                let leafID = nextID
                nextID += 1
                leaves.append(leafID)
                nodes[leafID] = .init(
                    role: "AXStaticText",
                    subrole: nil,
                    title: "B\(branch)-L\(leaf)",
                    descriptionText: nil,
                    value: nil,
                    selectedText: nil,
                    childIDs: []
                )
            }
            nodes[branchID] = .init(
                role: "AXGroup",
                subrole: nil,
                title: nil,
                descriptionText: nil,
                value: nil,
                selectedText: nil,
                childIDs: leaves
            )
        }
        nodes[1] = .init(
            role: "AXWindow",
            subrole: nil,
            title: "Massive Window",
            descriptionText: nil,
            value: nil,
            selectedText: nil,
            childIDs: rootChildren
        )

        let limits = WindowAccessibilitySnapshot.Limits(
            maxVisitedNodes: 1500,
            hardTimeoutSeconds: 2.0,
            maxOutlineCharacters: 500_000
        )
        let snapshot = await WindowAccessibilitySnapshot.capture(
            pid: 9999,
            bundleIdentifier: "com.example.Massive",
            localizedName: "Massive",
            limits: limits,
            reader: MockTreeReader(windowTitle: "Massive Window", nodes: nodes)
        )

        #expect(snapshot != nil)
        #expect(snapshot?.visitedNodeCount == 1500)
        #expect(snapshot?.isTruncated == true)
    }

    @Test("Enforces 4000-character Markdown semantic outline budget")
    func enforces4000CharacterOutlineBudget() async {
        var nodes: [Int: WindowAccessibilitySnapshot.RawNode] = [:]
        var children: [Int] = []
        for idx in 2...200 {
            children.append(idx)
            nodes[idx] = .init(
                role: "AXStaticText",
                subrole: nil,
                title: "Item \(idx)",
                descriptionText: nil,
                value: String(repeating: "语义节点内容", count: 15),
                selectedText: nil,
                childIDs: []
            )
        }
        nodes[1] = .init(
            role: "AXWindow",
            subrole: nil,
            title: "Verbose Window",
            descriptionText: nil,
            value: nil,
            selectedText: nil,
            childIDs: children
        )

        let snapshot = await WindowAccessibilitySnapshot.capture(
            pid: 7777,
            bundleIdentifier: "com.example.Verbose",
            localizedName: "Verbose",
            limits: .standard,
            reader: MockTreeReader(windowTitle: "Verbose Window", nodes: nodes)
        )

        #expect(snapshot != nil)
        #expect((snapshot?.semanticOutlineMarkdown.count ?? 0) <= WindowAccessibilitySnapshot.defaultMaxOutlineCharacters)
        #expect(snapshot?.isTruncated == true)
    }

    @Test("Hard watchdog timeout returns promptly when AX IPC stalls")
    func hardWatchdogInterruptsStalledIPC() async {
        let reader = MockTreeReader(
            windowTitle: "Wedged App",
            nodes: [
                1: .init(role: "AXWindow", subrole: nil, title: "Wedged", descriptionText: nil, value: nil, selectedText: nil, childIDs: []),
            ],
            perNodeDelaySeconds: 2.0
        )

        let limits = WindowAccessibilitySnapshot.Limits(hardTimeoutSeconds: 0.15)
        let start = ContinuousClock.now
        let snapshot = await WindowAccessibilitySnapshot.capture(
            pid: 5555,
            bundleIdentifier: "com.example.Wedged",
            localizedName: "Wedged",
            limits: limits,
            reader: reader
        )
        let elapsed = ContinuousClock.now - start

        #expect(snapshot == nil)
        #expect(elapsed < .seconds(1))
    }

    @Test("Fallback selectedText discovered in subtree when focused element has none")
    func discoversSelectedTextInSubtree() async {
        let reader = MockTreeReader(
            windowTitle: "Browser",
            focusedSelectedText: nil,
            nodes: [
                1: .init(role: "AXWindow", subrole: nil, title: nil, descriptionText: nil, value: nil, selectedText: nil, childIDs: [2]),
                2: .init(role: "AXWebArea", subrole: nil, title: "Docs", descriptionText: nil, value: nil, selectedText: "Highlighted paragraph", childIDs: []),
            ]
        )

        let snapshot = await WindowAccessibilitySnapshot.capture(
            pid: 1234,
            bundleIdentifier: "com.google.Chrome",
            localizedName: "Google Chrome",
            reader: reader
        )

        #expect(snapshot?.selectedText == "Highlighted paragraph")
    }
}
