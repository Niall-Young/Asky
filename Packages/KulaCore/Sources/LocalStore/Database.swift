import Foundation
import SQLite3

public struct SQLiteError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String
    public var description: String { "SQLite(\(code)): \(message)" }

    /// True when SQLite reports a corrupted or non-database file (`SQLITE_CORRUPT` / `SQLITE_NOTADB`).
    public var isDatabaseCorruption: Bool {
        let primary = code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
    }
}

public enum SQLValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
}

public protocol SQLBindable { var sqlValue: SQLValue { get } }
extension String: SQLBindable { public var sqlValue: SQLValue { .text(self) } }
extension Int: SQLBindable { public var sqlValue: SQLValue { .int(Int64(self)) } }
extension Int64: SQLBindable { public var sqlValue: SQLValue { .int(self) } }
extension Double: SQLBindable { public var sqlValue: SQLValue { .double(self) } }
extension Bool: SQLBindable { public var sqlValue: SQLValue { .int(self ? 1 : 0) } }
extension Date: SQLBindable { public var sqlValue: SQLValue { .double(timeIntervalSince1970) } }
extension Data: SQLBindable { public var sqlValue: SQLValue { .blob(self) } }
extension Optional: SQLBindable where Wrapped: SQLBindable {
    public var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

public struct Row: Sendable {
    let values: [String: SQLValue]
    public func string(_ c: String) -> String? { if case .text(let s) = values[c] { return s }; return nil }
    public func int(_ c: String) -> Int? {
        switch values[c] {
        case .int(let i): Int(i)
        case .double(let d): Int(d)
        default: nil
        }
    }
    public func double(_ c: String) -> Double? {
        switch values[c] {
        case .double(let d): d
        case .int(let i): Double(i)
        default: nil
        }
    }
    public func bool(_ c: String) -> Bool { int(c) == 1 }
    public func date(_ c: String) -> Date? { double(c).map(Date.init(timeIntervalSince1970:)) }
    public func data(_ c: String) -> Data? { if case .blob(let d) = values[c] { return d }; return nil }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thin, thread-safe SQLite wrapper. Statements are finalized after each call (no long-lived cursors);
/// queries are always bounded by the caller with LIMIT.
public final class Database: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var txDepth = 0
    #if DEBUG
    // Connection-local statement tracing for storage regression tests.
    var statementObserver: (@Sendable (String) -> Void)? {
        get { lock.withLock { observer } }
        set { lock.withLock { observer = newValue } }
    }
    private var observer: (@Sendable (String) -> Void)?
    #endif
    public let path: String

    public convenience init(path: String) throws {
        try self.init(path: path, creating: true)
    }

    /// `creating` opens an existing database only: no directory creation, no `journal_mode` switch,
    /// and therefore no write lock taken at open time. Used for isolated read connections.
    init(path: String, creating: Bool) throws {
        try StoreHost.checkDatabase(path)
        self.path = path
        if creating, path != ":memory:" {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        }
        let flags = (creating ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let openRC = sqlite3_open_v2(path, &handle, flags, nil)
        guard openRC == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw SQLiteError(code: openRC, message: msg)
        }
        if creating, try scalarInt("PRAGMA page_count") == 0 {
            try execute("PRAGMA auto_vacuum = INCREMENTAL")
        }
        try execute("PRAGMA foreign_keys = ON")
        if path != ":memory:" {
            if creating {
                try execute("PRAGMA journal_mode = WAL")
                try execute("PRAGMA synchronous = NORMAL")
                _ = try scalarInt("SELECT COUNT(*) FROM sqlite_master")
            }
            try execute("PRAGMA busy_timeout = 5000")
        }
        try execute("PRAGMA journal_size_limit = 8388608")
        try execute("PRAGMA temp_store = MEMORY")
        try execute("PRAGMA cache_size = -2048") // ~2 MiB page cache per connection; tune after measurement
    }

    /// A second connection to the same file, for long background reads. WAL lets readers run
    /// concurrently with the writer, so a full `LIKE` scan here never holds `lock` and therefore
    /// never blocks the primary connection's reads and writes on the main thread.
    /// In-memory databases have no second connection: their data lives only in the original handle,
    /// so callers must fall back to the shared connection.
    public func isolatedReader() -> Database? {
        guard path != ":memory:" else { return nil }
        return try? Database(path: path, creating: false)
    }

    deinit { sqlite3_close_v2(handle) }

    private func error(_ code: Int32) -> SQLiteError {
        SQLiteError(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }

    public func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        #if DEBUG
        observer?(sql)
        #endif
        let rc = sqlite3_exec(handle, sql, nil, nil, nil)
        guard rc == SQLITE_OK else { throw error(rc) }
    }

