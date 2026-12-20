import Foundation
import SQLite3
import os

/// Site icons read from a Chromium profile's own `Favicons` database.
///
/// The browser already downloaded and stored these icons, so rows can draw them on first paint
/// without any network request. The database is only ever opened read-only and immutable: a
/// running browser keeps writing to it, and a hot journal is never rolled back here.
public enum ChromiumFaviconService {
    private struct FileStamp: Equatable, Sendable {
        let path: String
        let modified: Date?
        let size: Int
    }

    private struct CachedRead: Sendable {
        let stamps: [FileStamp]
        let icons: [String: Data]
        let misses: Set<String>
    }

    private struct LookupURLs {
        let exact: String
        let withoutFragment: String
        let originRoot: String
        let originUpperBound: String
    }

    private static let cache = OSAllocatedUnfairLock<[String: CachedRead]>(initialState: [:])
    private static let maxDatabaseBytes = 64 * 1024 * 1024
    private static let maxIconBytes = 512 * 1024
    private static let maxProfiles = 16
    private static let maxCachedURLs = 2048
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static let exactQuery = """
    SELECT b.image_data
    FROM icon_mapping m
    JOIN favicon_bitmaps b ON b.icon_id = m.icon_id
    WHERE m.page_url IN (?1, ?2, ?3)
    ORDER BY
      CASE WHEN m.page_url = ?1 THEN 0 WHEN m.page_url = ?2 THEN 1 ELSE 2 END,
      CASE WHEN b.width >= 32 THEN 0 ELSE 1 END,
      ABS(b.width - 32)
    LIMIT 1
    """

    private static let originQuery = """
    SELECT b.image_data
    FROM icon_mapping m
    JOIN favicon_bitmaps b ON b.icon_id = m.icon_id
    WHERE m.page_url >= ?1 AND m.page_url < ?2
    ORDER BY CASE WHEN b.width >= 32 THEN 0 ELSE 1 END, ABS(b.width - 32)
    LIMIT 1
    """

    /// Icons for `urls`, keyed by the exact URL strings that were requested.
    public static func icons(for urls: [URL], browser: SearchBrowser, root: URL, accessBookmark: Data? = nil, cacheResults: Bool = true) -> [String: Data] {
        guard browser != .safari else { return [:] }
        let requested = Set(urls.map(\.absoluteString))
        guard !requested.isEmpty, let folder = resolve(root: root, accessBookmark: accessBookmark) else { return [:] }
        let accessed = folder.startAccessingSecurityScopedResource()
        defer { if accessed { folder.stopAccessingSecurityScopedResource() } }

        let databases = profileDatabases(in: folder)
        guard !databases.isEmpty else { return [:] }
        let stamps = databases.map { stamp(of: $0) }
        let key = browser.rawValue + ":" + folder.path
        // A snapshot only answers for the URLs it already covered: a row asking for anything else
        // must still reach the database instead of being treated as a miss.
        let reusable = cache.withLock { $0[key] }.flatMap { $0.stamps == stamps ? $0 : nil }

        var icons: [String: Data] = [:]
        var pending: Set<String> = []
        for url in requested {
            if let icon = reusable?.icons[url] { icons[url] = icon }
            else if reusable?.misses.contains(url) != true { pending.insert(url) }
        }
        guard !pending.isEmpty else { return icons }

        for database in databases where !pending.isEmpty {
            for (url, icon) in read(database: database, urls: Array(pending)) {
                icons[url] = icon
                pending.remove(url)
            }
        }
        let covered = (reusable?.icons.count ?? 0) + (reusable?.misses.count ?? 0) + icons.count + pending.count
        if cacheResults && covered <= maxCachedURLs {
            let snapshot = CachedRead(stamps: stamps,
                                      icons: (reusable?.icons ?? [:]).merging(icons) { _, fresh in fresh },
                                      misses: (reusable?.misses ?? []).union(pending))
            cache.withLock { store in
                if store.count >= 8 { store.removeAll() }
                store[key] = snapshot
            }
        }
        return icons
    }

