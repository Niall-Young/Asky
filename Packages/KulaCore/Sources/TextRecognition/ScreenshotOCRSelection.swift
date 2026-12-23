import CoreGraphics

/// Group once per recognition result. Indices always refer to the original observations.
public struct ScreenshotOCRSelection: Sendable {
    public let blocks: [OCRHelperProtocol.TextBlock]
    let lines: [[Int]]

    public init(_ blocks: [OCRHelperProtocol.TextBlock]) {
        self.blocks = blocks
        // A pairwise "near enough" comparison isn't transitive. Anchor each band
        // to its highest midpoint before ordering the band from left to right.
        var rows: [[Int]] = []
        for index in blocks.indices.sorted(by: { blocks[$0].topLeftRect.midY < blocks[$1].topLeftRect.midY }) {
            let box = blocks[index].topLeftRect
            if let first = rows.last?.first,
               abs(box.midY - blocks[first].topLeftRect.midY) <= min(box.height, blocks[first].height) * 0.5 {
                rows[rows.count - 1].append(index)
            } else {
                rows.append([index])
            }
        }
        lines = rows.map { row in row.sorted { blocks[$0].x < blocks[$1].x } }
    }

    public func indices(intersecting marquee: CGRect) -> [Int] {
        let area = marquee.standardized
        return lines.joined().filter { !blocks[$0].topLeftRect.intersection(area).isEmpty }
    }

    public func text(indices: Set<Int>? = nil) -> String {
        lines.compactMap { line in
            let words = line.compactMap { index in
                indices?.contains(index) == false ? nil : blocks[index].text
            }
            return words.isEmpty ? nil : words.joined(separator: " ")
        }.joined(separator: "\n")
    }
}