    @discardableResult
    public func run(_ sql: String, _ args: [SQLBindable?] = []) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw error(rc) }
        return Int(sqlite3_changes(handle))
    }

    public func query(_ sql: String, _ args: [SQLBindable?] = []) throws -> [Row] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        let columnCount = Int(sqlite3_column_count(stmt))
        let columnNames = (0..<columnCount).map { String(cString: sqlite3_column_name(stmt, Int32($0))) }
        var rows: [Row] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc) }
            var values: [String: SQLValue] = Dictionary(minimumCapacity: columnCount)
            for idx in 0..<columnCount {
                let i = Int32(idx)
                let name = columnNames[idx]
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: values[name] = .int(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: values[name] = .double(sqlite3_column_double(stmt, i))
                case SQLITE_TEXT: values[name] = .text(Self.columnText(stmt, i) ?? "")
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(stmt, i))
                    values[name] = .blob(n > 0 ? Data(bytes: sqlite3_column_blob(stmt, i), count: n) : Data())
                default: values[name] = .null
                }
            }
            rows.append(Row(values: values))
        }
        return rows
    }

    /// Reads a TEXT column using its exact UTF-8 byte length so embedded NULs are preserved.
    static func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        let len = Int(sqlite3_column_bytes(stmt, index))
        guard len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
    }

    /// Decode a fixed projection while stepping the statement, without a dictionary per row.
    /// The statement and its column buffers are only valid during the callback.
    func mapRows<T>(_ sql: String, _ args: [SQLBindable?], decode: (OpaquePointer?) -> T) throws -> [T] {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        var rows = [T]()
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { return rows }
            guard rc == SQLITE_ROW else { throw error(rc) }
            rows.append(decode(stmt))
        }
    }

    public func scalarInt(_ sql: String, _ args: [SQLBindable?] = []) throws -> Int {
        try query(sql, args).first.flatMap { r in r.values.values.first }.flatMap { v -> Int? in
            if case .int(let i) = v { return Int(i) }
            return nil
        } ?? 0
    }

    /// Adaptively reclaims freed SQLite pages without stalling the UI on huge full-database vacuums.
    /// - When `auto_vacuum == 2` (INCREMENTAL) and `freelist_count > minFreelistPages`, reclaims up to `maxPagesPerPass` pages.
    /// - When `auto_vacuum == 0` (legacy database) and `allowLegacyVacuumMigration` is true with
    ///   `freelist_count > legacyMigrationThreshold`, performs a one-time migration to `INCREMENTAL` via `VACUUM`.
    @discardableResult
    public func reclaimFreePages(
        minFreelistPages: Int = 256,
        maxPagesPerPass: Int = 4096,
        allowLegacyVacuumMigration: Bool = false,
        legacyMigrationThreshold: Int = 1024
    ) throws -> Int {
        guard path != ":memory:" else { return 0 }
        let freelistBefore = try scalarInt("PRAGMA freelist_count")
        guard freelistBefore > minFreelistPages else { return 0 }
        let autoVacuum = try scalarInt("PRAGMA auto_vacuum")
        if autoVacuum == 0 {
            guard allowLegacyVacuumMigration, freelistBefore > legacyMigrationThreshold else { return 0 }
            try execute("PRAGMA auto_vacuum = INCREMENTAL")
            try execute("VACUUM")
        } else if autoVacuum == 2 {
            let pages = min(freelistBefore, max(1, maxPagesPerPass))
            try execute("PRAGMA incremental_vacuum(\(pages))")
        } else {
            return 0
        }
        let freelistAfter = try scalarInt("PRAGMA freelist_count")
        return max(0, freelistBefore - freelistAfter)
    }

    /// Nestable: the outermost call uses BEGIN IMMEDIATE, inner calls use savepoints.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try transaction(begin: "BEGIN IMMEDIATE", body)
    }

    /// A deferred snapshot pins every SELECT to the same WAL version without reserving the writer.
    func readSnapshot<T>(_ body: () throws -> T) throws -> T {
        try transaction(begin: "BEGIN DEFERRED", body)
    }

    private func transaction<T>(begin: String, _ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        let depth = txDepth
        let sp = "sp\(depth)"
        try execute(depth == 0 ? begin : "SAVEPOINT \(sp)")
        txDepth += 1
        defer { txDepth -= 1 }
        do {
            let r = try body()
            try execute(depth == 0 ? "COMMIT" : "RELEASE \(sp)")
            return r
        } catch {
            if depth == 0 {
                try? execute("ROLLBACK")
            } else {
                try? execute("ROLLBACK TO \(sp)")
                try? execute("RELEASE \(sp)")
            }
            throw error
        }
    }

    private func prepare(_ sql: String, _ args: [SQLBindable?]) throws -> OpaquePointer? {
        #if DEBUG
        observer?(sql)
        #endif
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK else { throw error(rc) }
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a?.sqlValue ?? .null {
            case .null: sqlite3_bind_null(stmt, idx)
            case .int(let v): sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): sqlite3_bind_double(stmt, idx, v)
            case .text(let v):
                var copy = v
                copy.withUTF8 { buf in
                    if buf.isEmpty {
                        _ = sqlite3_bind_text(stmt, idx, "", 0, SQLITE_TRANSIENT)
                    } else if let base = buf.baseAddress {
                        base.withMemoryRebound(to: CChar.self, capacity: buf.count) { ptr in
                            _ = sqlite3_bind_text(stmt, idx, ptr, Int32(buf.count), SQLITE_TRANSIENT)
                        }
                    }
                }
            case .blob(let v): _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), SQLITE_TRANSIENT) }
            }
        }
        return stmt
    }
}
