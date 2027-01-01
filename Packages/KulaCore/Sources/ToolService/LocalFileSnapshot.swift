import Contracts
import CoreServices
import Darwin
import Foundation

/// 64-bit character signature bitmask for fast O(1) filename pre-filtering before string comparison.
enum LocalFileNameMask {
    static let digits: UInt64 = 0x3ff << 26
    static let nonASCIIBit: UInt64 = 1 << 62

    @inline(__always)
    static func bit(for byte: UInt8) -> UInt64 {
        switch byte {
        case 0x61...0x7A: return 1 << UInt64(byte - 0x61)
        case 0x41...0x5A: return 1 << UInt64(byte - 0x41)
        case 0x30...0x39: return 1 << UInt64(26 + (byte - 0x30))
        case 0x2E: return 1 << 36 // .
        case 0x5F: return 1 << 37 // _
        case 0x2D: return 1 << 38 // -
        case 0x20: return 1 << 39 // space
        case 0x80...: return nonASCIIBit
        default: return 0
        }
    }

    static func compute(_ utf8: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var raw: UInt64 = 0
        for b in utf8 { raw |= bit(for: b) }
        guard (raw & nonASCIIBit) != 0 else { return raw }
        let text = String(decoding: utf8, as: UTF8.self)
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        for b in folded.utf8 { raw |= bit(for: b) }
        return raw
    }

    static func compute(_ string: String) -> UInt64 {
        var str = string
        return str.withUTF8 { compute($0) }
    }
}

/// Prepared on the utility queue. Ask the shared matcher which ASCII letters
/// can start a segment, including alternate readings and embedded ASCII runs.
/// Keeping this in memory leaves the mmap format independent of OS ICU data.
struct FilePinyin: Sendable {
    let candidate: PinyinCandidate
    let initials: UInt64

    init?(_ name: String) {
        guard let candidate = PinyinCandidate(name) else { return nil }
        self.candidate = candidate
        var mask: UInt64 = 0
        for byte in UInt8(ascii: "a")...UInt8(ascii: "z") {
            if PinyinMatcher.matches(queryBytes: [byte], in: candidate) {
                mask |= LocalFileNameMask.bit(for: byte)
            }
        }
        initials = mask
    }

    func score(_ query: [UInt8], variant: PinyinCandidate? = nil) -> Double? {
        guard let first = query.first,
              first < UInt8(ascii: "a") || initials & LocalFileNameMask.bit(for: first) != 0,
              let score = PinyinMatcher.score(queryBytes: query, in: variant ?? candidate) else { return nil }
        return min(0.88, score * 0.9)
    }
}

/// Numeric variants (for example numbered scans) have identical Pinyin
/// matches for letter-only queries. Score them once without losing any rows.
/// Queries containing digits use the original, unmodified candidate.
struct SnapshotPinyin: Sendable {
    struct Family: Sendable {
        let representative: Int
        let pinyin: FilePinyin
    }

    private(set) var families: [Family] = []
    private(set) var familyIDs: [Int32] = []
    private(set) var numbered: [Int: PinyinCandidate] = [:]

    init(_ snapshot: LocalFileSnapshot, progress: (Double) -> Void = { _ in }) {
        var ids: [String: Int32] = [:]
        for id in 0..<snapshot.uniqueNameCount {
            if id.isMultiple(of: 512) {
                if Task.isCancelled { return }
                progress(Double(id) / Double(snapshot.uniqueNameCount))
            }
            guard snapshot.nameMasks[id] & LocalFileNameMask.nonASCIIBit != 0 else { continue }
            if Task.isCancelled { return }
            let utf8 = snapshot.nameUTF8(forNameID: id)
            let name = String(decoding: utf8, as: UTF8.self)
            guard PinyinMatcher.containsHan(name) else { continue }
            if familyIDs.isEmpty { familyIDs = Array(repeating: -1, count: snapshot.uniqueNameCount) }
            let hasDigits = snapshot.nameMasks[id] & LocalFileNameMask.digits != 0
            var key = name
            if hasDigits {
                var bytes: [UInt8] = []
                bytes.reserveCapacity(utf8.count)
                for byte in utf8 {
                    if (48...57).contains(byte) {
                        if bytes.last != 48 { bytes.append(48) }
                    } else {
                        bytes.append(byte)
                    }
                }
                key = String(decoding: bytes, as: UTF8.self)
            }
            if let existing = ids[key] {
                familyIDs[id] = existing
                numbered[id] = PinyinCandidate(name)
            } else if let prepared = FilePinyin(name) {
                let family = Int32(families.count)
                if hasDigits { ids[key] = family }
                familyIDs[id] = family
                families.append(Family(representative: id, pinyin: prepared))
            }
        }
    }
}

