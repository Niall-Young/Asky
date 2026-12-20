import Contracts
import Foundation
import os
import SQLite3

public struct BrowserHistoryEntry: Sendable, Hashable {
    public let title: String
    public let url: URL
    public let lastVisitedAt: Date
    public let browser: SearchBrowser

    public init(title: String, url: URL, lastVisitedAt: Date, browser: SearchBrowser) {
        self.title = title
        self.url = url
        self.lastVisitedAt = lastVisitedAt
        self.browser = browser
    }
}

/// Launcher only. Access probes validate the schema without fetching any visits.
public enum BrowserHistoryService {
    public enum AccessState: Sendable { case authorized, denied, missing, unreadable }
    public enum ReadFailure: Error { case unreadable }
    static let limit = 8_000
    private static let window: TimeInterval = 90 * 86_400
    private static let chromiumOffset = 11_644_473_600.0

    private struct Stamp: Equatable, Sendable {
        let path: String
        let date: Date?
        let size: Int
    }
    private struct Snapshot: Sendable {
        let stamps: [Stamp]
        let cutoff: Date
        let entries: [BrowserHistoryEntry]
    }
    private struct Cache: Sendable {
        var generation = 0
        var snapshots: [String: Snapshot] = [:]
    }
    private static let cache = OSAllocatedUnfairLock(initialState: Cache())

    public static func clearCache() {
        cache.withLock {
            $0.generation &+= 1
            $0.snapshots.removeAll()
        }
    }

    static func latest(_ entries: [BrowserHistoryEntry]) -> [BrowserHistoryEntry] {
        var unique: [URL: BrowserHistoryEntry] = [:]
        for entry in entries {
            if let other = unique[entry.url], other.lastVisitedAt >= entry.lastVisitedAt { continue }
            unique[entry.url] = entry
        }
        return Array(unique.values.sorted {
            $0.lastVisitedAt == $1.lastVisitedAt ? $0.url.absoluteString < $1.url.absoluteString
                : $0.lastVisitedAt > $1.lastVisitedAt
        }.prefix(limit))
    }

    public static func accessState(root: URL, accessBookmark: Data? = nil, browser: SearchBrowser) -> AccessState {
        do {
            _ = try load(root: root, grant: accessBookmark, browser: browser, now: nil)
            return .authorized
        } catch let error as CocoaError {
            switch error.code {
            case .fileReadNoPermission: return .denied
            case .fileReadNoSuchFile, .fileNoSuchFile: return .missing
            default: return .unreadable
            }
        } catch { return .unreadable }
    }

    public static func read(root: URL, accessBookmark: Data? = nil, browser: SearchBrowser,
                            now: Date = .now) throws -> [BrowserHistoryEntry] {
        try load(root: root, grant: accessBookmark, browser: browser, now: now)
    }

    private static func databases(in root: URL, browser: SearchBrowser) throws -> [URL] {
        let fm = FileManager.default
        if browser == .safari { return [root.appending(path: "History.db")] }
        var children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        if let file = children.first(where: { $0.lastPathComponent == "History" }) { return [file] }
        if let chrome = children.first(where: { $0.lastPathComponent == "Chrome" }) {
            children = try fm.contentsOfDirectory(at: chrome, includingPropertiesForKeys: nil)
        }
        return children.filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
            .sorted { $0.path < $1.path }.prefix(16).map { $0.appending(path: "History") }
    }

    private static func stamps(_ files: [URL]) -> [Stamp] {
        files.flatMap { file in
            ["", "-wal", "-journal"].compactMap { suffix -> Stamp? in
                let path = file.path + suffix
                guard let info = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
                return Stamp(path: path, date: info[.modificationDate] as? Date, size: info[.size] as? Int ?? 0)
            }
        }
    }

