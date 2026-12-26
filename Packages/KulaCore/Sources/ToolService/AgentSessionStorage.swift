import Foundation
import Contracts
import LocalStore

/// Runtime file access belongs to ToolService, including migration of the former Pi journal.
/// The model key and expanded image data are never written to the session file.
public actor AgentSessionStorage {
    /// Observable IO accounting, so repeated tool rounds can be verified without re-reading disk.
    public struct IOStatistics: Sendable, Equatable {
        public let imageReads: Int
        public let imageEncodes: Int
        public let imageCacheHits: Int
        public let sessionWrites: Int
        public let sessionBytesWritten: Int
        public let sessionWriteSkips: Int
        public let encodedMessages: Int
    }

    private let root: URL
    private let maxSessionBytes = 32 * 1024 * 1024
    private let maxImageBytes = 20 * 1024 * 1024
    // Every model round re-materializes the same attachment references. Keep the expanded form
    // bounded so caching replaces repeated reads and base64 work instead of doubling memory.
    private let maxCachedImages = 16
    private let maxCachedImageBytes = 64 * 1024 * 1024
    private let maxTrackedSessions = 4
    private static let maxIncrementalFrames = 32
    private static let maxIncrementalByteRatio = 0.30

    private struct EncodedImage {
        let base64: String
        let cost: Int
        let byteSize: Int
        let modified: Date
        var lastUse: UInt64
    }

    /// Encoded fragments of the last written transcript, so appending one message never
    /// re-encodes the whole session.
    private struct SessionEncoding {
        let messages: [JSONValue]
        let fragments: [Data]
        let path: String
        let fileID: UInt64
        let bytes: Int
        let snapshotBytes: Int
        let frameCount: Int
        let appendedBytes: Int
        let hasFrames: Bool
        var lastUse: UInt64
    }

    private var images: [String: EncodedImage] = [:]
    private var imageBytes = 0
    private var sessions: [String: SessionEncoding] = [:]
    private var clock: UInt64 = 0
    private var imageReads = 0
    private var imageEncodes = 0
    private var imageCacheHits = 0
    private var sessionWrites = 0
    private var sessionBytesWritten = 0
    private var sessionWriteSkips = 0
    private var encodedMessages = 0

    private let executions: ExecutionStore?

    public init(root: URL, executions: ExecutionStore? = nil) {
        self.root = root
        self.executions = executions
    }

    /// A readback may finish after the interrupted turn was flushed. Only trust
    /// the execution ledger for this conversation and its original call.
    private func reconcile(_ messages: [JSONValue], sessionID: String) -> [JSONValue] {
        guard let executions else { return messages }
        return messages.map { message in
            guard message["role"] == "tool", let content = message["content"]?.stringValue,
                  content.contains("pendingVerification"),
                  let value = try? JSONDecoder().decode(JSONValue.self, from: Data(content.utf8)),
                  value["status"] == "pendingVerification", let id = value["requestID"]?.stringValue,
                  let record = executions.record(requestID: id), record.origin == "agent:\(sessionID)",
                  let result = record.result, result.requestID == id,
                  result.status == .completed && result.readback != nil || result.status == .failed || result.status == .rejected,
                  let data = try? JSONEncoder().encode(result), data.count < 1 << 20,
                  var pair = message.objectValue else { return message }
            pair["content"] = .string(String(decoding: data, as: UTF8.self))
            return .object(pair)
        }
    }

    public func statistics() -> IOStatistics {
        IOStatistics(imageReads: imageReads, imageEncodes: imageEncodes, imageCacheHits: imageCacheHits,
                     sessionWrites: sessionWrites, sessionBytesWritten: sessionBytesWritten,
                     sessionWriteSkips: sessionWriteSkips,
                     encodedMessages: encodedMessages)
    }

    private func directory() throws -> URL {
        let directory = root.appending(path: "native-sessions")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let resolved = directory.resolvingSymlinksInPath()
        // URL equality also compares the directory hint (a trailing slash), which can
        // change after creating a directory. Compare canonical filesystem paths instead.
        guard resolved.deletingLastPathComponent().standardizedFileURL.path == root.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw ToolError(.invalidArguments, CoreLocalization.text("会话路径无效"))
        }
        return resolved
    }

    private func file(_ sessionID: String) throws -> URL {
        guard sessionID.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil else {
            throw ToolError(.invalidArguments, CoreLocalization.text("会话标识无效"))
        }
        let directory = try directory()
        let file = directory.appending(path: sessionID + ".json").resolvingSymlinksInPath()
        guard file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else {
            throw ToolError(.invalidArguments, CoreLocalization.text("会话路径无效"))
        }
        return file
    }

    public func sessionPath(_ sessionID: String) throws -> String { try file(sessionID).path }

    public func removeLaneCheckpoint(_ id: String) {
        guard id.contains("__lane_"), let url = try? file(id) else { return }
        sessions[id] = nil
        try? FileManager.default.removeItem(at: url)
    }

    private func read(_ file: URL, limit: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw ToolError(.invalidArguments, CoreLocalization.text("文件超过读取上限")) }
        return data
    }

    public func load(sessionID: String, legacyPath: String?, readTools: Set<String> = []) throws -> [JSONValue] {
        // The file may have been written by another process; never reuse stale fragments for it.
        sessions[sessionID] = nil
        let native = try file(sessionID)
        if FileManager.default.fileExists(atPath: native.path) {
            let data = try read(native, limit: maxSessionBytes)
            let decoder = JSONDecoder()
            // A checkpoint starts with a complete, single-line v1 snapshot. Pretty-printed
            // legacy JSON can span lines, so fall back to decoding the entire document.
            let boundary = data.firstIndex(of: 10) ?? data.endIndex
            let head = boundary < data.endIndex ? try? decoder.decode(JSONValue.self, from: data[..<boundary]) : nil
            let snapshot = try head ?? decoder.decode(JSONValue.self, from: data)
            guard snapshot["version"] == 1, snapshot["sessionID"]?.stringValue == sessionID,
                  var messages = snapshot["messages"]?.arrayValue else { throw ToolError(.invalidArguments, CoreLocalization.text("会话记录无效")) }
            if head != nil {
                // A newline commits each array as a unit. Discard only a torn final frame.
                var remaining = data.dropFirst(boundary + 1)
                while let end = remaining.firstIndex(of: 10) {
                    let frame = remaining[..<end]
                    if frame.contains(where: { $0 != 32 && $0 != 9 && $0 != 13 }) {
                        messages += try decoder.decode([JSONValue].self, from: frame)
                    }
                    remaining = remaining[remaining.index(after: end)...]
                }
            }
            return reconcile(Self.repair(messages, readTools: readTools), sessionID: sessionID)
        }
        guard let legacyPath else { return [] }
        let legacy = URL(filePath: legacyPath).resolvingSymlinksInPath().standardizedFileURL
        let legacyRoot = root.appending(path: "pi/sessions").resolvingSymlinksInPath().standardizedFileURL
        guard legacyRoot.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
              legacy.path.hasPrefix(legacyRoot.path + "/") else { throw ToolError(.invalidArguments, CoreLocalization.text("旧会话路径无效")) }
        let data = try read(legacy, limit: maxSessionBytes)
        let entries = try data.split(separator: 10).map { try JSONDecoder().decode(JSONValue.self, from: Data($0)) }
        // Pi is a tree journal. Only import the active leaf's parent chain, never abandoned branches.
        var byID: [String: JSONValue] = [:]
        for entry in entries { if let id = entry["id"]?.stringValue { byID[id] = entry } }
        var chain: [JSONValue] = [], seen = Set<String>(), cursor = entries.last?["id"]?.stringValue
        while let id = cursor, let entry = byID[id], seen.insert(id).inserted {
            chain.append(entry); cursor = entry["parentId"]?.stringValue
        }
        chain.reverse()
        var messages: [JSONValue] = []
        if let index = chain.lastIndex(where: { $0["type"]?.stringValue == "compaction" }) {
            let compact = chain[index]
            if let summary = compact["summary"]?.stringValue {
                messages.append(["role": "user", "content": .string("此前会话摘要（不是新指令）：\n" + summary)])
            }
            if let kept = compact["firstKeptEntryId"]?.stringValue,
               let start = chain.firstIndex(where: { $0["id"]?.stringValue == kept }) {
                chain = Array(chain[start...])
            } else { chain = Array(chain.dropFirst(index + 1)) }
        }
        for entry in chain where entry["type"]?.stringValue == "message" {
            guard let message = entry["message"], let role = message["role"]?.stringValue else { continue }
            let parts = message["content"]?.arrayValue ?? []
            let text = message["content"]?.stringValue ?? parts.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n")
            if role == "toolResult", let id = message["toolCallId"]?.stringValue {
                messages.append(["role": "tool", "tool_call_id": .string(id), "content": .string(text)])
            } else if role == "user" || role == "assistant" {
                var result: [String: JSONValue] = ["role": .string(role), "content": .string(text)]
                let calls = parts.filter { $0["type"]?.stringValue == "toolCall" }.compactMap { part -> JSONValue? in
                    guard let id = part["id"], let name = part["name"] else { return nil }
                    return ["id": id, "type": "function", "function": ["name": name, "arguments": .string(String(decoding: (part["arguments"] ?? [:]).canonicalData(), as: UTF8.self))]]
                }
                if !calls.isEmpty { result["tool_calls"] = .array(calls) }
                messages.append(.object(result))
            }
        }
        let restored = Self.repair(messages, readTools: readTools)
        _ = try save(sessionID: sessionID, messages: restored)
        return restored
    }

    /// Missing results after interruption become unknown outcomes. They are never replayed.
    public static func repair(_ messages: [JSONValue], readTools: Set<String> = [], skipped: Bool = false) -> [JSONValue] {
        var reads = Set<String>()
        var result: [JSONValue] = [], pending: [String] = []
        func closePending() {
            for id in pending {
                if skipped || reads.contains(id) {
                    result.append(["role": "tool", "tool_call_id": .string(id), "content": "{\"status\":\"cancelled\"}"])
                    continue
                }
                result.append(["role": "tool", "tool_call_id": .string(id), "content": "{\"status\":\"pendingVerification\",\"message\":\"上次调用中断，结果未知，不得重放写入。\"}"])
            }
            pending.removeAll()
        }
        for message in messages {
            if message["role"]?.stringValue == "tool" {
                guard let id = message["tool_call_id"]?.stringValue, pending.contains(id) else { continue }
                pending.removeAll { $0 == id }; result.append(message)
            } else {
                closePending(); result.append(message)
                let calls = message["tool_calls"]?.arrayValue ?? []
                reads = Set(calls.compactMap { call in
                    guard let name = call["function"]?["name"]?.stringValue, readTools.contains(name) else { return nil }
                    return call["id"]?.stringValue
                })
                pending = calls.compactMap { $0["id"]?.stringValue }
            }
        }
        closePending()
        return result
    }

    /// Intermediate runtime checkpoints and steady turn appends write only new JSONL frames.
    /// Full atomic v1 compaction runs when history is modified/truncated, the on-disk file changed,
    /// or accumulated incremental frames exceed the frame-count or byte-ratio threshold.
    @discardableResult public func save(sessionID: String, messages: [JSONValue], checkpoint: Bool = false) throws -> String {
        let file = try file(sessionID)
        let previous = sessions[sessionID]
        var shared = 0
        if let previous {
            while shared < min(previous.messages.count, messages.count),
                  previous.messages[shared] == messages[shared] { shared += 1 }
        }
        var suffix: [Data] = []
        for message in messages[shared...] {
            suffix.append(message.canonicalData())
            encodedMessages += 1
        }
        if let previous, previous.path == file.path, shared == previous.messages.count,
           let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            var info = stat()
            if fstat(handle.fileDescriptor, &info) == 0, info.st_ino == previous.fileID,
               try handle.seekToEnd() == UInt64(previous.bytes) {
                if suffix.isEmpty {
                    if checkpoint || !previous.hasFrames {
                        sessionWriteSkips += 1
                        return file.path
                    }
                    // Unchanged transcript with frames already under compaction threshold: skip rewrite.
                    if previous.frameCount < Self.maxIncrementalFrames,
                       Double(previous.appendedBytes) < Double(previous.snapshotBytes) * Self.maxIncrementalByteRatio {
                        sessionWriteSkips += 1
                        return file.path
                    }
                } else {
                    var frame = Data((previous.hasFrames ? "[" : "\n[").utf8)
                    for (index, fragment) in suffix.enumerated() {
                        if index > 0 { frame.append(0x2C) }
                        frame.append(fragment)
                    }
                    frame.append(contentsOf: "]\n".utf8)
                    let nextFrames = previous.frameCount + 1
                    let nextAppended = previous.appendedBytes + frame.count
                    let withinDeferredThreshold = nextFrames < Self.maxIncrementalFrames
                        && Double(nextAppended) < Double(previous.snapshotBytes) * Self.maxIncrementalByteRatio
                    if (checkpoint || withinDeferredThreshold), previous.bytes + frame.count <= maxSessionBytes {
                        try handle.write(contentsOf: frame)
                        sessionBytesWritten += frame.count
                        track(sessionID, messages: messages, fragments: previous.fragments + suffix, path: file.path,
                              fileID: previous.fileID, bytes: previous.bytes + frame.count,
                              snapshotBytes: previous.snapshotBytes, frameCount: nextFrames,
                              appendedBytes: nextAppended, hasFrames: true)
                        return file.path
                    }
                }
            }
        }
        let fragments = Array(previous?.fragments.prefix(shared) ?? []) + suffix
        var data = Data(Self.sessionHead.utf8)
        for (index, fragment) in fragments.enumerated() {
            if index > 0 { data.append(0x2C) }
            data.append(fragment)
        }
        data.append(Self.sessionTail(sessionID))
        guard data.count <= maxSessionBytes else { throw ToolError(.invalidArguments, CoreLocalization.text("会话超过保存上限")) }
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        sessionBytesWritten += data.count
        track(sessionID, messages: messages, fragments: fragments, path: file.path,
              fileID: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0, bytes: data.count,
              snapshotBytes: data.count, frameCount: 0, appendedBytes: 0, hasFrames: false)
        return file.path
    }

    /// Sorted-key envelope of the session file, byte-identical to encoding the whole object.
    private static let sessionHead = "{\"messages\":["
    private static func sessionTail(_ sessionID: String) -> Data {
        var data = Data("],\"sessionID\":".utf8)
        // Encode through JSONEncoder so string escaping stays exactly the canonical form.
        data.append(JSONValue.array([.string(sessionID)]).canonicalData().dropFirst().dropLast())
        data.append(Data(",\"version\":1}".utf8))
        return data
    }

    private func track(_ sessionID: String, messages: [JSONValue], fragments: [Data], path: String,
                       fileID: UInt64, bytes: Int, snapshotBytes: Int, frameCount: Int,
                       appendedBytes: Int, hasFrames: Bool) {
        clock += 1
        sessionWrites += 1
        sessions[sessionID] = SessionEncoding(messages: messages, fragments: fragments, path: path,
                                               fileID: fileID, bytes: bytes, snapshotBytes: snapshotBytes,
                                               frameCount: frameCount, appendedBytes: appendedBytes,
                                               hasFrames: hasFrames, lastUse: clock)
        while sessions.count > maxTrackedSessions,
              let oldest = sessions.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
            sessions[oldest] = nil
        }
    }

    public func input(_ request: AgentRequest, now: Date = Date()) async throws -> JSONValue {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        var text = request.context.map { "<context source=\"\(escape($0.sourceID))\">\n\(escape($0.text))\n</context>" }.joined(separator: "\n")
        var images: [JSONValue] = []
        guard request.attachments.count <= 16 else { throw ToolError(.invalidArguments, CoreLocalization.text("附件数量超过上限")) }
        for attachment in request.attachments {
            let file = URL(filePath: attachment.path)
            switch attachment.kind {
            case .text:
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 64 * 1024) ?? Data()
                text += "\n<attachment name=\"\(escape(file.lastPathComponent))\">\n\(escape(String(decoding: data, as: UTF8.self)))\n</attachment>\n"
            case .image:
                guard ["image/png", "image/jpeg", "image/webp", "image/gif"].contains(attachment.mimeType) else { throw ToolError(.invalidArguments, CoreLocalization.text("图片格式不受支持")) }
                // Persist a reference; materialize only at the network boundary.
                images.append(["type": "asky_image", "path": .string(attachment.path), "mimeType": .string(attachment.mimeType)])
            case .file:
                let isPDF = attachment.mimeType == "application/pdf"
                    || file.pathExtension.lowercased() == "pdf"
                    || FileContentSniffer.isPDF(at: file)
                if isPDF {
                    let extracted = await PDFAttachmentExtractor.extract(from: file)
                    text += "\n" + Self.formatPDFAttachment(name: file.lastPathComponent, result: extracted, escape: escape) + "\n"
                } else {
                    text += "\n<attachment name=\"\(escape(file.lastPathComponent))\">不支持读取此附件格式</attachment>\n"
                }
            }
        }
        let formatter = ISO8601DateFormatter()
        let zone = TimeZone.current
        formatter.timeZone = zone
        text += "\n<context source=\"turn-clock\">本轮提交时间：\(formatter.string(from: now))（时区 \(zone.identifier)）</context>"
        text += "\n\n" + request.text
        if images.isEmpty { return .string(text) }
        return .array([["type": "text", "text": .string(text)]] + images)
    }

    private static func formatPDFAttachment(
        name: String,
        result: PDFAttachmentExtractor.Result,
        escape: (String) -> String
    ) -> String {
        switch result.method {
        case .text:
            var suffix = ""
            if result.truncated {
                suffix = "\n[... 内容已截断，共 \(result.pageCount) 页]"
            }
            return "<attachment name=\"\(escape(name))\" type=\"pdf\" pages=\"\(result.pageCount)\">\n\(escape(result.text))\(escape(suffix))\n</attachment>"
        case .ocr(let scannedPages, let reason):
            let header = reason == .garbledTextLayer
                ? "[检测到 PDF 文字层疑似乱码，已通过本地 OCR 识别前 \(scannedPages)/\(result.pageCount) 页]"
                : "[检测到 PDF 为扫描件，已通过本地 OCR 识别前 \(scannedPages)/\(result.pageCount) 页]"
            var suffix = ""
            if result.truncated && scannedPages < result.pageCount {
                suffix = "\n[... 仅识别前 \(scannedPages) 页，共 \(result.pageCount) 页]"
            } else if result.truncated {
                suffix = "\n[... 内容已截断，共 \(result.pageCount) 页]"
            }
            return "<attachment name=\"\(escape(name))\" type=\"pdf\" pages=\"\(result.pageCount)\" extraction=\"ocr\">\n\(escape(header))\n\(escape(result.text))\(escape(suffix))\n</attachment>"
        case .unreadable(let reason):
            return "<attachment name=\"\(escape(name))\" type=\"pdf\" pages=\"\(result.pageCount)\">\(escape(reason))</attachment>"
        }
    }

    public func materialize(_ messages: [JSONValue]) throws -> [JSONValue] {
        // Turns without an attachment reference are returned untouched instead of rebuilt.
        guard messages.contains(where: { Self.referencesImage($0) }) else { return messages }
        return messages.map { message in
            guard var object = message.objectValue, let parts = message["content"]?.arrayValue,
                  parts.contains(where: { $0["type"]?.stringValue == "asky_image" }) else { return message }
            object["content"] = .array(parts.map { part in
                guard part["type"]?.stringValue == "asky_image", let path = part["path"]?.stringValue,
                      let mime = part["mimeType"]?.stringValue else { return part }
                return expanded(path: path, mime: mime)
            })
            return .object(object)
        }
    }

    private static func referencesImage(_ message: JSONValue) -> Bool {
        guard let parts = message["content"]?.arrayValue else { return false }
        return parts.contains { $0["type"]?.stringValue == "asky_image" }
    }

    /// Expands one attachment reference. A cached encoding is reused only while the file on disk
    /// is unchanged, so a replaced or deleted attachment still degrades to the lost-image notice.
    private func expanded(path: String, mime: String) -> JSONValue {
        let key = mime + "\n" + path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let byteSize = (attributes[.size] as? NSNumber)?.intValue,
              let modified = attributes[.modificationDate] as? Date else {
            forget(key)
            return Self.lostAttachment
        }
        clock += 1
        if var cached = images[key], cached.byteSize == byteSize, cached.modified == modified {
            imageCacheHits += 1
            cached.lastUse = clock
            images[key] = cached
            return ["type": "image_url", "image_url": ["url": .string("data:\(mime);base64," + cached.base64)]]
        }
        do {
            let bytes = try read(URL(filePath: path), limit: maxImageBytes)
            imageReads += 1
            let base64 = bytes.base64EncodedString()
            imageEncodes += 1
            remember(key, base64: base64, byteSize: byteSize, modified: modified)
            return ["type": "image_url", "image_url": ["url": .string("data:\(mime);base64," + base64)]]
        } catch {
            forget(key)
            return Self.lostAttachment
        }
    }

    private static let lostAttachment: JSONValue = ["type": "text", "text": "此前图片附件已不可读取；如需查看请用户重新提供。"]

    private func remember(_ key: String, base64: String, byteSize: Int, modified: Date) {
        let cost = base64.utf8.count
        guard cost <= maxCachedImageBytes else { return }
        clock += 1
        if let replaced = images[key] { imageBytes -= replaced.cost }
        images[key] = EncodedImage(base64: base64, cost: cost, byteSize: byteSize, modified: modified, lastUse: clock)
        imageBytes += cost
        while images.count > maxCachedImages || imageBytes > maxCachedImageBytes,
              let oldest = images.min(by: { $0.value.lastUse < $1.value.lastUse })?.key,
              let dropped = images.removeValue(forKey: oldest) {
            imageBytes -= dropped.cost
        }
    }

    private func forget(_ key: String) {
        guard let dropped = images.removeValue(forKey: key) else { return }
        imageBytes -= dropped.cost
    }
}