/// Immutable crawl configuration determining roots, ignored directories, package leaf rules, and TCC safety.
package struct LocalFileCrawlPolicy: Sendable, Equatable {
    /// Bundles treated as single openable leaf items rather than traversed for internal resources.
    static let packageExtensions: Set<String> = [
        "app", "framework", "xcodeproj", "xcworkspace", "playground",
        "photoslibrary", "bundle", "plugin", "xcassets", "kext",
        "qlgenerator", "mdimporter", "prefpane"
    ]

    /// macOS TCC-gated user folders skipped when Full Disk Access has not been granted yet,
    /// ensuring background indexing never triggers unsolicited system permission dialogs.
    private static let tccProtectedHomeSubfolders: Set<String> = [
        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Library"
    ]

    let configuredScopes: [URL]
    let configuredExclusions: [String]
    let protection: FileIndexProtection
    let volumes: IndexVolumes

    func blocked(_ path: String) -> Bool {
        volumes.isOffline(path) || (!protection.indexNetworkAndRemovableDrives && volumes.isExternal(path))
    }

    package let roots: [String]
    let exclusions: LauncherFileExclusions
    let allowProtectedFolders: Bool
    let respectGitignore: Bool
    let coversAllConfiguredScopes: Bool
    let homePath: String
    let protectedPaths: Set<String>
    private let ignoredEventSegments: Set<Substring>
    package let configFingerprint: UInt64

    package init(scopes: [URL], excluded: [String], allowProtectedFolders: Bool,
         respectGitignore: Bool = true,
         protection: FileIndexProtection = .init(),
         mounted: Set<String> = [], offline: Set<String> = [],
         homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let resolvedHome = Self.canonicalPath(homeDirectory.path) ?? homeDirectory.standardizedFileURL.path
        configuredScopes = scopes
        configuredExclusions = excluded
        self.protection = protection
        volumes = IndexVolumes(mounted: mounted, offline: offline)
        self.homePath = resolvedHome
        self.allowProtectedFolders = allowProtectedFolders
        self.respectGitignore = respectGitignore

        var protected = Set<String>()
        if !allowProtectedFolders {
            for sub in Self.tccProtectedHomeSubfolders {
                let candidate = resolvedHome == "/" ? "/\(sub)" : "\(resolvedHome)/\(sub)"
                protected.insert(candidate)
                if let real = Self.canonicalPath(candidate) { protected.insert(real) }
            }
            protected.insert("/Library")
            protected.insert("/private/var/folders")
        }
        self.protectedPaths = protected

        var effectiveExcluded = excluded
        effectiveExcluded.append("Library")
        effectiveExcluded.append(".Trash")
        let compiledExclusions = LauncherFileExclusions(effectiveExcluded, homeDirectoryPath: resolvedHome)
        self.exclusions = compiledExclusions
        ignoredEventSegments = Set(compiledExclusions.excludedNames
            .union(compiledExclusions.excludedDirectoryNames).map { $0[...] })

        var candidateRoots: [String] = []
        var seenRoots = Set<String>()
        for url in scopes {
            let path = url.standardizedFileURL.path
            let detached = offline.contains { Self.isAncestor($0, of: path) }
            let restricted = mounted.contains { Self.isAncestor($0, of: path) }
            guard let real = detached || restricted ? path : Self.canonicalPath(path) else { continue }
            guard !Self.isPathExcluded(real, exclusions: compiledExclusions, protectedPaths: protected, isDirectory: true) else {
                continue
            }
            if seenRoots.insert(real).inserted {
                candidateRoots.append(real)
            }
        }
        // Fold child scopes that already lie inside a broader configured root.
        let finalRoots = candidateRoots.filter { candidate in
            !candidateRoots.contains { other in
                other != candidate && Self.isAncestor(other, of: candidate)
            }
        }
        self.roots = finalRoots
        self.coversAllConfiguredScopes = allowProtectedFolders || !protected.contains { prot in
            finalRoots.contains { Self.isAncestor($0, of: prot) }
        }

        self.configFingerprint = Self.computeFingerprint(
            roots: self.roots,
            patterns: compiledExclusions.normalizedPatterns + mounted.sorted().map { "mounted:" + $0 }
                + offline.sorted().map { "offline:" + $0 }
                + ["external:\(protection.indexNetworkAndRemovableDrives)", "keep:\(protection.keepFilesFromRemovedVolumes)"],
            allowProtectedFolders: allowProtectedFolders,
            respectGitignore: respectGitignore
        )
    }

    package static func canonicalPath(_ rawPath: String) -> String? {
        guard let ptr = realpath(rawPath, nil) else { return nil }
        defer { free(ptr) }
        let str = String(cString: ptr)
        return str.count > 1 && str.hasSuffix("/") ? String(str.dropLast()) : str
    }

    static func isAncestor(_ ancestor: String, of path: String) -> Bool {
        if ancestor == "/" { return path.hasPrefix("/") }
        return path == ancestor || path.hasPrefix(ancestor + "/")
    }

    package func containsInScope(_ path: String) -> Bool {
        roots.contains { Self.isAncestor($0, of: path) }
    }

    func shouldExclude(name: String, fullPath: String, isDirectory: Bool) -> Bool {
        if name.isEmpty || name.hasPrefix(".") { return true }
        if isDirectory && protectedPaths.contains(fullPath) { return true }
        return exclusions.shouldExcludeChild(name: name, fullPath: fullPath, isDirectory: isDirectory)
    }

    /// FSEvents only accepts literal paths. Give the two busiest home subtrees
    /// priority, followed by explicit paths, protected folders and root-level names.
    var watcherExclusions: [String] {
        var result: [String] = []
        func add(_ path: String) {
            guard result.count < LocalDirectoryWatcher.exclusionLimit,
                  containsInScope(path), !roots.contains(path),
                  !result.contains(where: { Self.isAncestor($0, of: path) }) else { return }
            result.append(path)
        }
        for path in volumes.mounted.sorted() where blocked(path) { add(path) }
        for name in ["Library", ".Trash"] { add(LocalFileCrawler.joinPath(homePath, name)) }
        for entry in exclusions.absolutePrefixes { add(entry.prefix) }
        // Prefer frequent writers over alphabetically early names. Only add
        // configurable build folders when the crawler would also prune them.
        for name in [".cache", ".git", ".build", "build", "DerivedData", "node_modules"]
            where name.hasPrefix(".") || ignoredEventSegments.contains(name[...]) {
            for root in roots { add(LocalFileCrawler.joinPath(root, name)) }
        }
        for path in protectedPaths.sorted() { add(path) }
        for name in exclusions.excludedNames.union(exclusions.excludedDirectoryNames).sorted() {
            for root in roots { add(LocalFileCrawler.joinPath(root, name)) }
        }
        return result
    }

    /// Purely lexical. Do not stat or resolve a noisy event before rejecting it.
    func excludesEventPath(_ path: String) -> Bool {
        if blocked(path) { return true }
        // One pass, constant-time set lookup per component. Reject these
        // before any split, wildcard evaluation, realpath or parent fallback.
        var rest = path[...]
        while !rest.isEmpty {
            if rest.first == "." { return true }
            let end = rest.firstIndex(of: "/") ?? rest.endIndex
            if ignoredEventSegments.contains(rest[..<end]) { return true }
            if end == rest.endIndex { break }
            rest = rest[rest.index(after: end)...]
        }
        if protectedPaths.contains(where: { Self.isAncestor($0, of: path) }) { return true }
        guard !exclusions.singleSegmentGlobs.isEmpty || !exclusions.complexPathGlobs.isEmpty
                || !exclusions.absolutePrefixes.isEmpty else { return false }
        return exclusions.contains(path, isDirectory: true)
    }

    package func isPathAllowed(_ fullPath: String, isDirectory: Bool? = nil) -> Bool {
        allowedParentStack(for: fullPath, isDirectory: isDirectory) != nil
    }

    func allowedParentStack(for fullPath: String, isDirectory: Bool? = nil,
                            batch: GitignoreStack.Batch? = nil) -> GitignoreStack? {
        guard !blocked(fullPath), let root = roots.first(where: { Self.isAncestor($0, of: fullPath) }),
              !Self.isPathExcluded(fullPath, exclusions: exclusions, protectedPaths: protectedPaths,
                                   isDirectory: isDirectory) else { return nil }
        guard respectGitignore else { return .empty }
        return GitignoreStack.allowedParentStack(for: fullPath, boundaryRoot: root, isDirectory: isDirectory, batch: batch)
    }

    package static func isPackageName(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ext = name[name.index(after: dot)...].lowercased()
        return packageExtensions.contains(ext)
    }

    /// Priority tier: 2 = user workspace/home top area, 1 = normal user folder, 0 = deep/system path.
    func priorityTier(for path: String, depth: Int) -> UInt8 {
        if path.hasPrefix(homePath == "/" ? "/" : homePath + "/") || path == homePath {
            return depth <= 3 ? 2 : 1
        }
        return 0
    }

    private static func isPathExcluded(
        _ path: String,
        exclusions: LauncherFileExclusions,
        protectedPaths: Set<String>,
        isDirectory: Bool? = nil
    ) -> Bool {
        if protectedPaths.contains(where: { isAncestor($0, of: path) }) { return true }
        for segment in path.split(separator: "/") {
            if segment.hasPrefix(".") { return true }
        }
        return exclusions.contains(path, isDirectory: isDirectory)
    }

    private static func computeFingerprint(
        roots: [String],
        patterns: [String],
        allowProtectedFolders: Bool,
        respectGitignore: Bool
    ) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ text: String) {
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash &*= 0x0100_0000_01b3
            }
            hash ^= 0xff
            hash &*= 0x0100_0000_01b3
        }
        mix("v2")
        mix(allowProtectedFolders ? "fda:1" : "fda:0")
        mix(respectGitignore ? "gi:1" : "gi:0")
        for r in roots { mix("r:" + r) }
        for p in patterns { mix("p:" + p) }
        return hash
    }
}

