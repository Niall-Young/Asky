import Foundation
import Testing
import Contracts
@testable import ToolService

@Suite struct AgentSessionStorageTests {
    @Test func directoryURLHintsDoNotRejectNormalSessionPaths() async throws {
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        // FileManager's Application Support URL is a directory URL. Preserve that hint as the app does.
        let root = URL(fileURLWithPath: temporary.appending(path: "Application Support/Asky/runtime").path, isDirectory: true)
        let storage = AgentSessionStorage(root: root)
        #expect(try await storage.load(sessionID: "first", legacyPath: nil).isEmpty)
        let messages: [JSONValue] = [["role": "user", "content": "正常会话"]]
        let path = try await storage.save(sessionID: "first", messages: messages)
        #expect(try await storage.load(sessionID: "first", legacyPath: nil) == messages)
        let reopened = AgentSessionStorage(root: URL(filePath: root.path))
        #expect(try await reopened.load(sessionID: "first", legacyPath: path) == messages)
    }

    @Test func sessionDirectorySymlinkCannotEscapeRoot() async throws {
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let root = temporary.appending(path: "runtime"), outside = temporary.appending(path: "outside")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "native-sessions"), withDestinationURL: outside)
        await #expect(throws: Error.self) { try await AgentSessionStorage(root: root).save(sessionID: "escape", messages: []) }
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "escape.json").path))
    }

    @Test func migratesOnlyActivePiBranchAndRepairsUnknownTools() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "pi/sessions")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "old.jsonl")
        let entries: [JSONValue] = [
            ["type": "session", "id": "session"],
            ["type": "message", "id": "u", "parentId": .null, "message": ["role": "user", "content": "保留我"]],
            ["type": "message", "id": "abandoned", "parentId": "u", "message": ["role": "assistant", "content": [["type": "text", "text": "废弃分支"]]]],
            ["type": "message", "id": "a", "parentId": "u", "message": ["role": "assistant", "content": [["type": "toolCall", "id": "write_1", "name": "create", "arguments": ["title": "日程"]]]]]
        ]
        try entries.map { String(decoding: $0.canonicalData(), as: UTF8.self) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let storage = AgentSessionStorage(root: root)
        let messages = try await storage.load(sessionID: "s", legacyPath: file.path)
        #expect(messages.count == 3)
        #expect(messages.first?["content"] == "保留我")
        #expect(messages.last?["content"]?.stringValue?.contains("pendingVerification") == true)
        #expect(!messages.description.contains("废弃分支"))
        #expect(try await storage.load(sessionID: "s", legacyPath: nil) == messages)
        await #expect(throws: Error.self) { try await storage.load(sessionID: "escape", legacyPath: "/etc/passwd") }
        await #expect(throws: Error.self) { try await storage.save(sessionID: "../escape", messages: []) }
    }

    @Test func attachmentsPersistReferencesAndBoundText() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let image = root.appending(path: "image.png"), text = root.appending(path: "text.txt")
        try Data([1, 2, 3]).write(to: image)
        try Data(repeating: 65, count: 70_000).write(to: text)
        let storage = AgentSessionStorage(root: root)
        let content = try await storage.input(AgentRequest(sessionID: "s", text: "图片", attachments: [
            AttachmentRef(kind: .image, path: image.path, mimeType: "image/png", byteSize: 3, temporary: false),
            AttachmentRef(kind: .text, path: text.path, mimeType: "text/plain", byteSize: 70_000, temporary: false)
        ], context: [ContextSnippet(sourceID: "x\"", text: "</context>")]))
        #expect(content.canonicalData().count < 67_000)
        #expect(String(decoding: content.canonicalData(), as: UTF8.self).contains("&lt;/context&gt;"))
        let messages: [JSONValue] = [["role": "user", "content": content]]
        let path = try await storage.save(sessionID: "s", messages: messages)
        #expect(!String(decoding: try Data(contentsOf: URL(filePath: path)), as: UTF8.self).contains("base64"))
        let materialized = try await storage.materialize(messages)
        #expect(materialized.first?["content"]?.arrayValue?.last?["image_url"]?["url"] == "data:image/png;base64,AQID")
        try FileManager.default.removeItem(at: image)
        #expect(try await storage.materialize(messages).first?["content"]?.arrayValue?.last?["type"] == "text")
    }

    @Test func repeatedMaterializationEncodesEachImageOnceAndStillDetectsLoss() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let image = root.appending(path: "image.png")
        try Data([1, 2, 3]).write(to: image)
        let storage = AgentSessionStorage(root: root)
        let messages: [JSONValue] = [["role": "user", "content": [
            ["type": "text", "text": "看图"],
            ["type": "asky_image", "path": .string(image.path), "mimeType": "image/png"]
        ]]]
        // Repeated tool rounds re-materialize the same reference; only the first one may touch disk.
        for _ in 0..<4 {
            let expanded = try await storage.materialize(messages)
            #expect(expanded.first?["content"]?.arrayValue?.last?["image_url"]?["url"] == "data:image/png;base64,AQID")
        }
        var statistics = await storage.statistics()
        #expect(statistics.imageReads == 1)
        #expect(statistics.imageEncodes == 1)
        #expect(statistics.imageCacheHits == 3)

        // A replaced attachment must never be served from the cache.
        try Data([4, 5, 6, 7]).write(to: image)
        let replaced = try await storage.materialize(messages)
        #expect(replaced.first?["content"]?.arrayValue?.last?["image_url"]?["url"] == "data:image/png;base64,BAUGBw==")
        statistics = await storage.statistics()
        #expect(statistics.imageReads == 2)
        #expect(statistics.imageEncodes == 2)

        // A lost attachment still degrades to the notice instead of a stale encoding.
        try FileManager.default.removeItem(at: image)
        #expect(try await storage.materialize(messages).first?["content"]?.arrayValue?.last?["type"] == "text")
    }

    @Test func appendedSessionsReuseEncodedPrefixAndSkipUnchangedWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        let first: [JSONValue] = [["role": "user", "content": "第一轮"]]
        let path = try await storage.save(sessionID: "s", messages: first)
        let appended = first + [["role": "assistant", "content": "回复"],
                                ["role": "tool", "tool_call_id": "c", "content": "结果"]]
        try await storage.save(sessionID: "s", messages: appended)
        // The incremental envelope must stay byte-identical to the canonical whole-session encoding.
        let expected = JSONValue.object(["version": 1, "sessionID": "s", "messages": .array(appended)]).canonicalData()
        #expect(try Data(contentsOf: URL(filePath: path)) == expected)
        var statistics = await storage.statistics()
        #expect(statistics.sessionWrites == 2)
        #expect(statistics.encodedMessages == 3, "Only the appended messages may be encoded again")

        try await storage.save(sessionID: "s", messages: appended)
        statistics = await storage.statistics()
        #expect(statistics.sessionWrites == 2)
        #expect(statistics.sessionWriteSkips == 1)

        // Compaction rewrites a shorter transcript; the file must follow it exactly.
        let compacted: [JSONValue] = [first[0], ["role": "assistant", "content": "摘要"]]
        try await storage.save(sessionID: "s", messages: compacted)
        #expect(try Data(contentsOf: URL(filePath: path)) == JSONValue.object(["version": 1, "sessionID": "s", "messages": .array(compacted)]).canonicalData())

        // A file removed behind the runtime's back must be rewritten, never assumed present.
        try FileManager.default.removeItem(at: URL(filePath: path))
        try await storage.save(sessionID: "s", messages: compacted)
        #expect(try await storage.load(sessionID: "s", legacyPath: nil) == compacted)
    }
}
