import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import XCTest
@testable import ToolService

final class ChromiumFaviconServiceTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("chromium-favicons-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Default"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testExactPageMappingWinsOverOriginRoot() throws {
        let page = Self.png(width: 32, red: 1)
        let rootIcon = Self.png(width: 16, red: 0)
        try makeDatabase(mappings: [("https://example.test/page", 1), ("https://example.test/", 2)],
                         bitmaps: [(1, 32, page), (2, 16, rootIcon)])

        let icons = ChromiumFaviconService.icons(for: [URL(string: "https://example.test/page")!],
                                                browser: .chrome, root: root)
        XCTAssertEqual(icons["https://example.test/page"], ChatLinkService.faviconThumbnail(page))
    }

    func testFragmentResolvesWithoutFragmentAndOtherPagesFallBackToOrigin() throws {
        let page = Self.png(width: 32, red: 1)
        try makeDatabase(mappings: [("https://example.test/page", 1)], bitmaps: [(1, 32, page)])

        let icons = ChromiumFaviconService.icons(
            for: [URL(string: "https://example.test/page#section")!, URL(string: "https://example.test/other")!],
            browser: .chrome, root: root)
        XCTAssertEqual(icons["https://example.test/page#section"], ChatLinkService.faviconThumbnail(page))
        XCTAssertEqual(icons["https://example.test/other"], ChatLinkService.faviconThumbnail(page))
    }

    func testPrefersBitmapClosestToThirtyTwoPixels() throws {
        let small = Self.png(width: 16, red: 0)
        let large = Self.png(width: 64, red: 1)
        try makeDatabase(mappings: [("https://example.test/page", 1)], bitmaps: [(1, 16, small), (1, 64, large)])

        let icons = ChromiumFaviconService.icons(for: [URL(string: "https://example.test/page")!],
                                                browser: .chrome, root: root)
        XCTAssertEqual(icons["https://example.test/page"], ChatLinkService.faviconThumbnail(large))
    }

    func testCachedSnapshotStillAnswersURLsItNeverCovered() throws {
        let icon = Self.png(width: 32, red: 1)
        try makeDatabase(mappings: [("https://example.test/page", 1), ("https://other.test/page", 2)],
                         bitmaps: [(1, 32, icon), (2, 32, icon)])

        let first = ChromiumFaviconService.icons(for: [URL(string: "https://example.test/page")!],
                                                browser: .chrome, root: root)
        XCTAssertEqual(first["https://example.test/page"], ChatLinkService.faviconThumbnail(icon))

        // The first read leaves a snapshot behind; a URL it never covered must still reach the database.
        let second = ChromiumFaviconService.icons(for: [URL(string: "https://other.test/page")!],
                                                 browser: .chrome, root: root)
        XCTAssertEqual(second["https://other.test/page"], ChatLinkService.faviconThumbnail(icon))
    }

    func testUnknownOriginMissingDatabaseAndSafariResolveNothing() throws {
        try makeDatabase(mappings: [("https://example.test/page", 1)],
                         bitmaps: [(1, 32, Self.png(width: 32, red: 1))])

        let unknown = ChromiumFaviconService.icons(for: [URL(string: "https://other.test/page")!],
                                                  browser: .chrome, root: root)
        XCTAssertTrue(unknown.isEmpty)

        let safari = ChromiumFaviconService.icons(for: [URL(string: "https://example.test/page")!],
                                                 browser: .safari, root: root)
        XCTAssertTrue(safari.isEmpty)

        let missing = ChromiumFaviconService.icons(for: [URL(string: "https://example.test/page")!],
                                                  browser: .chrome,
                                                  root: root.appendingPathComponent("absent"))
        XCTAssertTrue(missing.isEmpty)
    }

    func testSeedingLocalIconMakesItReadableFromTheSharedCache() throws {
        let service = ChatLinkService()
        let url = URL(string: "https://seeded.test/page")!
        XCTAssertNil(service.cachedFavicon(for: url))
        service.seedFavicon(Data([1, 2, 3]), for: url)
        XCTAssertEqual(service.cachedFavicon(for: url), Data([1, 2, 3]))
        XCTAssertEqual(service.cachedFavicon(for: URL(string: "https://seeded.test/other")!), Data([1, 2, 3]))
    }

    // MARK: - Fixtures

    private func makeDatabase(profile: String = "Default",
                              mappings: [(pageURL: String, iconID: Int)],
                              bitmaps: [(iconID: Int, width: Int, data: Data)]) throws {
        var db: OpaquePointer?
        let path = root.appendingPathComponent(profile).appendingPathComponent("Favicons").path
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let schema = [
            "CREATE TABLE icon_mapping(id INTEGER PRIMARY KEY,page_url LONGVARCHAR NOT NULL,icon_id INTEGER,page_url_type INTEGER DEFAULT 0)",
            "CREATE INDEX icon_mapping_page_url_idx ON icon_mapping(page_url)",
            "CREATE TABLE favicon_bitmaps(id INTEGER PRIMARY KEY,icon_id INTEGER NOT NULL,last_updated INTEGER DEFAULT 0,image_data BLOB,width INTEGER DEFAULT 0,height INTEGER DEFAULT 0,last_requested INTEGER DEFAULT 0)",
            "CREATE INDEX favicon_bitmaps_icon_id ON favicon_bitmaps(icon_id)",
        ]
        for sql in schema { XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, sql) }
        for mapping in mappings {
            let sql = "INSERT INTO icon_mapping (page_url, icon_id) VALUES ('\(mapping.pageURL)', \(mapping.iconID))"
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, sql)
        }
        for bitmap in bitmaps {
            var statement: OpaquePointer?
            let sql = "INSERT INTO favicon_bitmaps (icon_id, image_data, width, height) VALUES (?1, ?2, ?3, ?3)"
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &statement, nil), SQLITE_OK)
            sqlite3_bind_int(statement, 1, Int32(bitmap.iconID))
            _ = bitmap.data.withUnsafeBytes { raw in
                sqlite3_bind_blob(statement, 2, raw.baseAddress, Int32(bitmap.data.count),
                                  unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            sqlite3_bind_int(statement, 3, Int32(bitmap.width))
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
            sqlite3_finalize(statement)
        }
    }

    private static func png(width: Int, red: CGFloat) -> Data {
        let context = CGContext(data: nil, width: width, height: width, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: red, green: 0.2, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: width))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }
}
