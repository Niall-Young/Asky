import Adapters
import Contracts
import Foundation
import SQLite3
import Testing
@testable import ToolService

struct BrowserHistoryTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var chromeTime: Int64 { Int64(now.timeIntervalSince1970 + 11_644_473_600) * 1_000_000 }
    private var root: URL { FileManager.default.temporaryDirectory.appending(path: "History #? " + UUID().uuidString) }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }

    private func fixture(_ folder: URL, _ sql: String, safari: Bool = false,
                         whileOpen: (OpaquePointer) throws -> Void = { _ in }) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var connection: OpaquePointer?
        let path = folder.appending(path: safari ? "History.db" : "History").path
        defer { sqlite3_close(connection) }
        try #require(sqlite3_open(path, &connection) == SQLITE_OK)
        let db = try #require(connection)
        try execute(db, sql)
        try whileOpen(db)
    }

    @Test func chromiumProfilesSchemesAndTimestamps() throws {
        let folder = root
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appending(path: "Chrome/Default")
        try fixture(first, """
            CREATE TABLE urls(url, title, last_visit_time, hidden);
            INSERT INTO urls VALUES
              ('https://asky.test', 'old', \(chromeTime - 2_000_000), 0),
              ('http://blank.test', '   ', \(chromeTime - 1_000_000), 0),
              ('https://hidden.test', 'hidden', \(chromeTime), 1),
              ('https://expired.test', 'expired', \(chromeTime - 91 * 86_400_000_000), 0),
              ('chrome://settings', '', \(chromeTime), 0), ('file:///tmp', '', \(chromeTime), 0),
              ('about:blank', '', \(chromeTime), 0), ('javascript:void(0)', '', \(chromeTime), 0),
              ('example.org', '', \(chromeTime), 0);
            """)
        try fixture(folder.appending(path: "Chrome/Profile 1"), """
            CREATE TABLE urls(url, title, last_visit_time);
            INSERT INTO urls VALUES ('https://asky.test', 'latest', \(chromeTime));
            """)
        let rows = try BrowserHistoryService.read(root: folder, browser: .chrome, now: now)
        #expect(rows.map(\.title) == ["latest", "http://blank.test"])
        #expect(rows.map(\.lastVisitedAt) == [now, now.addingTimeInterval(-1)])
        let profile = try BrowserHistoryService.read(root: first, browser: .dia, now: now)
        #expect(profile.map(\.title) == ["http://blank.test", "old"])
        #expect(try BrowserHistoryService.read(root: first, browser: .dia, now: now.addingTimeInterval(91 * 86400)).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: first.path) == ["History"])
    }

    @Test func safariJoinAndBrowserIsolation() throws {
        let folder = root
        defer { try? FileManager.default.removeItem(at: folder) }
        let safari = folder.appending(path: "Safari")
        let ego = folder.appending(path: "ego")
        let time = now.timeIntervalSinceReferenceDate
        try fixture(safari, """
            CREATE TABLE history_items(id INTEGER PRIMARY KEY, url TEXT);
            CREATE TABLE history_visits(history_item, title, visit_time);
            INSERT INTO history_items VALUES (1, 'https://asky.test'), (2, 'file:///tmp'), (3, 'https://expired.test');
            INSERT INTO history_visits VALUES (1, 'latest', \(time)), (1, 'old', \(time-10)),
                (2, NULL, \(time)), (3, 'expired', \(time-91*86400));
            """, safari: true)
        try fixture(ego, """
            CREATE TABLE urls(url, title, last_visit_time);
            INSERT INTO urls VALUES ('https://asky.test', 'older', \(chromeTime - 1_000_000)),
                                    ('https://ego.test', 'ego', \(chromeTime - 2_000_000));
            """)
        var settings = BrowserSearchSettings()
        settings.enabled = Set(SearchBrowser.allCases)
        settings.historyEnabled = settings.enabled
        settings.folders[.dia] = Data("broken".utf8)
        for (browser, dir) in [(SearchBrowser.safari, safari), (.ego, ego)] {
            settings.folders[browser] = try dir.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                             includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        let entries = try settings.history(chromeAccess: nil, now: now)
        #expect(entries.map(\.title) == ["latest", "ego"])
        #expect(entries.map(\.browser) == [.safari, .ego])
        #expect(entries.first?.lastVisitedAt == now)
        settings.historyEnabled.remove(.safari)
        #expect(try settings.history(chromeAccess: nil, now: now).first?.title == "older")
    }

    @Test func walInvalidatesCacheAndLockedDatabaseUsesSnapshot() throws {
        let folder = root
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "History")
        try fixture(folder, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE urls(url, title, last_visit_time);
            INSERT INTO urls VALUES ('https://asky.test', 'first', \(chromeTime));
            PRAGMA wal_checkpoint(TRUNCATE);
            """) { db in
            let initial = try Data(contentsOf: path)
            #expect(try BrowserHistoryService.read(root: folder, browser: .chrome, now: now).first?.title == "first")
            try execute(db, "UPDATE urls SET title = 'wal'")
            #expect(try Data(contentsOf: path) == initial)
            #expect(try BrowserHistoryService.read(root: folder, browser: .chrome, now: now).first?.title == "wal")
        }
        try fixture(folder, "PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE; UPDATE urls SET title='private'") { db in
            let journal = folder.appending(path: "History-journal")
            let initial = try Data(contentsOf: journal)
            let start = ContinuousClock.now
            let rows = try BrowserHistoryService.read(root: folder, browser: .chrome, now: now)
            #expect(start.duration(to: .now) < .seconds(2))
            #expect(rows.first?.title == "wal")
            #expect(try Data(contentsOf: journal) == initial)
            try execute(db, "ROLLBACK")
        }
    }

    @Test func unavailableOrCorruptDoesNotCreateFiles() throws {
        let folder = root
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(BrowserHistoryService.accessState(root: folder, browser: .safari) == .missing)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not sqlite".utf8).write(to: folder.appending(path: "History"))
        #expect(BrowserHistoryService.accessState(root: folder, browser: .chrome) == .unreadable)
        #expect(throws: (any Error).self) { try BrowserHistoryService.read(root: folder, browser: .chrome) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["History"])
    }

    @Test func boundedLargeDatabase() throws {
        let folder = root
        defer { try? FileManager.default.removeItem(at: folder) }
        try fixture(folder, """
            CREATE TABLE urls(url TEXT, title TEXT, last_visit_time INTEGER);
            WITH RECURSIVE seq(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM seq WHERE x<100000)
            INSERT INTO urls SELECT 'https://asky.test/' || x, 'Visit ' || x, \(chromeTime) - x * 1000000 FROM seq;
            CREATE INDEX by_time ON urls(last_visit_time);
            """)
        let start = ContinuousClock.now
        let rows = try BrowserHistoryService.read(root: folder, browser: .ego, now: now)
        let elapsed = start.duration(to: .now)
        #expect(rows.count == 8_000)
        #expect(rows.first?.title == "Visit 1" && rows.last?.title == "Visit 8000")
        #expect(elapsed < .seconds(5))
        print("History fixture 100000 rows, bounded to \(rows.count), elapsed \(elapsed)")
    }

    @Test func webMatchingRecencyAndActions() async throws {
        let entries = (0..<240).map { index in
            BrowserHistoryEntry(title: index == 0 ? "微信开放平台" : "Asky Quick Start",
                url: URL(string: "https://docs.test/guide/\(index)")!,
                lastVisitedAt: now.addingTimeInterval(-Double(index / 2)), browser: .dia)
        }
        let provider = BrowserHistoryProvider(load: { entries.reversed() })
        let recent = await provider.search("", limit: 200)
        #expect(recent.count == 200)
        #expect(recent.first?.id == "history.dia:https://docs.test/guide/0")
        #expect(recent.first?.actions == [.openURL(entries[0].url), .copy(entries[0].url.absoluteString)])
        #expect(recent.first.flatMap(SearchBrowser.source(for:)) == .dia)
        for query in ["开放", "weixin", "wxkfpt"] {
            #expect(await provider.search(query, limit: 5).first?.title == "微信开放平台")
        }
        let matches = await provider.search("ASKY guide", limit: 200)
        #expect(matches.count == 200)
        #expect(matches.prefix(3).map(\.subtitle) == entries[1...3].map { $0.url.absoluteString })
        #expect(await provider.search("missing", limit: 200).isEmpty)
        #expect(await provider.search("", limit: 0).isEmpty)
    }
}
