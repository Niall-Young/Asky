import Foundation
import Testing
@testable import ToolService

@Suite struct MarkdownMemoryFolderTests {
    @Test func concurrentImportsKeepBothContributionsAndCollapseDifferentMigrationDates() {
        let empty = "# Asky Memory\n\n## About Me\n\n## Preferences\n\n## Topic Files\n"
        #expect(MarkdownMemoryFolder.removingLegacyCatalog(empty).isEmpty)
        let newer = "- [2026-12-02] Fact: A\n- [2026-12-02] Fact: B\n"
        let older = "- [2026-12-01] Fact: A\n- [2026-12-01] Fact: C\n"
        #expect(MarkdownMemoryFolder.joiningConcurrentEdits(newer: newer, older: older) == newer + "- [2026-12-01] Fact: C\n")
    }

    @Test func migrationIsIdempotentAndKeepsTheExactOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MarkdownMemoryFolder(root: root)
        try folder.ensureExists()
        try folder.writeSoul("Keep this")
        try "- Fact: 横滨\n## Topic Files\n- [projects.md](projects.md) — Stuff\n## Other\n- Handwritten\n"
            .write(to: folder.indexURL, atomically: true, encoding: .utf8)
        let file = root.appendingPathComponent("projects.md")
        let original = "---\nkeywords: avoid\n---\n# 项目\n- 横滨\n- 规则：必须先问\n- TODO: Aurora\n我住杭州\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        try folder.ensureExists()
        let core = folder.read()
        #expect(!core.contains("Topic Files") && !core.contains("keywords") && !core.contains("TODO"))
        #expect(core.contains("Handwritten") && core.contains("Rule: 必须先问") && core.contains("Fact: 我住杭州"))
        #expect(core.components(separatedBy: "横滨").count == 2)
        #expect(folder.readSoul() == "Keep this\n")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let enumerator = try #require(FileManager.default.enumerator(at: folder.archiveDirectoryURL, includingPropertiesForKeys: nil))
        let backup = try #require(enumerator.compactMap { $0 as? URL }.first { $0.lastPathComponent == "projects.md" })
        #expect(try Data(contentsOf: backup) == Data(original.utf8))
        #expect(folder.search("Aurora").first?.file.hasPrefix("journal/") == true)
        try folder.ensureExists()
        #expect(folder.read() == core)
        try folder.remove("横滨")
        try original.write(to: file, atomically: true, encoding: .utf8)
        try folder.ensureExists()
        #expect(!folder.read().contains("横滨"))
    }

    @Test func failedJournalWriteLeavesOriginalAvailableForRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MarkdownMemoryFolder(root: root)
        try folder.ensureExists()
        let source = root.appendingPathComponent("work.md")
        try "- TODO: finish\n- Fact: 永久保留".write(to: source, atomically: true, encoding: .utf8)
        try Data().write(to: root.appendingPathComponent("journal"))
        #expect(throws: (any Error).self) { try folder.ensureExists() }
        #expect(FileManager.default.fileExists(atPath: source.path))
        try FileManager.default.removeItem(at: root.appendingPathComponent("journal"))
        try folder.ensureExists()
        #expect(folder.read().contains("永久保留"))
    }

    @Test func customInstructionsAreOneSectionAndManualWritesCheckTheSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = MarkdownMemoryFolder(root: root)
        try folder.ensureSoulExists(customInstructions: "旧称呼")
        let before = folder.readSoul()
        _ = try folder.applyLiveSoulMutation(action: "append", section: "Custom Instructions", content: "叫我林")
        #expect(MarkdownMemoryFolder.customInstructions(in: folder.readSoul()) == "旧称呼\n- 叫我林")
        #expect(throws: MarkdownMemoryFolder.EditError.ambiguous) { try folder.writeSoul("stale", ifMatching: before) }
        try folder.syncSoulFromSettings(style: "friendly", customInstructions: "新称呼")
        #expect(MarkdownMemoryFolder.customInstructions(in: folder.readSoul()) == "新称呼")
        try folder.saveEditedMemory("我喜欢茶", ifMatching: "")
        #expect(folder.read().contains("Prefers: 我喜欢茶"))
        #expect(throws: MarkdownMemoryFolder.EditError.ambiguous) { try folder.saveEditedMemory("", ifMatching: "") }
    }
}
