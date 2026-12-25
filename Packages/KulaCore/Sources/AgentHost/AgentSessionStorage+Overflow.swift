import Foundation
import CryptoKit
import Contracts
import ToolService

/// Metadata for a spilled oversized non-web tool output stored beside the session snapshot.
public struct ToolOverflowMetadata: Sendable, Equatable {
    public let callID: String
    public let filePath: String
    public let totalBytes: Int
    public let totalLines: Int
}

/// Paginated slice returned by `tool_output_read(call_id, offset, limit)`.
public struct ToolOverflowSlice: Sendable, Equatable {
    public let callID: String
    public let offset: Int
    public let nextOffset: Int
    public let totalBytes: Int
    public let totalLines: Int
    public let hasMore: Bool
    public let text: String
}

/// Session-scoped tool output overflow storage (`0600` files inside `<native-sessions>/<sessionID>.overflow/`).
/// Cleaned up automatically alongside the session via `forgetSessions`, new-session reset, and orphan sweep.
extension AgentSessionStorage {
    public static let overflowMaxFileBytes = 16 * 1024 * 1024
    public static let overflowDefaultReadLimit = 16_384
    public static let overflowMaxReadLimit = 65_536

    /// Writes the full raw payload of a truncated or folded non-web tool result to a `0600` file
    /// adjacent to `sessionFile`.
    @discardableResult
    public nonisolated static func writeToolOverflow(
        sessionID: String,
        sessionFile: String,
        callID: String,
        content: String
    ) throws -> ToolOverflowMetadata {
        let dir = try overflowDirectory(sessionID: sessionID, sessionFile: sessionFile, create: true)
        let target = try overflowFileURL(directory: dir, callID: callID)
        let rawData = Data(content.utf8)
        let bounded = rawData.count > overflowMaxFileBytes ? Data(rawData.prefix(overflowMaxFileBytes)) : rawData
        try bounded.write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        let totalLines = countLines(in: bounded)
        return ToolOverflowMetadata(
            callID: callID,
            filePath: target.path,
            totalBytes: bounded.count,
            totalLines: totalLines
        )
    }

    /// Reads a UTF-8 boundary-safe slice `[offset, offset + limit)` from a spilled tool output file.
    public nonisolated static func readToolOverflow(
        sessionID: String,
        sessionFile: String,
        callID: String,
        offset: Int = 0,
        limit: Int = overflowDefaultReadLimit
    ) throws -> ToolOverflowSlice? {
        guard let dir = try? overflowDirectory(sessionID: sessionID, sessionFile: sessionFile, create: false) else {
            return nil
        }
        let target = try overflowFileURL(directory: dir, callID: callID)
        guard FileManager.default.fileExists(atPath: target.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: target)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: overflowMaxFileBytes + 1) ?? Data()
        guard data.count <= overflowMaxFileBytes else {
            throw ToolError(.invalidArguments, CoreLocalization.text("文件超过读取上限"))
        }
        return sliceUTF8(data: data, callID: callID, offset: offset, limit: limit)
    }

    /// Removes the session's overflow directory and all spilled files.
    public nonisolated static func cleanupToolOverflows(sessionID: String, sessionFile: String) {
        guard let dir = try? overflowDirectory(sessionID: sessionID, sessionFile: sessionFile, create: false) else {
            return
        }
        if FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// UTF-8 safe slicing helper also reusable for in-memory fallback when a tool result was not spilled to disk.
    static func sliceUTF8(data: Data, callID: String, offset: Int, limit: Int) -> ToolOverflowSlice {
        let totalBytes = data.count
        let totalLines = countLines(in: data)
        let clampedLimit = min(max(limit, 256), overflowMaxReadLimit)
        let clampedOffset = min(max(offset, 0), totalBytes)
        guard clampedOffset < totalBytes else {
            return ToolOverflowSlice(
                callID: callID,
                offset: clampedOffset,
                nextOffset: totalBytes,
                totalBytes: totalBytes,
                totalLines: totalLines,
                hasMore: false,
                text: ""
            )
        }

        // Advance start off any UTF-8 continuation bytes (10xxxxxx) if caller gave a mid-character offset.
        var start = clampedOffset
        while start < totalBytes && (data[start] & 0xC0) == 0x80 {
            start += 1
        }
        var end = min(start + clampedLimit, totalBytes)
        // Step back if `end` lands mid-way through a multi-byte UTF-8 sequence.
        if end < totalBytes {
            var lead = end
            while lead > start && (data[lead] & 0xC0) == 0x80 {
                lead -= 1
            }
            if lead > start {
                let expectedLength = utf8SequenceLength(data[lead])
                if lead + expectedLength > end {
                    end = lead
                }
            } else if lead == start && end > start {
                let expectedLength = utf8SequenceLength(data[lead])
                if lead + expectedLength > end {
                    end = min(totalBytes, lead + expectedLength)
                }
            }
        }
        let text = String(decoding: data[start..<end], as: UTF8.self)
        return ToolOverflowSlice(
            callID: callID,
            offset: start,
            nextOffset: end,
            totalBytes: totalBytes,
            totalLines: totalLines,
            hasMore: end < totalBytes,
            text: text
        )
    }

    static func countLines(in data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        var newlines = 0
        for byte in data where byte == 0x0A { newlines += 1 }
        return data.last == 0x0A ? newlines : newlines + 1
    }

    static func countLines(in text: String) -> Int {
        countLines(in: Data(text.utf8))
    }

    // MARK: - Path Safety

    private static func overflowDirectory(sessionID: String, sessionFile: String, create: Bool) throws -> URL {
        guard sessionID.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil else {
            throw ToolError(.invalidArguments, CoreLocalization.text("会话标识无效"))
        }
        let parent = URL(filePath: sessionFile).deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let dir = parent.appending(path: "\(sessionID).overflow")
        if create {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        let resolved = dir.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.deletingLastPathComponent().standardizedFileURL.path == parent.path else {
            throw ToolError(.invalidArguments, CoreLocalization.text("会话路径无效"))
        }
        return resolved
    }

    private static func overflowFileURL(directory: URL, callID: String) throws -> URL {
        guard !callID.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("会话标识无效"))
        }
        let digest = SHA256.hash(data: Data(callID.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let safeStem = String(callID.map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")) ? ch : "_"
        }.prefix(32))
        let name = "\(safeStem.isEmpty ? "call" : safeStem)-\(digest).txt"
        let file = directory.appending(path: name).resolvingSymlinksInPath().standardizedFileURL
        guard file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else {
            throw ToolError(.invalidArguments, CoreLocalization.text("会话路径无效"))
        }
        return file
    }

    private static func utf8SequenceLength(_ leadingByte: UInt8) -> Int {
        if (leadingByte & 0x80) == 0 { return 1 }
        if (leadingByte & 0xE0) == 0xC0 { return 2 }
        if (leadingByte & 0xF0) == 0xE0 { return 3 }
        if (leadingByte & 0xF8) == 0xF0 { return 4 }
        return 1
    }
}
