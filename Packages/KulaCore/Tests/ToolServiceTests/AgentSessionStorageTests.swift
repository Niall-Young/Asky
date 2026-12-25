import CoreGraphics
import Foundation
import Testing
import Contracts
@testable import ToolService

@Suite struct AgentSessionStorageTests {
    @Test func checkpointsAppendOnlyNewBytesRecoverTornTailAndCompact() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)
        var messages: [JSONValue] = [["role": "user", "content": .string(String(repeating: "x", count: 65536))]]
        let path = try await storage.save(sessionID: "turn", messages: messages)
        let url = URL(filePath: path)
        let snapshot = try Data(contentsOf: url)
        for index in 0..<24 {
            messages.append(["role": "assistant", "content": .string("result\n\(index)")])
            try await storage.save(sessionID: "turn", messages: messages, checkpoint: true)
        }
        let bytes = try Data(contentsOf: url)
        #expect(bytes.starts(with: snapshot))
        #expect(bytes.count < snapshot.count + 2048)
        let stats = await storage.statistics()
        #expect(stats.sessionBytesWritten == bytes.count)
        #expect(stats.encodedMessages == messages.count)
        let reopened = AgentSessionStorage(root: root)
        #expect(try await reopened.load(sessionID: "turn", legacyPath: nil) == messages)
        try (bytes + Data("[{\"role\":".utf8)).write(to: url)
        #expect(try await reopened.load(sessionID: "turn", legacyPath: nil) == messages)
        try await storage.save(sessionID: "turn", messages: messages)
        let canonical: JSONValue = ["version": 1, "sessionID": "turn", "messages": .array(messages)]
        #expect(try Data(contentsOf: url) == canonical.canonicalData())
        try (bytes + Data("broken\n".utf8)).write(to: url)
        await #expect(throws: Error.self) { try await reopened.load(sessionID: "turn", legacyPath: nil) }
    }

    @Test func loadsPrettyPrintedVersionOneAndCheckpointsAfterReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "native-sessions")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "old.json")
        let messages: [JSONValue] = [["role": "user", "content": "legacy"]]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let old: JSONValue = ["version": 1, "sessionID": "old", "messages": .array(messages)]
        try encoder.encode(old).write(to: file)
        let storage = AgentSessionStorage(root: root)
        #expect(try await storage.load(sessionID: "old", legacyPath: nil) == messages)
        try await storage.save(sessionID: "old", messages: messages)
        try Data(repeating: 32, count: old.canonicalData().count).write(to: file, options: .atomic)
        let next = messages + [["role": "assistant", "content": "new"]]
        try await storage.save(sessionID: "old", messages: next, checkpoint: true)
        #expect(try await storage.load(sessionID: "old", legacyPath: nil) == next)
    }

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

    @Test func pdfAttachmentExtractsTextLayerAndDetectsGarbledOrScannedPDFs() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // 1. Normal text PDF generated with DocumentFileGenerator is extracted natively via PDFKit.
        let markdown = """
        # 项目周报

        本周完成了本地网页抓取与原生 PDF 附件解析功能，重点验证了中文文本层提取与扫描件自动降级逻辑，确保离线环境下无需依赖外部服务即可稳定工作。
        """
        let generated = try DocumentFileGenerator.generate(content: markdown, fileExtension: "pdf", title: "项目周报")
        let pdfURL = root.appending(path: "report.pdf")
        try generated.data.write(to: pdfURL)

        let storage = AgentSessionStorage(root: root)
        let content = try await storage.input(AgentRequest(sessionID: "s-pdf", text: "总结附件", attachments: [
            AttachmentRef(kind: .file, path: pdfURL.path, mimeType: "application/pdf", byteSize: generated.data.count, temporary: false)
        ]))
        let rendered = try #require(content.stringValue)
        #expect(rendered.contains("type=\"pdf\""))
        #expect(rendered.contains("项目周报"))
        #expect(rendered.contains("扫描件自动降级"))

        // 2. A PDF disguised as `.bin` is still detected via magic bytes and extracted.
        let disguisedURL = root.appending(path: "payload.bin")
        try generated.data.write(to: disguisedURL)
        let disguisedContent = try await storage.input(AgentRequest(sessionID: "s-pdf2", text: "读取", attachments: [
            AttachmentRef(kind: .file, path: disguisedURL.path, mimeType: "application/octet-stream", byteSize: generated.data.count, temporary: false)
        ]))
        #expect(disguisedContent.stringValue?.contains("项目周报") == true)

        // 3. CJK garbled text gate cleanly separates normal Chinese from missing-ToUnicode gibberish.
        let normalChinese = "这是一段正常的中文技术文档内容，说明系统在本地运行时的内存管理与并发安全设计原则。"
        let garbledCJK = "鰔錏㒟灓齾爩麤靐龘飝鸜齺麷鼺鿀鿁鿂鿃鿄鿅鿆鿇鿈鿉鿊鿋鿌鿍鿎鿏鿐鿑鿒鿓"
        let englishText = "A normal English PDF paragraph without any Chinese characters should never be flagged."
        #expect(!PDFAttachmentExtractor.looksGarbledCJK(normalChinese))
        #expect(PDFAttachmentExtractor.looksGarbledCJK(garbledCJK))
        #expect(!PDFAttachmentExtractor.looksGarbledCJK(englishText))

        // 4. Scanned PDF (no text layer) triggers rasterization + OCR fallback cleanly.
        let scannedURL = root.appending(path: "scanned.pdf")
        try writeBlankGraphicPDF(to: scannedURL)
        let scannedResult = await PDFAttachmentExtractor.extract(from: scannedURL) { paths in
            #expect(paths.count == 1)
            #expect(FileManager.default.fileExists(atPath: paths[0]))
            return [paths[0]: "发票抬头：测试科技有限公司\n金额：¥1,280.00"]
        }
        #expect(scannedResult.pageCount == 1)
        #expect(scannedResult.method == .ocr(scannedPages: 1, reason: .scannedOrThin))
        #expect(scannedResult.text.contains("测试科技有限公司"))

        // 5. PDF with garbled CJK text layer discards the gibberish and uses OCR output instead.
        let garbledPDFData = try DocumentFileGenerator.generate(content: garbledCJK, fileExtension: "pdf").data
        let garbledURL = root.appending(path: "garbled.pdf")
        try garbledPDFData.write(to: garbledURL)
        let garbledResult = await PDFAttachmentExtractor.extract(from: garbledURL) { paths in
            [paths[0]: "通过 OCR 恢复的清晰正文内容"]
        }
        #expect(garbledResult.method == .ocr(scannedPages: 1, reason: .garbledTextLayer))
        #expect(garbledResult.text == "通过 OCR 恢复的清晰正文内容")
        #expect(!garbledResult.text.contains("鰔錏"))
    }

    @Test func deferredCompactionCutsTurnEndWriteAmplificationAndCompactsAtThreshold() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "asky-session-defer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = AgentSessionStorage(root: root)

        var messages: [JSONValue] = [
            ["role": "user", "content": .string(String(repeating: "context-", count: 8192))]
        ]
        let path = try await storage.save(sessionID: "long-session", messages: messages)
        let url = URL(filePath: path)
        let initialSnapshotBytes = try Data(contentsOf: url).count
        #expect(initialSnapshotBytes > 64_000)

        // 20 turn-end saves (checkpoint: false) stay incremental because frame count < 32 and appended bytes < 30%.
        for turn in 0..<20 {
            messages.append(["role": "assistant", "content": .string("turn reply \(turn)")])
            try await storage.save(sessionID: "long-session", messages: messages)
        }
        let statsAfter20 = await storage.statistics()
        // Without deferred compaction, 20 full rewrites would write > 20 * initialSnapshotBytes (> 1.3 MB).
        #expect(statsAfter20.sessionBytesWritten < initialSnapshotBytes + 8_192)
        let rawBeforeCompaction = try Data(contentsOf: url)
        #expect(rawBeforeCompaction.contains(10)) // Snapshot + incremental JSONL frames.

        let reader = AgentSessionStorage(root: root)
        #expect(try await reader.load(sessionID: "long-session", legacyPath: nil) == messages)

        // Reaching frame 32 triggers full canonical v1 compaction automatically.
        for turn in 20..<32 {
            messages.append(["role": "assistant", "content": .string("turn reply \(turn)")])
            try await storage.save(sessionID: "long-session", messages: messages)
        }
        let compactedDisk = try Data(contentsOf: url)
        let expectedCanonical = JSONValue.object([
            "version": 1,
            "sessionID": "long-session",
            "messages": .array(messages)
        ]).canonicalData()
        #expect(compactedDisk == expectedCanonical)
        #expect(try await reader.load(sessionID: "long-session", legacyPath: nil) == messages)
    }

    private func writeBlankGraphicPDF(to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw URLError(.cannotCreateFile)
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 20, y: 20, width: 260, height: 160))
        ctx.endPDFPage()
        ctx.closePDF()
    }
}