/// Fast POSIX `getattrlistbulk` directory reader and BFS snapshot builder.
enum LocalFileCrawler {
    struct DiskChild: Sendable, Equatable {
        let name: String
        let isDirectory: Bool
        let isTraverseableDirectory: Bool
        let mtime: UInt32
        var isSymlink = false
    }

    private static let bulkBufferSize = 128 * 1024

    private static let attrRequest: attrlist = {
        var req = attrlist()
        req.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        req.commonattr =
            attrgroup_t(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_NAME)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_ERROR)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_OBJTYPE)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_MODTIME)
        req.dirattr = attrgroup_t(truncatingIfNeeded: ATTR_DIR_MOUNTSTATUS)
        return req
    }()

    static func joinPath(_ parent: String, _ name: String) -> String {
        parent == "/" ? "/" + name : parent + "/" + name
    }

    /// Prevents macOS from downloading iCloud Drive dataless placeholders while listing metadata.
    private static func withoutMaterializingDataless<T>(_ body: () -> T) -> T {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let prev = getiopolicy_np(type, IOPOL_SCOPE_THREAD)
        _ = setiopolicy_np(type, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if prev >= 0 { _ = setiopolicy_np(type, IOPOL_SCOPE_THREAD, prev) }
        }
        return body()
    }

    /// Lists non-excluded immediate children of `directoryPath` sorted by UTF-8 name, or `nil` if unreadable.
    static func listImmediateChildren(
        of directoryPath: String,
        policy: LocalFileCrawlPolicy,
        scratchBuffer: UnsafeMutableRawBufferPointer? = nil
    ) -> [DiskChild]? {
        listImmediateChildrenWithIgnoreStack(
            of: directoryPath,
            policy: policy,
            parentIgnoreStack: nil,
            scratchBuffer: scratchBuffer
        )?.children
    }

    static func listImmediateChildrenWithIgnoreStack(
        of directoryPath: String,
        policy: LocalFileCrawlPolicy,
        parentIgnoreStack: GitignoreStack?,
        scratchBuffer: UnsafeMutableRawBufferPointer? = nil,
        sorted: Bool = true
    ) -> (children: [DiskChild], ignoreStack: GitignoreStack)? {
        guard !policy.blocked(directoryPath) else { return nil }
        let owned = scratchBuffer == nil
        let buffer = scratchBuffer ?? UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
        defer { if owned { buffer.deallocate() } }

        return withoutMaterializingDataless {
            let fd = open(directoryPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }

            var req = attrRequest
            var children: [DiskChild] = []
            var hasGitDir = false
            var hasGitFile = false
            var hasGitignore = false
            var hasIgnore = false

            while true {
                guard !Task.isCancelled else { return nil }
                let count = getattrlistbulk(fd, &req, buffer.baseAddress!, buffer.count, 0)
                if count < 0, errno == EINTR { continue }
                // Some FUSE and network servers lack bulk attributes. Keep O_NOFOLLOW
                // and read names relative to this same directory descriptor.
                if count < 0 && (errno == ENOTSUP || errno == EINVAL) && policy.protection.indexNetworkAndRemovableDrives {
                    let copy = dup(fd)
                    guard copy >= 0 else { return nil }
                    guard let stream = fdopendir(copy) else { close(copy); return nil }
                    defer { closedir(stream) }
                    children.removeAll()
                    rewinddir(stream)
                    while true {
                        errno = 0
                        guard let entry = readdir(stream) else {
                            if errno != 0 { return nil }
                            break
                        }
                        guard !Task.isCancelled else { return nil }
                        let name = withUnsafeBytes(of: entry.pointee.d_name) {
                            String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                        }
                        var info = stat()
                        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                        let kind = info.st_mode & S_IFMT
                        let dir = kind == S_IFDIR
                        guard dir || kind == S_IFREG || kind == S_IFLNK else { continue }
                        if name == ".git" { hasGitDir = dir; hasGitFile = !dir }
                        if name == ".gitignore" { hasGitignore = true }
                        if name == ".ignore" { hasIgnore = true }
                        let path = joinPath(directoryPath, name)
                        guard !policy.blocked(path), !policy.shouldExclude(name: name, fullPath: path, isDirectory: dir) else { continue }
                        children.append(DiskChild(name: name, isDirectory: dir,
                            isTraverseableDirectory: dir && !LocalFileCrawlPolicy.isPackageName(name),
                            mtime: UInt32(clamping: info.st_mtimespec.tv_sec), isSymlink: kind == S_IFLNK))
                    }
                    break
                }
                guard count >= 0 else { return nil }
                if count == 0 { break }

                var cursor = UnsafeRawPointer(buffer.baseAddress!)
                let endPtr = cursor + buffer.count
                for _ in 0..<count {
                    guard cursor + 4 + MemoryLayout<attribute_set_t>.size <= endPtr else { break }
                    let recordLen = Int(cursor.loadUnaligned(as: UInt32.self))
                    guard recordLen > 0, cursor + recordLen <= endPtr else { break }
                    defer { cursor += recordLen }

                    let returned = cursor.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
                    var field = cursor + 4 + MemoryLayout<attribute_set_t>.size

                    if (returned.commonattr & attrgroup_t(truncatingIfNeeded: ATTR_CMN_ERROR)) != 0 {
                        let err = field.loadUnaligned(as: UInt32.self)
                        field += MemoryLayout<UInt32>.size
                        if err != 0 { continue }
                    }
                    guard (returned.commonattr & attrgroup_t(truncatingIfNeeded: ATTR_CMN_NAME)) != 0 else {
                        continue
                    }
                    let nameRef = field.loadUnaligned(as: attrreference_t.self)
                    let nameByteLen = Int(nameRef.attr_length) - 1
                    let namePtr = field + Int(nameRef.attr_dataoffset)
                    field += MemoryLayout<attrreference_t>.size
                    guard nameByteLen > 0, namePtr + nameByteLen <= cursor + recordLen else { continue }

                    var objType: UInt32 = 0
                    if (returned.commonattr & attrgroup_t(truncatingIfNeeded: ATTR_CMN_OBJTYPE)) != 0 {
                        objType = field.loadUnaligned(as: UInt32.self)
                        field += MemoryLayout<UInt32>.size
                    }

                    // Fast leading-dot check before allocating a Swift String, recording `.git`, `.gitignore`, and `.ignore` in-flight.
                    if namePtr.load(as: UInt8.self) == 0x2E {
                        if policy.respectGitignore {
                            if nameByteLen == 4, memcmp(namePtr, ".git", 4) == 0 {
                                if objType == 2 { hasGitDir = true } else if objType == 1 { hasGitFile = true }
                            } else if nameByteLen == 10, objType == 1, memcmp(namePtr, ".gitignore", 10) == 0 {
                                hasGitignore = true
                            } else if nameByteLen == 7, objType == 1, memcmp(namePtr, ".ignore", 7) == 0 {
                                hasIgnore = true
                            }
                        }
                        continue
                    }

                    var mtimeSec: Int = 0
                    if (returned.commonattr & attrgroup_t(truncatingIfNeeded: ATTR_CMN_MODTIME)) != 0 {
                        mtimeSec = field.loadUnaligned(as: timespec.self).tv_sec
                        field += MemoryLayout<timespec>.size
                    }
                    var mountStatus: UInt32 = 0
                    if (returned.dirattr & attrgroup_t(truncatingIfNeeded: ATTR_DIR_MOUNTSTATUS)) != 0 {
                        mountStatus = field.loadUnaligned(as: UInt32.self)
                    }

                    // Links are searchable leaves. Never follow them during traversal.
                    let isDir = objType == 2
                    guard isDir || objType == 1 || objType == 5 else { continue }
                    let mount = isDir && (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0
                    if mount && !policy.protection.indexNetworkAndRemovableDrives { continue }
                    let rawSlice = UnsafeRawBufferPointer(start: namePtr, count: nameByteLen)
                    let name = String(decoding: rawSlice, as: UTF8.self)
                    let fullPath = joinPath(directoryPath, name)
                    if isDir && (policy.blocked(fullPath) || (mount && fullPath.hasPrefix("/System/Volumes/"))) { continue }
                    if policy.shouldExclude(name: name, fullPath: fullPath, isDirectory: isDir) {
                        continue
                    }
                    let isPackage = isDir && LocalFileCrawlPolicy.isPackageName(name)
                    let clampedMtime = UInt32(clamping: max(0, mtimeSec))
                    children.append(DiskChild(
                        name: name,
                        isDirectory: isDir,
                        isTraverseableDirectory: isDir && !isPackage,
                        mtime: clampedMtime, isSymlink: objType == 5
                    ))
                }
            }

            let activeStack: GitignoreStack
            if policy.respectGitignore {
                let baseStack = parentIgnoreStack ?? GitignoreStack.ancestorStack(above: directoryPath)
                activeStack = baseStack.appendingDirectory(
                    directoryPath,
                    hasGitDirectory: hasGitDir,
                    hasGitFile: hasGitFile,
                    hasGitignore: hasGitignore,
                    hasIgnore: hasIgnore
                )
                if !activeStack.layers.isEmpty && !children.isEmpty {
                    children.removeAll { child in
                        let fullPath = joinPath(directoryPath, child.name)
                        return activeStack.isExcluded(name: child.name[...], fullPath: fullPath, isDirectory: child.isDirectory)
                    }
                }
            } else {
                activeStack = .empty
            }

            if sorted && children.count > 1 {
                children.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
            }
            return (children, activeStack)
        }
    }

    /// Crawls `policy.roots` in breadth-first order and writes an atomic `LocalFileSnapshot` binary file.
    static func buildSnapshotFile(policy: LocalFileCrawlPolicy, outputURL: URL,
                                  budget: IndexWriteBudget? = nil,
                                  retained: (String) -> [DiskChild] = { _ in [] },
                                  scanned: (Int) -> Void = { _ in }) -> Bool {
        guard !Task.isCancelled else { return false }
        let startEventID = FSEventsGetCurrentEventId()
        let builtAt = Date().timeIntervalSinceReferenceDate

        struct RawEntry {
            var parentIndex: UInt32
            var nameAndFlags: UInt32
            var mtime: UInt32
            var childStart: UInt32
            var childCount: UInt32
            var tier: UInt8
        }

        var nameToID: [String: UInt32] = [:]
        var uniqueMasks: [UInt64] = []
        var nameOffsets: [UInt32] = [0]
        var nameBytes: [UInt8] = []

        func internName(_ name: String) -> UInt32 {
            if let existing = nameToID[name] { return existing }
            let id = UInt32(uniqueMasks.count)
            nameToID[name] = id
            uniqueMasks.append(LocalFileNameMask.compute(name))
            nameBytes.append(contentsOf: name.utf8)
            nameOffsets.append(UInt32(nameBytes.count))
            return id
        }

        var entries: [RawEntry] = []
        entries.reserveCapacity(32_768)

        // Queue holds `(entryIndex, fullPath, depth, parentIgnoreStack)` of traverseable directories to expand in BFS order.
        var queue: [(index: Int, path: String, depth: Int, ignoreStack: GitignoreStack)] = []
        queue.reserveCapacity(4_096)

        for root in policy.roots {
            let rootName = (root as NSString).lastPathComponent
            let nid = internName(rootName)
            let flags = nid | (1 << 30) | (1 << 31)
            let idx = entries.count
            entries.append(RawEntry(
                parentIndex: UInt32.max,
                nameAndFlags: flags,
                mtime: 0,
                childStart: 0,
                childCount: 0,
                tier: policy.priorityTier(for: root, depth: 0)
            ))
            if policy.blocked(root) && !policy.volumes.isOffline(root) { continue }
            let parentStack = policy.respectGitignore && !policy.blocked(root) ? GitignoreStack.ancestorStack(above: root) : .empty
            queue.append((idx, root, 0, parentStack))
        }

        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bulkBufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var head = 0
        while head < queue.count {
            if (head & 63) == 0, Task.isCancelled { return false }
            let current = queue[head]
            head += 1

            let listed = listImmediateChildrenWithIgnoreStack(
                of: current.path, policy: policy, parentIgnoreStack: current.ignoreStack, scratchBuffer: buffer
            )
            var children = listed?.children ?? []
            if policy.protection.keepFilesFromRemovedVolumes && !policy.volumes.offline.isEmpty {
                let saved = retained(current.path)
                if !saved.isEmpty {
                    children += saved
                    children.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
                }
            }
            guard !children.isEmpty else { continue }
            // Cap to 30-bit nameID / 32-bit entry count safety bounds.
            guard entries.count + children.count < 50_000_000, uniqueMasks.count + children.count < (1 << 29) else {
                break
            }

            let startIdx = entries.count
            entries[current.index].childStart = UInt32(startIdx)
            entries[current.index].childCount = UInt32(children.count)

            let childDepth = current.depth + 1
            for (offset, child) in children.enumerated() {
                let childPath = joinPath(current.path, child.name)
                let nid = internName(child.name)
                var flags = nid
                if child.isSymlink { flags |= (1 << 29) }
                if child.isDirectory { flags |= (1 << 30) }
                if child.isTraverseableDirectory { flags |= (1 << 31) }
                let entryIndex = startIdx + offset
                let count = entryIndex - policy.roots.count
                if count > 0 && count.isMultiple(of: 256) {
                    if count.isMultiple(of: 4096), budget?.permits(entries.count * 40 + nameBytes.count) == false { return false }
                    scanned(count)
                    guard !Task.isCancelled else { return false }
                }
                entries.append(RawEntry(
                    parentIndex: UInt32(current.index),
                    nameAndFlags: flags,
                    mtime: child.mtime,
                    childStart: 0,
                    childCount: 0,
                    tier: policy.priorityTier(for: childPath, depth: childDepth)
                ))
                if child.isTraverseableDirectory {
                    queue.append((entryIndex, childPath, childDepth, listed?.ignoreStack ?? .empty))
                }
            }
        }

        guard !Task.isCancelled else { return false }
        scanned(entries.count - policy.roots.count)
        return LocalFileSnapshot.write(
            to: outputURL, budget: budget,
            configFingerprint: policy.configFingerprint,
            allowProtectedFolders: policy.coversAllConfiguredScopes,
            eventID: startEventID,
            builtAt: builtAt,
            roots: policy.roots,
            uniqueMasks: uniqueMasks,
            nameOffsets: nameOffsets,
            nameBytes: nameBytes,
            parentIndex: entries.map(\.parentIndex),
            nameAndFlags: entries.map(\.nameAndFlags),
            mtime: entries.map(\.mtime),
            childStart: entries.map(\.childStart),
            childCount: entries.map(\.childCount),
            tiers: entries.map(\.tier)
        )
    }
}

