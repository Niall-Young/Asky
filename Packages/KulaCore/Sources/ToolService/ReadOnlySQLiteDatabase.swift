import Foundation
import SQLite3

/// Lightweight read-only SQLite wrapper for external application databases (Messages, Safari, Chromium).
/// Opens strictly read-only, closes on open failure or scope exit, configures `busy_timeout`,
/// and finalizes prepared statements automatically.
struct ReadOnlySQLiteDatabase {
    struct SQLiteError: Error {
        let code: Int32
    }

    let handle: OpaquePointer

    static func open(
        _ url: URL,
        immutable: Bool = false,
        busyTimeoutMs: Int32 = 180
    ) throws(SQLiteError) -> ReadOnlySQLiteDatabase {
        var connection: OpaquePointer?
        let uri = "file:\(url.path(percentEncoded: true))?mode=ro" + (immutable ? "&immutable=1" : "")
        let rc = sqlite3_open_v2(uri, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        guard rc == SQLITE_OK, let db = connection else {
            sqlite3_close(connection)
            throw SQLiteError(code: rc)
        }
        if busyTimeoutMs > 0 {
            sqlite3_busy_timeout(db, busyTimeoutMs)
        }
        return ReadOnlySQLiteDatabase(handle: db)
    }

    static func withDatabase<T>(
        _ url: URL,
        immutable: Bool = false,
        busyTimeoutMs: Int32 = 180,
        _ body: (ReadOnlySQLiteDatabase) throws -> T
    ) throws -> T {
        let db = try open(url, immutable: immutable, busyTimeoutMs: busyTimeoutMs)
        defer { db.close() }
        return try body(db)
    }

    func close() {
        sqlite3_close(handle)
    }

    func withStatement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard rc == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            throw SQLiteError(code: rc)
        }
        defer { sqlite3_finalize(statement) }
        return try body(statement)
    }

    var lastErrorCode: Int32 { sqlite3_errcode(handle) }
    var lastErrorMessage: String { String(cString: sqlite3_errmsg(handle)) }
}
