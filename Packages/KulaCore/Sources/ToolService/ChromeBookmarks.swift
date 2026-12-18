import Foundation
import Contracts
import os

public struct ChromeBookmark: Sendable, Hashable {
    public let title: String
    public let url: URL
    public let addedAt: Date?
    public var browser: SearchBrowser = .chrome

    public init(title: String, url: URL, addedAt: Date? = nil) {
        self.title = title
        self.url = url
        self.addedAt = addedAt
    }
}

/// Local bookmark files only. Never reads history or starts the browser.
public enum ChromeBookmarkService {
    private struct FileStamp: Equatable, Sendable {
        let path: String
        let modified: Date?
        let size: Int
    }
    private struct CachedRead: Sendable {
        let stamps: [FileStamp]
        let bookmarks: [ChromeBookmark]
    }
    private static let cache = OSAllocatedUnfairLock<[String: CachedRead]>(initialState: [:])

    public enum ReadFailure: Error, Sendable, Equatable { case permissionDenied, unreadable, invalidFolder }

    public enum AccessState: String, Sendable {
        case authorized = "已授权"
        case denied = "未授权，请选择 Chrome 书签文件夹"
        case missing = "未找到 Chrome 书签目录"
        case unreadable = "无法读取 Chrome 书签目录"
        case invalidFolder = "请选择 Chrome 或 Chrome 个人资料文件夹"
    }