/// Read-only memory-mapped (`mmap`) binary file index snapshot (~28–32 bytes per entry, zero dirty RAM).
final class LocalFileSnapshot: @unchecked Sendable {
    static let fileName = "file-index-v1.bin"
    private static let magic: UInt64 = 0x4946_5341_594B_5341 // "ASKYASFI"
    private static let formatVersion: UInt32 = 1
    private static let headerSize = 64

    let configFingerprint: UInt64
    let includesProtectedFolders: Bool
    let eventID: FSEventStreamEventId
    let builtAt: Date
    let roots: [String]
    let rootCount: Int
    let entryCount: Int
    let uniqueNameCount: Int

    let nameMasks: UnsafeBufferPointer<UInt64>
    let nameOffsets: UnsafeBufferPointer<UInt32>
    let parentIndex: UnsafeBufferPointer<UInt32>
    let nameAndFlags: UnsafeBufferPointer<UInt32>
    let mtime: UnsafeBufferPointer<UInt32>
    let childStart: UnsafeBufferPointer<UInt32>
    let childCount: UnsafeBufferPointer<UInt32>
    let tiers: UnsafeBufferPointer<UInt8>
    let nameBytes: UnsafeBufferPointer<UInt8>

    private let mappedPtr: UnsafeMutableRawPointer
    private let mappedLength: Int