    private static func load(root: URL, grant: Data?, browser: SearchBrowser, now: Date?) throws -> [BrowserHistoryEntry] {
        let generation = cache.withLock { $0.generation }
        var folder = root
        if let grant {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: grant, options: [.withSecurityScope],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else {
                throw CocoaError(.fileReadNoPermission)
            }
            folder = url
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let files = try databases(in: folder, browser: browser)
        let before = stamps(files)
        let cutoff = now?.addingTimeInterval(-window)
        let key = browser.rawValue + ":" + folder.path
        if let cutoff, let snapshot = cache.withLock({ $0.snapshots[key] }),
           snapshot.stamps == before, snapshot.cutoff <= cutoff,
           files.allSatisfy({ FileManager.default.isReadableFile(atPath: $0.path) }) {
            return snapshot.entries.filter { $0.lastVisitedAt >= cutoff }
        }
        var entries: [BrowserHistoryEntry] = []
        var succeeded = false
        var failure: Error = CocoaError(.fileReadNoSuchFile)
        var complete = true
        for file in files {
            try Task.checkCancellation()
            do {
                let rows = try query(file, browser: browser, cutoff: cutoff)
                if cutoff == nil { return [] }
                succeeded = true
                entries = latest(entries + rows)
            } catch {
                complete = false
                failure = error
            }
        }
        try Task.checkCancellation()
        guard succeeded, let cutoff else { throw failure }
        if complete, stamps(files) == before {
            let snapshot = Snapshot(stamps: before, cutoff: cutoff, entries: entries)
            cache.withLock { state in
                guard generation == state.generation, !Task.isCancelled else { return }
                if state.snapshots.count >= 4, state.snapshots[key] == nil { state.snapshots.removeAll() }
                state.snapshots[key] = snapshot
            }
        }
        return entries
    }

    private struct DatabaseError: Error { let code: Int32 }

    private static func query(_ file: URL, browser: SearchBrowser, cutoff: Date?) throws -> [BrowserHistoryEntry] {
        // SQLite can create missing WAL sidecars even on a read-only connection.
        // Use a main-file snapshot if a WAL database has no live shared-memory index.
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 20)
        let wal = header?.count == 20 && header?[18] == 2
        let live = ["-wal", "-shm"].allSatisfy { FileManager.default.fileExists(atPath: file.path + $0) }
        if !wal || live {
            do { return try readSQLite(file, browser: browser, cutoff: cutoff, immutable: false) }
            catch let error as DatabaseError where [SQLITE_BUSY, SQLITE_LOCKED, SQLITE_CANTOPEN, SQLITE_IOERR, SQLITE_READONLY].contains(error.code) {}
        }
        return try readSQLite(file, browser: browser, cutoff: cutoff, immutable: true)
    }

    private static func readSQLite(_ file: URL, browser: SearchBrowser, cutoff: Date?,
                                   immutable: Bool) throws -> [BrowserHistoryEntry] {
        var connection: OpaquePointer?
        let uri = file.absoluteString + "?mode=ro" + (immutable ? "&immutable=1" : "")
        let rc = sqlite3_open_v2(uri, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        defer { sqlite3_close(connection) }
        guard rc == SQLITE_OK, let db = connection else { throw DatabaseError(code: rc) }
        sqlite3_busy_timeout(db, 180)
        sqlite3_progress_handler(db, 1_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        guard sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA temp_store=MEMORY;", nil, nil, nil) == SQLITE_OK else {
            throw DatabaseError(code: sqlite3_errcode(db))
        }
        let safari = browser == .safari
        let sql: String
        if safari {
            sql = """
                SELECT i.url, v.title, v.visit_time FROM history_visits v
                JOIN history_items i ON v.history_item = i.id
                WHERE v.visit_time >= ? ORDER BY v.visit_time DESC LIMIT ?
                """
        } else {
            let hidden = sqlite3_table_column_metadata(db, nil, "urls", "hidden", nil, nil, nil, nil, nil) == SQLITE_OK
            sql = """
                SELECT url, title, last_visit_time FROM urls WHERE last_visit_time >= ?
                \(hidden ? "AND hidden = 0" : "") ORDER BY last_visit_time DESC LIMIT ?
                """
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError(code: sqlite3_errcode(db))
        }
        defer { sqlite3_finalize(statement) }
        let date = cutoff ?? .now
        if safari { sqlite3_bind_double(statement, 1, date.timeIntervalSinceReferenceDate) }
        else { sqlite3_bind_int64(statement, 1, Int64((date.timeIntervalSince1970 + chromiumOffset) * 1_000_000)) }
        sqlite3_bind_int(statement, 2, cutoff == nil ? 0 : Int32(limit))
        var rows: [BrowserHistoryEntry] = []
        while true {
            try Task.checkCancellation()
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw DatabaseError(code: result) }
            guard sqlite3_column_bytes(statement, 0) <= 8192, sqlite3_column_bytes(statement, 1) <= 8192,
                  let bytes = sqlite3_column_text(statement, 0) else { continue }
            let raw = String(cString: bytes)
            guard ["https", "http"].contains(URL(string: raw)?.scheme?.lowercased() ?? ""),
                  let url = LauncherWebURL.parse(raw) else { continue }
            let title = sqlite3_column_text(statement, 1).map {
                String(cString: $0).trimmingCharacters(in: .whitespacesAndNewlines)
            } ?? ""
            let time = sqlite3_column_double(statement, 2)
            let visited = safari ? Date(timeIntervalSinceReferenceDate: time)
                : Date(timeIntervalSince1970: time / 1_000_000 - chromiumOffset)
            rows.append(.init(title: title.isEmpty ? url.absoluteString : title, url: url, lastVisitedAt: visited, browser: browser))
        }
    }
}
