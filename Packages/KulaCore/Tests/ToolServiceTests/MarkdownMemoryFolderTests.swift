import Foundation
import Testing
@testable import ToolService

@Suite struct MarkdownMemoryFolderTests {
    @Test(arguments: ["", "description: body only\n---\n# Topic\n"])
    func emptyFrontmatterReadsAndRefreshesWithoutConsumingBody(body: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MarkdownMemoryFolder(root: root)
        let file = "empty.md"
        try folder.replaceFile(file, content: "---\n---\n" + body)
        #expect(folder.topicMetadata(file) == .init(file: file))

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let stamp = formatter.string(from: date)
        try folder.add("First entry", file: file, keywords: ["Swift"], now: date)
        #expect(folder.read(file).hasSuffix("updated_at: \(stamp)\n---\n" + body + "- Fact: First entry\n"))
        let metadata = folder.topicMetadata(file)
        #expect(metadata.updatedAt == stamp)
        #expect(metadata.keywords.first == "Swift" && metadata.keywords.contains("代码"))
        try folder.add("Second entry", file: file, keywords: ["swift", "UI"], now: date)
        #expect(folder.topicMetadata(file).keywords.contains("UI") && !folder.topicMetadata(file).keywords.contains("swift"))
        #expect(folder.read(file).components(separatedBy: "updated_at:").count == 2)
    }

    @Test func relevantTopicsCachesEightyTopicsWithSingleReadAndZeroWarmIO() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("asky-mem-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = MarkdownMemoryFolder(root: root)

        var indexLines = ["# Asky Memory", "", "## Topic Files"]
        for i in 0..<80 {
            let name = String(format: "topic-%02d.md", i)
            let keyword = i == 42 ? "quantum, photonics" : "general-\(i)"
            let body = """
            ---
            type: project
            description: Topic summary \(i)
            keywords: \(keyword)
            ---
            # Topic \(i)
            - Detailed notes for project \(i) \(i == 42 ? "covering quantum photonics architecture" : "")
            """
            try body.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
            indexLines.append("- [\(name)](\(name)) — Topic summary \(i)")
        }
        try indexLines.joined(separator: "\n").write(to: folder.indexURL, atomically: true, encoding: .utf8)

        let cold = folder.relevantTopics(for: "quantum photonics", limit: 2)
        #expect(cold.map(\.file) == ["topic-42.md"])
        let readsAfterCold = folder.cachedTopicDiskReadCount
        // At most 1 read per topic (80) + 1 read of MEMORY.md (never 2-3x redundant reads).
        #expect(readsAfterCold <= 81)

        let warmStart = ContinuousClock.now
        let warm = folder.relevantTopics(for: "quantum photonics", limit: 2)
        let warmElapsed = warmStart.duration(to: .now)
        #expect(warm.map(\.file) == ["topic-42.md"])
        #expect(folder.cachedTopicDiskReadCount == readsAfterCold)
        #expect(warmElapsed < .milliseconds(50))

        // Modifying one file invalidates only that file (+1 disk read) and reflects immediately.
        let updated = """
        ---
        type: project
        description: Updated topic 7
        keywords: nebula, pulsar
        ---
        # Topic 7
        - Brand new nebula pulsar observations
        """
        try updated.write(to: root.appendingPathComponent("topic-07.md"), atomically: true, encoding: .utf8)
        let afterEdit = folder.relevantTopics(for: "nebula pulsar", limit: 2)
        #expect(afterEdit.map(\.file) == ["topic-07.md"])
        #expect(folder.cachedTopicDiskReadCount == readsAfterCold + 1)
    }
}