    private static func align8(_ value: Int) -> Int {
        (value + 7) & ~7
    }

    init?(contentsOf url: URL) {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= Self.headerSize else { return nil }
        let fileSize = Int(st.st_size)

        guard let ptr = mmap(nil, fileSize, PROT_READ, MAP_PRIVATE, fd, 0),
              ptr != MAP_FAILED else {
            return nil
        }

        let raw = UnsafeRawPointer(ptr)
        let magic = raw.load(fromByteOffset: 0, as: UInt64.self)
        let version = raw.load(fromByteOffset: 8, as: UInt32.self)
        let flags = raw.load(fromByteOffset: 12, as: UInt32.self)
        let fingerprint = raw.load(fromByteOffset: 16, as: UInt64.self)
        let eventID = raw.load(fromByteOffset: 24, as: UInt64.self)
        let builtAtSeconds = raw.load(fromByteOffset: 32, as: Double.self)
        let rootCount = Int(raw.load(fromByteOffset: 40, as: UInt32.self))
        let entryCount = Int(raw.load(fromByteOffset: 44, as: UInt32.self))
        let uniqueNameCount = Int(raw.load(fromByteOffset: 48, as: UInt32.self))
        let nameBytesLen = Int(raw.load(fromByteOffset: 52, as: UInt32.self))
        let rootBytesLen = Int(raw.load(fromByteOffset: 56, as: UInt32.self))

        guard magic == Self.magic,
              version == Self.formatVersion,
              rootCount <= entryCount,
              entryCount <= 50_000_000,
              uniqueNameCount <= (1 << 29),
              nameBytesLen >= 0,
              rootBytesLen >= 0 else {
            munmap(ptr, fileSize)
            return nil
        }

        var cursor = Self.headerSize
        func slice<T>(_ type: T.Type, count: Int) -> UnsafeBufferPointer<T>? {
            cursor = Self.align8(cursor)
            let byteLen = count * MemoryLayout<T>.stride
            guard byteLen >= 0, cursor + byteLen <= fileSize else { return nil }
            let typed = (raw + cursor).assumingMemoryBound(to: T.self)
            cursor += byteLen
            return UnsafeBufferPointer(start: typed, count: count)
        }

        guard let masks = slice(UInt64.self, count: uniqueNameCount),
              let offsets = slice(UInt32.self, count: uniqueNameCount + 1),
              let parents = slice(UInt32.self, count: entryCount),
              let flagsBuf = slice(UInt32.self, count: entryCount),
              let mtimes = slice(UInt32.self, count: entryCount),
              let starts = slice(UInt32.self, count: entryCount),
              let counts = slice(UInt32.self, count: entryCount),
              let tiersBuf = slice(UInt8.self, count: entryCount),
              let rootsRaw = slice(UInt8.self, count: rootBytesLen),
              let namesRaw = slice(UInt8.self, count: nameBytesLen) else {
            munmap(ptr, fileSize)
            return nil
        }

        let rootsText = String(decoding: rootsRaw, as: UTF8.self)
        let parsedRoots = rootBytesLen == 0 ? [] : rootsText.components(separatedBy: "\0")
        guard parsedRoots.count == rootCount,
              offsets.first == 0, offsets.last == UInt32(nameBytesLen) else {
            munmap(ptr, fileSize)
            return nil
        }

        // The last offset bounds the entire monotone table. BFS parents must
        // precede their children, so corrupt cycles cannot reach path traversal.
        for id in 0..<uniqueNameCount where offsets[id] > offsets[id + 1] {
            munmap(ptr, fileSize)
            return nil
        }
        for row in 0..<entryCount {
            let parent = parents[row]
            guard Int(flagsBuf[row] & 0x1FFF_FFFF) < uniqueNameCount,
                  row < rootCount ? parent == UInt32.max : parent < UInt32(row),
                  counts[row] == 0 || (starts[row] >= UInt32(max(rootCount, row + 1))
                                       && Int(starts[row]) + Int(counts[row]) <= entryCount)
            else {
                munmap(ptr, fileSize)
                return nil
            }
        }

        self.mappedPtr = ptr
        self.mappedLength = fileSize
        self.configFingerprint = fingerprint
        self.includesProtectedFolders = (flags & 1) != 0
        self.eventID = FSEventStreamEventId(eventID)
        self.builtAt = Date(timeIntervalSinceReferenceDate: builtAtSeconds)
        self.roots = parsedRoots
        self.rootCount = rootCount
        self.entryCount = entryCount
        self.uniqueNameCount = uniqueNameCount
        self.nameMasks = masks
        self.nameOffsets = offsets
        self.parentIndex = parents
        self.nameAndFlags = flagsBuf
        self.mtime = mtimes
        self.childStart = starts
        self.childCount = counts
        self.tiers = tiersBuf
        self.nameBytes = namesRaw
    }