    /// The same lookup off the calling actor: file and SQLite work never runs on the main actor.
    public static func loadIcons(for urls: [URL], browser: SearchBrowser, root: URL, accessBookmark: Data? = nil, cacheResults: Bool = true) async -> [String: Data] {
        await Task.detached(priority: .userInitiated) {
            icons(for: urls, browser: browser, root: root, accessBookmark: accessBookmark, cacheResults: cacheResults)
        }.value
    }

    private static func resolve(root: URL, accessBookmark: Data?) -> URL? {
        guard let accessBookmark else { return root }
        var stale = false
        return try? URL(resolvingBookmarkData: accessBookmark, options: [.withSecurityScope],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    private static func profileDatabases(in folder: URL) -> [URL] {
        let fm = FileManager.default
        var candidates: [URL] = []
        if fm.fileExists(atPath: folder.appendingPathComponent("Favicons").path) { candidates.append(folder) }
        if let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            candidates += children
                .filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        var seen = Set<String>()
        return candidates.compactMap { profile -> URL? in
            let database = profile.appendingPathComponent("Favicons")
            guard seen.insert(database.path).inserted,
                  let attributes = try? fm.attributesOfItem(atPath: database.path),
                  let size = attributes[.size] as? NSNumber,
                  size.intValue > 0, size.intValue <= maxDatabaseBytes else { return nil }
            return database
        }.prefix(maxProfiles).map { $0 }
    }

    private static func stamp(of database: URL) -> FileStamp {
        let attributes = try? FileManager.default.attributesOfItem(atPath: database.path)
        return FileStamp(path: database.path,
                         modified: attributes?[.modificationDate] as? Date,
                         size: (attributes?[.size] as? NSNumber)?.intValue ?? 0)
    }

    private static func read(database: URL, urls: [String]) -> [String: Data] {
        var handle: OpaquePointer?
        let uri = "file:\(database.path(percentEncoded: true))?mode=ro&immutable=1"
        guard sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            return [:]
        }
        defer { sqlite3_close(handle) }

        var exact: OpaquePointer?
        var origin: OpaquePointer?
        guard sqlite3_prepare_v2(handle, exactQuery, -1, &exact, nil) == SQLITE_OK, let exact,
              sqlite3_prepare_v2(handle, originQuery, -1, &origin, nil) == SQLITE_OK, let origin else {
            if let exact { sqlite3_finalize(exact) }
            if let origin { sqlite3_finalize(origin) }
            return [:]
        }
        defer {
            sqlite3_finalize(exact)
            sqlite3_finalize(origin)
        }

        var icons: [String: Data] = [:]
        for url in urls {
            guard let lookup = lookupURLs(for: url) else { continue }
            let data = firstIcon(statement: exact, bindings: [lookup.exact, lookup.withoutFragment, lookup.originRoot])
                ?? firstIcon(statement: origin, bindings: [lookup.originRoot, lookup.originUpperBound])
            guard let data, let thumbnail = ChatLinkService.faviconThumbnail(data) else { continue }
            icons[url] = thumbnail
        }
        return icons
    }

    private static func lookupURLs(for raw: String) -> LookupURLs? {
        guard var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        origin.port = components.port
        origin.path = "/"
        guard let originRoot = origin.url?.absoluteString else { return nil }
        components.fragment = nil
        return LookupURLs(exact: raw,
                          withoutFragment: components.url?.absoluteString ?? raw,
                          originRoot: originRoot,
                          originUpperBound: originRoot + "\u{FFFF}")
    }

    private static func firstIcon(statement: OpaquePointer, bindings: [String]) -> Data? {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        for (index, value) in bindings.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) == SQLITE_OK else { return nil }
        }
        defer { sqlite3_reset(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, 0))
        guard count > 0, count <= maxIconBytes else { return nil }
        return Data(bytes: bytes, count: count)
    }
}