    private static func resolve(root: URL, accessBookmark: Data?) throws -> URL {
        guard let accessBookmark else { return root }
        var stale = false
        do {
            return try URL(resolvingBookmarkData: accessBookmark, options: [.withSecurityScope],
                           relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch { throw ReadFailure.permissionDenied }
    }

    public static func accessState(root: URL = defaultRoot, accessBookmark: Data? = nil, browser: SearchBrowser = .chrome) -> AccessState {
        do {
            let folder = try resolve(root: root, accessBookmark: accessBookmark)
            let accessed = folder.startAccessingSecurityScopedResource()
            defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
            _ = try FileManager.default.attributesOfItem(atPath: folder.path)
            _ = try read(root: folder, browser: browser)
            return .authorized
        } catch ReadFailure.permissionDenied { return .denied }
        catch ReadFailure.invalidFolder { return .invalidFolder }
        catch {
            let error = error as NSError
            if error.code == NSFileReadNoSuchFileError { return .missing }
            if error.code == NSFileReadNoPermissionError ||
                (error.domain == NSPOSIXErrorDomain && [1, 13].contains(error.code)) { return .denied }
            return .unreadable
        }
    }

    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome")
    }

    public static func load(root: URL = defaultRoot) -> [ChromeBookmark] {
        (try? read(root: root)) ?? []
    }

    public static func read(root: URL = defaultRoot, accessBookmark: Data? = nil, browser: SearchBrowser = .chrome) throws -> [ChromeBookmark] {
        let root = try resolve(root: root, accessBookmark: accessBookmark)
        let accessed = root.startAccessingSecurityScopedResource()
        defer { if accessed { root.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        func classify(_ error: Error) -> ReadFailure {
            let error = error as NSError
            if error.code == NSFileReadNoPermissionError ||
                (error.domain == NSPOSIXErrorDomain && [1, 13].contains(error.code)) { return .permissionDenied }
            return .unreadable
        }
        func profileDirectories(in folder: URL) throws -> [URL] {
            let children = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            if children.contains(where: { ["Bookmarks", "AccountBookmarks"].contains($0.lastPathComponent) }) {
                return [folder]
            }
            let profiles = children.filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
            if !profiles.isEmpty { return profiles }
            // The native picker can return the displayed Google parent folder.
            // Reading the known child still uses the selected scope and system access checks.
            if let chrome = children.first(where: { $0.lastPathComponent == "Chrome" }) {
                let chromeChildren = try fm.contentsOfDirectory(at: chrome, includingPropertiesForKeys: nil)
                let profiles = chromeChildren.filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
                if !profiles.isEmpty { return profiles }
            }
            throw ReadFailure.invalidFolder
        }
        let profiles: [URL]
        let names = browser == .safari ? ["Bookmarks.plist"] : ["Bookmarks", "AccountBookmarks"]
        do { profiles = browser == .safari ? [root] : try profileDirectories(in: root) }
        catch let failure as ReadFailure { throw failure }
        catch {
            if (error as NSError).code == NSFileReadNoSuchFileError { return [] }
            throw classify(error)
        }
        var files: [(URL, FileStamp)] = []
        for profile in profiles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(16) {
            for name in names {
                guard !Task.isCancelled else { return [] }
                let file = profile.appendingPathComponent(name)
                do {
                    let attributes = try fm.attributesOfItem(atPath: file.path)
                    guard let size = attributes[.size] as? NSNumber, size.intValue <= 8 * 1024 * 1024 else { continue }
                    let stamp = FileStamp(path: file.path, modified: attributes[.modificationDate] as? Date, size: size.intValue)
                    files.append((file, stamp))
                } catch {
                    if (error as NSError).code == NSFileReadNoSuchFileError { continue }
                    throw classify(error)
                }
            }
        }
        if files.isEmpty && browser != .chrome { throw ReadFailure.invalidFolder }
        let cacheKey = browser.rawValue + ":" + root.path
        let stamps = files.map(\.1)
        if let cached = cache.withLock({ $0[cacheKey] }), cached.stamps == stamps {
            return cached.bookmarks
        }
        var seen = Set<URL>()
        var bookmarks: [ChromeBookmark] = []
        for (file, _) in files {
            guard !Task.isCancelled else { return [] }
            let data: Data
            do {
                data = try Data(contentsOf: file)
            } catch {
                if (error as NSError).code == NSFileReadNoSuchFileError { continue }
                throw classify(error)
            }
            let decoded = browser == .safari ? try decodeSafari(data) : decode(data)
            for var bookmark in decoded where seen.insert(bookmark.url).inserted {
                bookmark.browser = browser
                bookmarks.append(bookmark)
                if bookmarks.count >= 20_000 { break }
            }
            if bookmarks.count >= 20_000 { break }
        }
        if !Task.isCancelled {
            let snapshot = CachedRead(stamps: stamps, bookmarks: bookmarks)
            cache.withLock { store in
                if store.count >= 8 { store.removeAll() }
                store[cacheKey] = snapshot
            }
        }
        return bookmarks
    }

    static func decodeSafari(_ data: Data) throws -> [ChromeBookmark] {
        guard data.count <= 8 * 1024 * 1024,
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let children = root["Children"] as? [[String: Any]] else { throw ReadFailure.unreadable }
        var pending = Array(children.prefix(40_000).reversed())
        var visited = 0
        var results: [ChromeBookmark] = []
        while let node = pending.popLast(), visited < 40_000, results.count < 20_000 {
            try Task.checkCancellation()
            visited += 1
            if node["Title"] as? String == "com.apple.ReadingList" { continue }
            if let items = node["Children"] as? [[String: Any]] {
                pending += items.prefix(40_000 - visited - pending.count).reversed()
            } else if node["WebBookmarkType"] as? String == "WebBookmarkTypeLeaf",
                      let raw = node["URLString"] as? String, let url = LauncherWebURL.parse(raw) {
                let title = (node["URIDictionary"] as? [String: Any])?["title"] as? String ?? ""
                results.append(ChromeBookmark(title: title.isEmpty ? raw : title, url: url,
                                              addedAt: node["DateAdded"] as? Date))
            }
        }
        return results
    }

    public static func decode(_ data: Data) -> [ChromeBookmark] {
        guard data.count <= 8 * 1024 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = object["roots"] as? [String: Any] else { return [] }
        var result: [ChromeBookmark] = []
        var pending = roots.keys.sorted().reversed().compactMap { roots[$0] }
        var visited = 0
        while let value = pending.popLast(), visited < 40_000, result.count < 20_000 {
            guard !Task.isCancelled else { return [] }
            visited += 1
            guard let node = value as? [String: Any] else { continue }
            if node["type"] as? String == "url", let raw = node["url"] as? String,
               let url = LauncherWebURL.parse(raw) {
                let name = node["name"] as? String ?? ""
                // Chrome stores microseconds since 1601, with zero indicating an unknown date.
                let addedAt = (node["date_added"] as? String).flatMap(Int64.init).flatMap { micros -> Date? in
                    guard micros > 0 else { return nil }
                    return Date(timeIntervalSince1970: Double(micros) / 1_000_000 - 11_644_473_600)
                }
                result.append(ChromeBookmark(title: name.isEmpty ? url.absoluteString : name, url: url, addedAt: addedAt))
            }
            if let children = node["children"] as? [Any] {
                pending.append(contentsOf: children.prefix(40_000 - visited).reversed())
            }
        }
        return result
    }
}