    deinit {
        munmap(mappedPtr, mappedLength)
    }

    @inline(__always)
    func nameID(at index: Int) -> Int {
        guard nameAndFlags.indices.contains(index) else { return -1 }
        return Int(nameAndFlags[index] & 0x1FFF_FFFF)
    }

    @inline(__always)
    func isSymlink(at index: Int) -> Bool {
        (nameAndFlags[index] & (1 << 29)) != 0
    }

    func isDirectory(at index: Int) -> Bool {
        guard nameAndFlags.indices.contains(index) else { return false }
        return (nameAndFlags[index] & (1 << 30)) != 0
    }

    @inline(__always)
    func isTraverseableDirectory(at index: Int) -> Bool {
        guard nameAndFlags.indices.contains(index) else { return false }
        return (nameAndFlags[index] & (1 << 31)) != 0
    }

    @inline(__always)
    func nameUTF8(forNameID id: Int) -> UnsafeBufferPointer<UInt8> {
        guard id >= 0, id < uniqueNameCount else { return .init(start: nil, count: 0) }
        let start = Int(nameOffsets[id])
        let end = Int(nameOffsets[id + 1])
        guard start <= end, end <= nameBytes.count else { return .init(start: nil, count: 0) }
        return UnsafeBufferPointer(rebasing: nameBytes[start..<end])
    }

