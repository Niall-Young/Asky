import Foundation
import Testing
import os
@testable import LocalStore

struct SchemaEquivalenceTests {
    @Test func versionedMigrationAndCrossBranchRepairHaveIdenticalCatalogs() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func version15(_ name: String) throws -> Database {
            let db = try Database(path: root.appending(path: name).path)
            for migration in Schema.migrations.prefix(15) { try db.execute(migration) }
            try db.execute("PRAGMA user_version = 15")
            return db
        }

        // Compare exact SQL bytes (including constraints), autoindexes and column metadata.
        // Physical page numbers and creation order depend on the branch.
        func catalog(_ db: Database) throws -> [[String: SQLValue]] {
            let objects = try db.query("""
                SELECT type, name, tbl_name, hex(sql) AS ddl FROM sqlite_master ORDER BY type, name
                """)
            let columns = try db.query("""
                SELECT m.name AS table_name, c.* FROM sqlite_master AS m, pragma_table_xinfo(m.name) AS c
                WHERE m.type = 'table' ORDER BY m.name, c.cid
                """)
            return (objects + columns).map(\.values)
        }

        let migrated = try version15("migrated.sqlite")
        #if DEBUG
        let versions = OSAllocatedUnfairLock(initialState: [String]())
        migrated.statementObserver = { sql in
            if sql.hasPrefix("PRAGMA user_version = ") { versions.withLock { $0.append(sql) } }
        }
        #endif
        try Schema.migrate(migrated)
        #if DEBUG
        #expect(versions.withLock { $0 } == (16...Schema.migrations.count).map { "PRAGMA user_version = \($0)" })
        #endif
        #expect(try migrated.scalarInt("PRAGMA user_version") == Schema.migrations.count)
        let expected = try catalog(migrated)

        // Run the migration SQL alone so the final repair in migrate cannot mask a missing object.
        let steps = try version15("steps.sqlite")
        for (index, sql) in Schema.migrations.enumerated().dropFirst(15) {
            try steps.execute(sql)
            try steps.execute("PRAGMA user_version = \(index + 1)")
        }
        // These two columns are added only by repair, independently of the versioned DDL.
        try steps.execute("ALTER TABLE mcp_instances ADD COLUMN app_path TEXT")
        try steps.execute("ALTER TABLE mcp_instances ADD COLUMN bundle_identifier TEXT")
        #expect(try catalog(steps) == expected)

        let repaired = try version15("other-branch.sqlite")
        try repaired.execute("PRAGMA user_version = 999")
        try Schema.ensureRequiredTables(repaired)
        #expect(try catalog(repaired) == expected)
        try Schema.migrate(repaired)
        #expect(try repaired.scalarInt("PRAGMA user_version") == 999)
        #expect(try catalog(repaired) == expected)
    }
}
