import Testing
import Foundation
import Contracts
@testable import LocalStore

func tempRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("kula-\(UUID().uuidString)", isDirectory: true)
}

@Suite struct LocalStoreTests {
    @Test func migrationIsIdempotentOnDisk() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try LocalStore(root: root)
        let again = try LocalStore(root: root)
        #expect(try again.db.scalarInt("PRAGMA user_version") == Schema.migrations.count)
        #expect(FileManager.default.fileExists(atPath: again.clipboardDirectory.path))
    }

    @Test func nestedTransactionRollsBackOnlyInner() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        try s.db.transaction {
            try s.db.run("INSERT INTO settings(key, value) VALUES('a', '1')")
            _ = try? s.db.transaction {
                try s.db.run("INSERT INTO settings(key, value) VALUES('b', '2')")
                throw SQLiteError(code: 0, message: "boom")
            }
        }
        #expect(s.setting("a") == "1")
        #expect(s.setting("b") == nil)
    }

    @Test func settingsRoundTrip() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        s.setCodableSetting("k", ["x", "y"])
        #expect(s.codableSetting("k", as: [String].self) == ["x", "y"])
        s.setSetting("k", nil)
        #expect(s.setting("k") == nil)
    }

    @Test func replaceSettingsIsAtomicAndRollsBackOnFailure() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        s.setSetting("k1", "orig1")
        s.setSetting("k2", "orig2")
        let revBefore = s.settingsRevision

        struct SimulatedFailure: Error {}
        #expect(throws: SimulatedFailure.self) {
            try s.replaceSettings([
                ("k1", "new1"),
                ("k2", nil),
                ("k3", "new3"),
            ]) {
                throw SimulatedFailure()
            }
        }
        #expect(s.setting("k1") == "orig1")
        #expect(s.setting("k2") == "orig2")
        #expect(s.setting("k3") == nil)
        #expect(s.settingsRevision == revBefore)

        try s.replaceSettings([
            ("k1", "updated1"),
            ("k2", nil),
            ("k3", "added3"),
        ])
        #expect(s.setting("k1") == "updated1")
        #expect(s.setting("k2") == nil)
        #expect(s.setting("k3") == "added3")
        #expect(s.settingsRevision == revBefore &+ 1)
    }

    @Test func clipboardCleanupExpiresLegacyPinnedAndRespectsBudget() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        let c = ClipboardStore(s)
        let now = Date()
        let old = now.addingTimeInterval(-4 * 86400)
        try c.insert(ClipboardItem(kind: .text, text: "old pinned", byteSize: 10, pinned: true, contentHash: "p", createdAt: old))
        try c.insert(ClipboardItem(kind: .text, text: "old", byteSize: 10, contentHash: "o", createdAt: old))
        for i in 0..<5 {
            try c.insert(ClipboardItem(kind: .image, filePath: "/tmp/\(i).png", byteSize: 100, pinned: i == 0, contentHash: "i\(i)",
                                       createdAt: now.addingTimeInterval(Double(i))))
        }
        let paths = try c.cleanup(now: now, budget: 250)
        let left = c.recent(limit: 50)
        #expect(!left.contains { $0.contentHash == "p" })
        #expect(!left.contains { $0.contentHash == "o" })
        #expect(c.totalBytes() <= 250)
        // Oldest images go first, including legacy pinned rows.
        #expect(Set(paths) == ["/tmp/0.png", "/tmp/1.png", "/tmp/2.png"])
        #expect(left.map(\.contentHash) == ["i4", "i3"])
    }

    @Test func clipboardRetentionBoundaryRemovesAssetsAndIndexButPreservesOriginalFiles() throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: tempRoot()))
        let now = Date()
        let cutoff = now.addingTimeInterval(-3 * 86400)
        #expect(ClipboardStore.retention == 3 * 86400)
        for (hash, date) in [("expired", cutoff.addingTimeInterval(-1)), ("boundary", cutoff),
                             ("recent", cutoff.addingTimeInterval(1))] {
            try store.insert(ClipboardItem(kind: .text, text: "retention \(hash)", byteSize: 1,
                pinned: true, contentHash: hash, createdAt: date))
        }
        try store.insert(ClipboardItem(kind: .image, filePath: "/owned/original.img", thumbPath: "/owned/thumb.png",
            byteSize: 1, pinned: true, contentHash: "image", createdAt: cutoff))
        try store.insert(ClipboardItem(kind: .file, text: "retention original", filePaths: ["/original/file"],
            byteSize: 1, contentHash: "file", createdAt: cutoff))
        #expect(Set(try store.cleanup(now: now)) == ["/owned/original.img", "/owned/thumb.png"])
        #expect(store.recent(limit: 10).map(\.contentHash) == ["recent"])
        #expect(store.search("retention").map(\.contentHash) == ["recent"])
        #expect(try store.cleanup(now: now).isEmpty)
    }

    @Test(arguments: ClipboardRetention.allCases)
    func clipboardCleanupUsesSelectedRetention(retention: ClipboardRetention) throws {
        let store = ClipboardStore(try LocalStore(inMemoryWithRoot: tempRoot()), retention: retention)
        let now = Date()
        let cutoff = now.addingTimeInterval(-retention.interval)
        for (hash, date) in [("expired", cutoff), ("recent", cutoff.addingTimeInterval(1))] {
            try store.insert(ClipboardItem(kind: .text, text: hash, byteSize: 1,
                contentHash: hash, createdAt: date))
        }
        _ = try store.cleanup(now: now)
        #expect(store.recent(limit: 10).map(\.contentHash) == ["recent"])
    }

    @Test func clipboardDedupesByHashAndSearchesShortTokens() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        let c = ClipboardStore(s)
        try c.insert(ClipboardItem(kind: .text, text: "会议纪要 Asky", byteSize: 5, contentHash: "h"))
        try c.insert(ClipboardItem(kind: .text, text: "会议纪要 Asky", byteSize: 5, contentHash: "h"))
        #expect(c.recent(limit: 10).count == 1)
        #expect(c.search("会议").count == 1)      // 2 chars → LIKE fallback
        #expect(c.search("Asky").count == 1) // trigram index
        #expect(c.search("100%").isEmpty)        // LIKE metacharacters escaped
    }

    @Test func fileReferenceCleanupDoesNotReturnOriginalPaths() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        let store = ClipboardStore(s)
        let item = ClipboardItem(kind: .file, text: "Original", filePath: "/tmp/Original", byteSize: 1,
            contentHash: "file", createdAt: Date().addingTimeInterval(-32 * 86400))
        try store.insert(item)
        #expect(store.recent(limit: 1).first?.filePaths == ["/tmp/Original"])
        #expect(try store.cleanup().isEmpty)
        #expect(store.recent(limit: 1).isEmpty)
    }

    @Test func conversationPagingAndDeleteCascade() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        let cs = ConversationStore(s)
        let id = try cs.create(title: "t")
        for i in 1...130 { try cs.append(conversationID: id, role: "user", text: "message \(i)") }
        let first = cs.messages(conversationID: id, limit: 40)
        #expect(first.count == 40)
        #expect(first.first?.seq == 91 && first.last?.seq == 130)
        let older = cs.messages(conversationID: id, limit: 40, beforeSeq: first.first!.seq)
        #expect(older.last?.seq == 90)
        #expect(cs.search("message 7").count > 0)
        try cs.delete(id)
        #expect(cs.messages(conversationID: id, limit: 40).isEmpty)
        #expect(cs.search("message").isEmpty)
    }

    @Test func bidirectionalTranscriptPagingIncludesToolsAndTimestampTies() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        let store = ConversationStore(s)
        let cid = try store.create(title: "Paging")
        for index in 0..<165 {
            try store.append(conversationID: cid, role: index.isMultiple(of: 3) ? "tool" : "assistant",
                             text: "Message \(index)", id: String(format: "message-%03d", index))
        }
        // Force equal timestamps to exercise the stable ID tie-breaker in both directions.
        try s.db.run("UPDATE messages SET created_at = ?", [Date(timeIntervalSince1970: 100)])
        let expected = store.timeline(limit: 200)
        var page = store.timeline(limit: 40)
        let latest = page
        while let first = page.first {
            let older = store.timeline(limit: 40, before: first)
            if older.isEmpty { break }
            page = older
        }
        var recovered = page
        while let last = recovered.last {
            let newer = store.newerTimeline(after: last, limit: 40)
            if newer.isEmpty { break }
            recovered += newer
        }
        #expect(recovered.map(\.id) == expected.map(\.id))
        #expect(Array(recovered.suffix(40)).map(\.id) == latest.map(\.id))
        #expect(Set(recovered.map(\.id)).count == 165)
        let newer = store.newerMessages(conversationID: cid, afterSeq: 40, limit: 40)
        #expect(newer.map(\.seq) == Array(41...80))
        #expect(newer.contains { $0.role == "tool" })
    }

    @Test func oldMessagesMigrateWithoutAttachments() throws {
        let db = try Database(path: ":memory:")
        try db.execute(Schema.migrations[0])
        try db.execute("PRAGMA user_version = 1")
        try db.run("INSERT INTO conversations(id,title,created_at,updated_at) VALUES('old','old',0,0)")
        try db.run("INSERT INTO messages(id,conversation_id,seq,role,text,created_at) VALUES('message','old',1,'user','old text',0)")
        try Schema.migrate(db)
        try Schema.migrate(db)
        let row = try #require(db.query("SELECT * FROM messages WHERE id = 'message'").first)
        #expect(ConversationStore.decode(row).text == "old text")
        #expect(ConversationStore.decode(row).attachments.isEmpty)
        #expect(ConversationStore.decode(row).presentation == nil)
    }

    @Test func messageAttachmentsSurviveReopeningAndPaging() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = try LocalStore(root: root)
        let store = ConversationStore(local)
        let cid = try store.create(title: "附件")
        let refs = [AttachmentRef(kind: .image, path: "/local/picture.png", mimeType: "image/png", byteSize: 123, temporary: false),
                    AttachmentRef(kind: .file, path: "/local/AGENTS.md", mimeType: "text/plain", byteSize: 456, temporary: false)]
        let submitted = try store.append(conversationID: cid, role: "user", text: "查看附件", attachments: refs)
        try store.append(conversationID: cid, role: "assistant", text: "回复")
        let reopened = ConversationStore(try LocalStore(root: root))
        let restored = try #require(reopened.messages(conversationID: cid, limit: 1, beforeSeq: 2).first)
        #expect(restored.id == submitted.id)
        #expect(restored.text == submitted.text)
        #expect(restored.attachments == refs)
        #expect(reopened.messages(conversationID: cid, limit: 1).first?.attachments == [])
        #expect(reopened.search("查看").first?.attachments == refs)
        try reopened.delete(cid)
        #expect(reopened.messages(conversationID: cid, limit: 40).isEmpty)
    }

    @Test func formSubmissionIsAtomicAndSurvivesReopenAndReplyDeletion() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(try LocalStore(root: root))
        let cid = try store.create(title: "表单")
        let source = try store.append(conversationID: cid, role: "assistant", text: "表单原文",
                                      presentation: .init(responseID: "form-turn", workSeconds: 2))
        let values = ["choice": ["自己填写的答案\n第二行"], "multi": ["A", "B"], "date": ["2026-11-14"]]
        #expect(throws: (any Error).self) {
            try store.appendFormReply(sourceID: source.id, sourceConversationID: cid,
                                      conversationID: "missing", text: "回复", values: values)
        }
        #expect(store.message(source.id, conversationID: cid)?.presentation?.submittedFormValues == nil)
        let replyCID = try store.create(title: "回复")
        _ = try store.appendFormReply(sourceID: source.id, sourceConversationID: cid,
                                      conversationID: replyCID, text: "回复", values: values)
        let reopened = ConversationStore(try LocalStore(root: root))
        let restored = try #require(reopened.message(source.id, conversationID: cid))
        #expect(restored.text == source.text && restored.presentation?.responseID == "form-turn")
        #expect(restored.presentation?.submittedFormValues == values)
        #expect(throws: ConversationStore.FormReplyError.alreadySubmitted) {
            try reopened.appendFormReply(sourceID: source.id, sourceConversationID: cid,
                                         conversationID: replyCID, text: "重复回复", values: [:])
        }
        #expect(reopened.messages(conversationID: replyCID, limit: 40).count == 1)
        try reopened.delete(replyCID)
        #expect(reopened.message(source.id, conversationID: cid)?.presentation?.submittedFormValues == values)
        let empty = try store.append(conversationID: cid, role: "assistant", text: "可选表单")
        _ = try reopened.appendFormReply(sourceID: empty.id, sourceConversationID: cid,
                                         conversationID: cid, text: "空答案", values: [:])
        #expect(reopened.message(empty.id, conversationID: cid)?.presentation?.submittedFormValues == [:])
        try reopened.delete(cid)
        #expect(reopened.message(source.id, conversationID: cid) == nil)
    }

    @Test func quotesSurviveReopenAndLegacyPresentationDecodes() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(try LocalStore(root: root))
        let cid = try store.create(title: "引用")
        let quotes = [MessageQuote(sourceMessageID: "reply-1", text: #"\sqrt{x}"#),
                      MessageQuote(sourceMessageID: "reply-2", text: "另一段文字\n第二行"),
                      MessageQuote(sourceMessageID: "reply-3", text: "完整回答", kind: .reply)]
        let message = try store.append(conversationID: cid, role: "user", text: "解释这两段",
                                       presentation: MessagePresentation(quotes: quotes))
        let reopened = ConversationStore(try LocalStore(root: root))
        #expect(reopened.message(message.id, conversationID: cid)?.presentation?.quotes == quotes)
        let legacy = Data(#"{"needsPermissionSettings":false,"responseID":"old"}"#.utf8)
        #expect(try JSONDecoder().decode(MessagePresentation.self, from: legacy).quotes == nil)
        let legacyQuote = Data(#"{"id":"old-quote","sourceMessageID":"reply-1","text":"旧引用"}"#.utf8)
        let decodedLegacyQuote = try JSONDecoder().decode(MessageQuote.self, from: legacyQuote)
        #expect(decodedLegacyQuote.kind == .selection)
        #expect(decodedLegacyQuote.sourceCardID == nil)
        #expect(decodedLegacyQuote.contextDetail == nil)

        let cardReply = MessageQuote(
            sourceMessageID: "tool-1",
            text: "report.md\n季度复盘",
            kind: .reply,
            sourceCardID: "file:f1",
            contextDetail: "文件路径：/tmp/report.md\n类型：text/markdown"
        )
        let cardMessage = try store.append(
            conversationID: cid,
            role: "user",
            text: "改一下第三点",
            presentation: MessagePresentation(quotes: [cardReply], cardReactions: ["link": "👍", "file:f1": "❤️"])
        )
        let reloadedCardMessage = ConversationStore(try LocalStore(root: root)).message(cardMessage.id, conversationID: cid)
        #expect(reloadedCardMessage?.presentation?.quotes == [cardReply])
        #expect(reloadedCardMessage?.presentation?.cardReactions == ["link": "👍", "file:f1": "❤️"])
        let cardContext = MessageQuote.contextText([cardReply])
        #expect(cardContext.contains("[回复 1，来源消息 tool-1]\nreport.md\n季度复盘\n文件路径：/tmp/report.md\n类型：text/markdown"))
        #expect(MessageQuote.contextText(quotes).contains("[回复 3，来源消息 reply-3]\n完整回答"))
        #expect(MessageQuote.contextText(quotes).contains(#"\sqrt{x}"#))
        #expect(MessageQuote.contextText(quotes).contains("[引用 1，来源消息 reply-1]"))
        #expect(MessageQuote.contextText(quotes).contains("[引用 2，来源消息 reply-2]"))
        #expect(MessageQuote.contextText(Array(quotes.dropFirst())).contains("[引用 1，来源消息 reply-2]"))
    }

    @Test func inlineSegmentsAndPastedTextsSurviveReopenAndSerializePrompt() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(try LocalStore(root: root))
        let cid = try store.create(title: "行内标签")
        let quote = MessageQuote(id: "q1", sourceMessageID: "reply-1", text: "缩写撞车的太多", kind: .selection)
        let reply = MessageQuote(id: "q2", sourceMessageID: "reply-2", text: "完整回答内容", kind: .reply)
        let pasted = MessagePastedText(id: "p1", text: String(repeating: "长文本内容", count: 80))
        let file = AttachmentRef(id: "a1", kind: .file, path: "/tmp/方案.pdf", mimeType: "application/pdf", byteSize: 2048, temporary: false)
        let image = AttachmentRef(id: "a2", kind: .image, path: "/tmp/screenshot.png", mimeType: "image/png", byteSize: 4096, temporary: false)
        let segments: [MessageSegment] = [
            .quote(id: reply.id),
            .text(" 把 "),
            .attachment(id: file.id),
            .text(" 里和 "),
            .quote(id: quote.id),
            .text(" 冲突的地方，参照 "),
            .attachment(id: image.id),
            .text(" 和 "),
            .pastedText(id: pasted.id),
            .text(" 改一下")
        ]
        let presentation = MessagePresentation(quotes: [reply, quote], pastedTexts: [pasted], segments: segments)
        let prompt = MessagePresentation.promptText(
            segments: segments, quotes: [reply, quote], attachments: [file, image], pastedTexts: [pasted]
        )
        #expect(prompt == "[回复 1] 把 [附件: 方案.pdf] 里和 [引用 2] 冲突的地方，参照 [图片: screenshot.png] 和 [粘贴文本 1] 改一下")
        #expect(MessagePastedText.contextText([pasted]).contains("[粘贴文本 1，共 400 字]"))
        let copyable = MessagePresentation.copyableText(
            fallback: prompt, segments: segments, quotes: [reply, quote], attachments: [file, image], pastedTexts: [pasted]
        )
        #expect(copyable.contains("[方案.pdf]"))
        #expect(copyable.contains(pasted.text))

        let saved = try store.append(conversationID: cid, role: "user", text: prompt,
                                     attachments: [file, image], presentation: presentation)
        let reopened = ConversationStore(try LocalStore(root: root))
        let loaded = reopened.message(saved.id, conversationID: cid)
        #expect(loaded?.presentation?.segments == segments)
        #expect(loaded?.presentation?.pastedTexts == [pasted])
    }

    @Test func transcriptStepsSurviveDiskReopenPagingAndUpdates() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(try LocalStore(root: root))
        let cid = try store.create(title: "工具记录")
        let user = try store.append(conversationID: cid, role: "user", text: "检查日历")
        let started = MessagePresentation(responseID: "turn", toolName: "calendar_search")
        let call = try store.append(conversationID: cid, role: "tool", text: "调用 calendar_search…",
                                    id: "call", presentation: started)
        let ended = MessagePresentation(responseID: "turn", toolName: "calendar_search", toolStatus: .failed,
                                        toolError: "缺少权限", needsPermissionSettings: true)
        try store.updateMessage(call.id, conversationID: cid, text: "调用 calendar_search", presentation: ended)
        let completedAt = Date(timeIntervalSince1970: 1800000000)
        let reply = MessagePresentation(responseID: "turn", workSeconds: 13, completedAt: completedAt)
        try store.append(conversationID: cid, role: "error", text: "请求失败", presentation: .init(responseID: "turn"))
        try store.append(conversationID: cid, role: "assistant", text: "请授权", presentation: reply)
        let reopened = ConversationStore(try LocalStore(root: root))
        let newest = reopened.messages(conversationID: cid, limit: 2)
        #expect(newest.map(\.role) == ["error", "assistant"])
        #expect(newest.last?.presentation == reply)
        let older = reopened.messages(conversationID: cid, limit: 2, beforeSeq: newest[0].seq)
        #expect(older.map(\.id) == [user.id, call.id])
        #expect(older.last?.presentation == ended)
        #expect(older.last?.text == "调用 calendar_search")
        #expect(reopened.search("calendar").count == 1)
        #expect(reopened.search("calendar").first?.presentation == ended)
        #expect(older.first?.presentation == nil)
        #expect(reopened.messages(conversationID: cid, limit: 2, dialogueOnly: true).map(\.role) == ["user", "assistant"])
        try reopened.delete(cid)
        #expect(reopened.messages(conversationID: cid, limit: 40).isEmpty)
        #expect(reopened.search("calendar").isEmpty)
    }

    @Test func mcpInstanceLookupByHashOnly() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        let m = MCPInstanceStore(s)
        let inst = MCPInstance(name: "Claude", enabled: true, sources: [.calendar])
        try m.save(inst, credentialHash: "abc")
        #expect(m.instance(credentialHash: "abc")?.id == inst.id)
        #expect(m.instance(credentialHash: "nope") == nil)
        #expect(MCPInstance(name: "x").enabled == false && MCPInstance(name: "x").readOnly)
    }

    @Test func mcpClientApplicationSurvivesMigrationAndRename() throws {
        let json = #"{"id":"old","name":"cli","enabled":true,"readOnly":true,"sources":[],"createdAt":0}"#
        let legacy = try JSONDecoder().decode(MCPInstance.self, from: Data(json.utf8))
        #expect(legacy.appPath == nil && legacy.bundleIdentifier == nil)

        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Database(path: root.appendingPathComponent("kulahere.sqlite").path)
        for migration in Schema.migrations.prefix(20) { try db.execute(migration) }
        try db.execute("PRAGMA user_version = 20")
        try db.run("""
            INSERT INTO mcp_instances(id, name, enabled, read_only, sources, credential_hash, created_at)
            VALUES('old', 'cli', 1, 1, '[]', 'old-hash', 0)
            """)
        let clients = MCPInstanceStore(try LocalStore(root: root))
        let old = try #require(clients.instance(credentialHash: "old-hash"))
        #expect(old.name == "cli" && old.appPath == nil && old.bundleIdentifier == nil)

        var app = MCPInstance(name: "Windsurf", appPath: "/Applications/Windsurf.app", bundleIdentifier: "test.windsurf")
        try clients.save(app, credentialHash: "new-hash")
        #expect(clients.instance(credentialHash: "new-hash")?.appPath == app.appPath)
        app.name = "asky-windsurf"
        app.readOnly = false
        try clients.update(app)
        let reopened = MCPInstanceStore(try LocalStore(root: root))
        let saved = try #require(reopened.all().first { $0.id == app.id })
        #expect(saved.name == "asky-windsurf" && !saved.readOnly)
        #expect(saved.appPath == app.appPath && saved.bundleIdentifier == app.bundleIdentifier)
        #expect(reopened.instance(credentialHash: "old-hash")?.id == old.id)
    }

    @Test func activityExpiryPurges() throws {
        let s = try LocalStore(inMemoryWithRoot: tempRoot())
        let a = ActivityStore(s)
        try a.append(kind: "search", sourceID: "s1", text: "x", now: Date().addingTimeInterval(-31 * 86400))
        try a.append(kind: "search", sourceID: "s2", text: "y")
        #expect(try a.purgeExpired() == 1)
        #expect(a.count() == 1)
        #expect(!SourceStore(s).isDeleted("s1"))
    }

    @Test func embeddedNULBytesSurviveRoundTripAcrossSQLiteStores() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let payload = "prefix\0middle\0suffix😀"
        let expectedBytes = Array(payload.utf8)

        // 1. settings
        store.setSetting("nul.test.key", payload)
        let readSetting = try #require(store.setting("nul.test.key"))
        #expect(Array(readSetting.utf8) == expectedBytes)

        // 2. messages (ConversationStore)
        let conversations = ConversationStore(store)
        let cid = try conversations.create(title: payload)
        let msg = try conversations.append(conversationID: cid, role: "user", text: payload)
        let readMsg = try #require(conversations.message(msg.id, conversationID: cid))
        #expect(Array(readMsg.text.utf8) == expectedBytes)
        let listedMsg = try #require(conversations.messages(conversationID: cid, limit: 10).first)
        #expect(Array(listedMsg.text.utf8) == expectedBytes)

        // 3. clipboard (ClipboardStore via both Database.query and mapRows)
        let clipboard = ClipboardStore(store)
        let clip = ClipboardItem(
            kind: .text,
            text: payload,
            byteSize: expectedBytes.count,
            sourceApp: payload,
            contentHash: "nul-hash-\(UUID().uuidString)"
        )
        _ = try clipboard.insert(clip)
        let pagedClip = try #require(clipboard.page(limit: 10).first)
        #expect(Array((pagedClip.text ?? "").utf8) == expectedBytes)
        #expect(Array((pagedClip.sourceApp ?? "").utf8) == expectedBytes)
        let textClip = try #require(clipboard.textClip(at: 0))
        #expect(Array(textClip.utf8) == expectedBytes)

        // 4. snippets (SnippetStore)
        let snippets = SnippetStore(store)
        let snippet = Snippet(name: payload, content: payload, keyword: "kw\0nul")
        snippets.upsert(snippet)
        let readSnippet = try #require(snippets.snippet(id: snippet.id))
        #expect(Array(readSnippet.name.utf8) == expectedBytes)
        #expect(Array(readSnippet.content.utf8) == expectedBytes)
        #expect(Array(readSnippet.keyword.utf8) == Array("kw\0nul".utf8))
    }

    @Test func adaptiveIncrementalVacuumReclaimsFreelistPagesAfterCleanupAndMigratesLegacyDB() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let clipboard = ClipboardStore(store)
        let payload = String(repeating: "A", count: 8192)
        let expiredAt = Date(timeIntervalSince1970: 1_000_000)
        for index in 0..<320 {
            _ = try clipboard.insert(ClipboardItem(
                kind: .text,
                text: "\(index)-\(payload)",
                byteSize: payload.utf8.count,
                contentHash: "vac-\(index)",
                createdAt: expiredAt
            ))
        }
        let pageCountBefore = try store.db.scalarInt("PRAGMA page_count")
        #expect(pageCountBefore > 500)

        _ = try clipboard.cleanup(now: Date(timeIntervalSince1970: 2_000_000))
        let freelistAfter = try store.db.scalarInt("PRAGMA freelist_count")
        let pageCountAfter = try store.db.scalarInt("PRAGMA page_count")
        #expect(freelistAfter <= 256)
        #expect(pageCountAfter < pageCountBefore)

        // Legacy auto_vacuum = 0 database migrates to INCREMENTAL and reclaims freed pages.
        let legacyURL = root.appendingPathComponent("legacy.sqlite")
        let legacyDB = try Database(path: legacyURL.path)
        try legacyDB.execute("PRAGMA auto_vacuum = NONE")
        try legacyDB.execute("VACUUM")
        #expect(try legacyDB.scalarInt("PRAGMA auto_vacuum") == 0)
        try legacyDB.execute("CREATE TABLE blob_test(id INTEGER PRIMARY KEY, body TEXT)")
        let big = String(repeating: "Z", count: 16_384)
        try legacyDB.transaction {
            for i in 0..<350 {
                try legacyDB.run("INSERT INTO blob_test(id, body) VALUES(?, ?)", [i, big])
            }
        }
        try legacyDB.run("DELETE FROM blob_test")
        #expect(try legacyDB.scalarInt("PRAGMA freelist_count") > 1024)

        let reclaimed = try legacyDB.reclaimFreePages(allowLegacyVacuumMigration: true)
        #expect(reclaimed > 1024)
        #expect(try legacyDB.scalarInt("PRAGMA auto_vacuum") == 2)
        #expect(try legacyDB.scalarInt("PRAGMA freelist_count") == 0)
    }

    @Test func corruptedDatabaseQuarantinesBackupsAndRebuildsCleanStore() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            let initial = try LocalStore(root: root)
            initial.setSetting("before.corrupt", "ok")
        }

        let dbFile = root.appendingPathComponent("kulahere.sqlite")
        let walFile = root.appendingPathComponent("kulahere.sqlite-wal")
        let shmFile = root.appendingPathComponent("kulahere.sqlite-shm")
        let corruptPayload = Data("corrupted-not-a-sqlite-database-header-payload".utf8)
        let walPayload = Data("wal-bytes".utf8)
        let shmPayload = Data("shm-bytes".utf8)
        try corruptPayload.write(to: dbFile, options: .atomic)

        var caughtError: Error?
        do {
            _ = try LocalStore(root: root)
        } catch {
            caughtError = error
        }
        let error = try #require(caughtError)
        #expect(LocalStore.isCorruptionError(error))

        // Write companion WAL/SHM files right before quarantine to verify all 3 files move intact.
        try walPayload.write(to: walFile, options: .atomic)
        try shmPayload.write(to: shmFile, options: .atomic)

        let recovered = try LocalStore.quarantineAndRecreate(root: root)
        #expect(recovered.backupDirectory.deletingLastPathComponent().lastPathComponent == "CorruptedBackups")
        #expect(try Data(contentsOf: recovered.backupDirectory.appendingPathComponent("kulahere.sqlite")) == corruptPayload)
        #expect(try Data(contentsOf: recovered.backupDirectory.appendingPathComponent("kulahere.sqlite-wal")) == walPayload)
        #expect(try Data(contentsOf: recovered.backupDirectory.appendingPathComponent("kulahere.sqlite-shm")) == shmPayload)

        // Fresh rebuilt database is immediately usable across stores.
        recovered.store.setSetting("after.recover", "healthy")
        #expect(recovered.store.setting("after.recover") == "healthy")
        let note = try NotepadStore(store: recovered.store).createNote(content: "Recovered note")
        #expect(NotepadStore(store: recovered.store).notes().map(\.id) == [note.id])
    }
}