    func nameString(forNameID id: Int) -> String {
        String(decoding: nameUTF8(forNameID: id), as: UTF8.self)
    }

    func nameString(at index: Int) -> String {
        nameString(forNameID: nameID(at: index))
    }

    func childrenRange(of index: Int) -> Range<Int> {
        guard childStart.indices.contains(index) else { return 0..<0 }
        let start = Int(childStart[index])
        let count = Int(childCount[index])
        guard count > 0, start >= rootCount, start + count <= entryCount else { return 0..<0 }
        return start..<(start + count)
    }

    /// Reconstructs the full path of a single winning search entry by walking `parentIndex` to its root.
    func fullPath(at index: Int) -> String {
        guard parentIndex.indices.contains(index) else { return "" }
        if index < rootCount { return roots[index] }
        var segments: [String] = []
        var cur = index
        var safety = 0
        while cur >= rootCount && safety < 256 {
            segments.append(nameString(at: cur))
            let parent = Int(parentIndex[cur])
            guard parent < cur else { return "" }
            cur = parent
            safety += 1
        }
        let rootPrefix = cur < rootCount ? roots[cur] : ""
        let joined = segments.reversed().joined(separator: "/")
        if rootPrefix == "/" { return "/" + joined }
        return rootPrefix + "/" + joined
    }

