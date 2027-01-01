import Foundation
import LocalStore
import SQLite3

public struct FileIndexProtection: Codable, Sendable, Equatable {
    public var indexNetworkAndRemovableDrives = false
    public var keepFilesFromRemovedVolumes = true
    public var enforceLowDiskSpaceBlock = false

    public init() {}
}

public struct FileIndexStats: Equatable, Sendable {
    public internal(set) var diskBytes: Int64 = 0
    public internal(set) var files = 0
    public internal(set) var directories = 0
    public internal(set) var symlinks = 0
    public internal(set) var invalid = 0
    public internal(set) var durationMS: Int?
    public var total: Int { files + directories + symlinks }
    public init() {}

    static func usage(in directory: URL) -> Int64 {
        let database = IndexManifest.filename
        return [LocalFileSnapshot.fileName, database, database + "-wal", database + "-shm"].reduce(0) {
            let url = directory.appendingPathComponent($1)
            return $0 + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}

public protocol FileIndexCapacityProvider: Sendable {
    func availableBytes(at directory: URL) -> Int64?
}

public struct SystemIndexCapacity: FileIndexCapacityProvider {
    public init() {}
    public func availableBytes(at directory: URL) -> Int64? {
        var url = directory
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            url.deleteLastPathComponent()
        }
        url.removeAllCachedResourceValues()
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return [values?.volumeAvailableCapacityForImportantUsage, values?.volumeAvailableCapacity.map(Int64.init)]
            .compactMap { $0 }.min()
    }
}

final class IndexWriteBudget {
    let directory: URL
    let provider: (any FileIndexCapacityProvider)?
    private(set) var full = false

    init(directory: URL, provider: (any FileIndexCapacityProvider)?) {
        self.directory = directory
        self.provider = provider
    }

    func permits(_ bytes: Int) -> Bool {
        guard let provider else { return true }
        full = (provider.availableBytes(at: directory) ?? 0) < Int64(bytes) + 16 * 1024 * 1024
        return !full
    }

    static func isFull(_ error: Error) -> Bool {
        if let sql = error as? SQLiteError { return sql.code & 0xff == SQLITE_FULL }
        let ns = error as NSError
        return (ns.domain == NSPOSIXErrorDomain && ns.code == ENOSPC)
            || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.userInfo[NSUnderlyingErrorKey] as? Error).map(isFull) == true
    }

    func failed(_ error: Error) { full = Self.isFull(error) }
}

struct IndexVolumes: Equatable, Sendable {
    var mounted: Set<String>
    var offline: Set<String> = []

    static func restricted(local: Bool?, internalDrive: Bool?, removable: Bool?, ejectable: Bool?,
                           remount: URL?, format: String) -> Bool {
        local == false || internalDrive == false || removable == true || ejectable == true || remount != nil
            || ["fuse", "webdav", "smb", "nfs", "afp", "disk image", "virtio", "autofs"].contains {
                format.lowercased().contains($0)
            }
    }

    static func current(scopes: [URL]) -> Set<String> {
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsInternalKey, .volumeIsRemovableKey,
            .volumeIsEjectableKey, .volumeURLForRemountingKey, .volumeLocalizedFormatDescriptionKey]
        let roots = scopes.map { $0.standardizedFileURL.path }
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []
        var paths = Set<String>()
        for url in urls {
            let path = url.path
            guard path != "/", path != "/System/Volumes/Data",
                  roots.contains(where: { contains(path, $0) || contains($0, path) }) else { continue }
            guard let v = try? url.resourceValues(forKeys: keys) else { paths.insert(path); continue }
            if restricted(local: v.volumeIsLocal, internalDrive: v.volumeIsInternal, removable: v.volumeIsRemovable,
                          ejectable: v.volumeIsEjectable, remount: v.volumeURLForRemounting,
                          format: v.volumeLocalizedFormatDescription ?? "") || v.volumeIsInternal == nil {
                paths.insert(path)
            }
        }
        return paths
    }

    static func contains(_ root: String, _ path: String) -> Bool {
        LocalFileCrawlPolicy.isAncestor(root, of: path)
    }

    func isOffline(_ path: String) -> Bool { offline.contains { Self.contains($0, path) } }
    func isExternal(_ path: String) -> Bool { mounted.contains { Self.contains($0, path) } }
}

// Keep metadata for the currently installed generation until the atomic mmap rename succeeds.
// A cancelled build or failed rename can never associate its volumes or timing with an older index.
struct IndexManifest: Codable {
    static let filename = "file-index.sqlite"
    let volumes: Set<String>
    let durationMS: Int

    static func read(in directory: URL, snapshot: LocalFileSnapshot) -> Self? {
        let path = directory.appendingPathComponent(filename).path
        guard FileManager.default.fileExists(atPath: path),
              let db = try? Database(path: path),
              let data = try? db.query("SELECT payload FROM builds WHERE stamp = ? LIMIT 1",
                                       [snapshot.builtAt.timeIntervalSinceReferenceDate]).first?.data("payload") else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(in directory: URL, stamp: Date, previous: Date?) throws {
        let db = try Database(path: directory.appendingPathComponent(Self.filename).path)
        try db.transaction {
            try db.execute("CREATE TABLE IF NOT EXISTS builds(stamp REAL PRIMARY KEY, payload BLOB NOT NULL)")
            try db.run("DELETE FROM builds WHERE stamp IS NOT ?", [previous?.timeIntervalSinceReferenceDate])
            try db.run("INSERT OR REPLACE INTO builds VALUES (?, ?)",
                       [stamp.timeIntervalSinceReferenceDate, try JSONEncoder().encode(self)])
        }
    }
}
