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
        #expect(folder.read(file) == "---\nkeywords: Swift\nupdated_at: \(stamp)\n---\n" + body + "- First entry\n")
        let metadata = folder.topicMetadata(file)
        #expect(metadata.updatedAt == stamp)
        #expect(metadata.keywords == ["Swift"])
        try folder.add("Second entry", file: file, keywords: ["swift", "UI"], now: date)
        #expect(folder.topicMetadata(file).keywords == ["Swift", "UI"])
        #expect(folder.read(file).components(separatedBy: "updated_at:").count == 2)
    }
}