    /// Binary-searches the sorted BFS children table to locate a file or directory in O(depth * log(degree)).
    func findEntryIndex(forPath path: String) -> Int? {
        guard let rootIdx = roots.firstIndex(where: { LocalFileCrawlPolicy.isAncestor($0, of: path) }) else {
            return nil
        }
        let rootPath = roots[rootIdx]
        if path == rootPath { return rootIdx }
        let suffix = rootPath == "/" ? path.dropFirst() : path.dropFirst(rootPath.count + 1)
        var current = rootIdx
        for component in suffix.split(separator: "/") {
            let range = childrenRange(of: current)
            guard !range.isEmpty else { return nil }
            var target = String(component)
            let found: Int? = target.withUTF8 { targetBytes in
                var lo = range.lowerBound
                var hi = range.upperBound - 1
                while lo <= hi {
                    let mid = (lo + hi) >> 1
                    let midBytes = nameUTF8(forNameID: nameID(at: mid))
                    let cmp = Self.compareUTF8(midBytes, targetBytes)
                    if cmp == 0 { return mid }
                    if cmp < 0 { lo = mid + 1 } else { hi = mid - 1 }
                }
                return nil
            }
            guard let next = found else { return nil }
            current = next
        }
        return current
    }

    static func compareUTF8(_ lhs: UnsafeBufferPointer<UInt8>, _ rhs: UnsafeBufferPointer<UInt8>) -> Int {
        let common = min(lhs.count, rhs.count)
        if common > 0, let lBase = lhs.baseAddress, let rBase = rhs.baseAddress {
            let diff = memcmp(lBase, rBase, common)
            if diff != 0 { return Int(diff) }
        }
        return lhs.count - rhs.count
    }

    static func write(
        to outputURL: URL, budget: IndexWriteBudget? = nil,
        configFingerprint: UInt64,
        allowProtectedFolders: Bool,
        eventID: FSEventStreamEventId,
        builtAt: Double,
        roots: [String],
        uniqueMasks: [UInt64],
        nameOffsets: [UInt32],
        nameBytes: [UInt8],
        parentIndex: [UInt32],
        nameAndFlags: [UInt32],
        mtime: [UInt32],
        childStart: [UInt32],
        childCount: [UInt32],
        tiers: [UInt8]
    ) -> Bool {
        let rootBytes = Array(roots.joined(separator: "\0").utf8)
        var data = Data()
        data.reserveCapacity(headerSize + uniqueMasks.count * 16 + parentIndex.count * 22 + nameBytes.count + rootBytes.count + 128)

        func padTo8() {
            let rem = data.count & 7
            if rem != 0 {
                data.append(contentsOf: repeatElement(UInt8(0), count: 8 - rem))
            }
        }
        func appendScalar<T>(_ value: T) {
            withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        }
        func appendArray<T>(_ array: [T]) {
            padTo8()
            array.withUnsafeBytes { data.append(contentsOf: $0) }
        }

        appendScalar(magic)
        appendScalar(formatVersion)
        appendScalar(UInt32(allowProtectedFolders ? 1 : 0))
        appendScalar(configFingerprint)
        appendScalar(UInt64(eventID))
        appendScalar(builtAt)
        appendScalar(UInt32(roots.count))
        appendScalar(UInt32(parentIndex.count))
        appendScalar(UInt32(uniqueMasks.count))
        appendScalar(UInt32(nameBytes.count))
        appendScalar(UInt32(rootBytes.count))
        appendScalar(UInt32(0)) // pad header to 64 bytes
        assert(data.count == headerSize)

        appendArray(uniqueMasks)
        appendArray(nameOffsets)
        appendArray(parentIndex)
        appendArray(nameAndFlags)
        appendArray(mtime)
        appendArray(childStart)
        appendArray(childCount)
        appendArray(tiers)
        appendArray(rootBytes)
        appendArray(nameBytes)

        let dir = outputURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            guard budget?.permits(data.count) != false else { return false }
            let temp = dir.appendingPathComponent(".index-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            try Data().write(to: temp)
            let handle = try FileHandle(forWritingTo: temp)
            do {
                for start in stride(from: 0, to: data.count, by: 1024 * 1024) {
                    guard !Task.isCancelled, budget?.permits(data.count - start) != false else {
                        try handle.close()
                        return false
                    }
                    try handle.write(contentsOf: data[start..<min(start + 1024 * 1024, data.count)])
                }
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            guard rename(temp.path, outputURL.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return true
        } catch {
            budget?.failed(error)
            return false
        }
    }
}
