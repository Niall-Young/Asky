import AppKit
import Contracts
import Foundation
import ToolService
import UniformTypeIdentifiers

extension DesktopFileSettings {
    var policy: LocalFileCrawlPolicy {
        LocalFileCrawlPolicy(scopes: scopes, excluded: excluded, allowProtectedFolders: allowProtected,
                             respectGitignore: respectGitignore)
    }
}

/// Re-stat the canonical path under the current Launcher policy on every use.
struct DesktopFile: Sendable, Equatable {
    let url: URL
    let folder: Bool
    let uti: String
    let size: Int64
    let modified: Date
    let revision: UInt64
    let device: dev_t
    let inode: ino_t
    let changed: Date
    let mode: mode_t

    init(_ path: String, policy: LocalFileCrawlPolicy) throws {
        // Foundation abbreviates /private/var to /var. Compare the POSIX spelling used by the index.
        let original = URL(fileURLWithPath: path, isDirectory: false)
        guard let real = LocalFileCrawlPolicy.canonicalPath(original.resolvingSymlinksInPath().path),
              real == LocalFileCrawlPolicy.canonicalPath(path) else { throw staleTarget() }
        let resolved = URL(fileURLWithPath: real, isDirectory: false)
        guard policy.containsInScope(real), !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
              !resolved.pathComponents.contains(where: LocalFileCrawlPolicy.isPackageName) else { throw staleTarget() }
        var info = stat()
        guard lstat(real, &info) == 0, [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT),
              policy.isPathAllowed(real, isDirectory: info.st_mode & S_IFMT == S_IFDIR),
              let values = try? resolved.resourceValues(forKeys: [.isPackageKey, .isHiddenKey, .isAliasFileKey, .contentTypeKey]),
              values.isHidden != true, values.isAliasFile != true, values.isPackage != true else { throw staleTarget() }
        var parent = resolved.deletingLastPathComponent()
        while policy.containsInScope(parent.path), parent.path != "/" {
            guard let attrs = try? parent.resourceValues(forKeys: [.isHiddenKey, .isPackageKey]),
                  attrs.isHidden != true, attrs.isPackage != true else { throw staleTarget() }
            parent.deleteLastPathComponent()
        }
        url = resolved
        folder = info.st_mode & S_IFMT == S_IFDIR
        mode = info.st_mode
        uti = values.contentType?.identifier ?? UTType.data.identifier
        size = info.st_size
        device = info.st_dev
        inode = info.st_ino
        revision = policy.configFingerprint
        modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        changed = Date(timeIntervalSince1970: Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9)
    }

    func json(_ ref: String) -> JSONValue {
        ["fileRef": .string(ref), "name": .string(url.lastPathComponent), "path": .string(url.path),
         "type": .string(folder ? "folder" : "file"), "uti": .string(uti), "size": .number(Double(size)),
         "mtime": .string(Args.iso(modified))]
    }

    func attachmentData() throws -> Data {
        guard !folder, size <= 50 * 1024 * 1024 else { throw staleTarget() }
        try requireSafeOpen()
        return try withDescriptor { fd in
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            let data = try file.read(upToCount: Int(size) + 1) ?? Data()
            guard data.count == size else { throw staleTarget() }
            return data
        }
    }

    private func withDescriptor<T>(_ read: (Int32) throws -> T) throws -> T {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw staleTarget() }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device, info.st_ino == inode,
              info.st_mode == mode, mode & S_IFMT == S_IFREG else { throw staleTarget() }
        return try read(fd)
    }

    private func prefix() throws -> Data {
        try withDescriptor { fd in
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.read(fd, &bytes, bytes.count)
            guard count >= 0 else { throw staleTarget() }
            return Data(bytes.prefix(count))
        }
    }

    func excerpt() throws -> String? {
        guard !folder, UTType(uti)?.conforms(to: .text) == true else { return nil }
        let data = try prefix()
        guard !data.contains(0) else { return nil }
        return String(String(decoding: data, as: UTF8.self).prefix(800))
    }

    func requireSafeOpen() throws {
        let refused = ToolError(.permissionDenied, CoreLocalization.text("无法通过文件工具打开此类型，请选择普通文档"))
        guard !GeneratedFileService.blockedAutoOpenExtensions.contains(url.pathExtension.lowercased()) else { throw refused }
        if folder { return }
        guard mode & 0o111 == 0, !GeneratedFileService.isDangerousToAutoOpen(url),
              let type = UTType(uti), [UTType.text, .image, .movie, .audio, .pdf, .rtf, .spreadsheet, .presentation]
                .contains(where: { type.conforms(to: $0) }) || ["doc", "docx", "odt"].contains(url.pathExtension.lowercased())
        else { throw refused }
        let bytes = try prefix()
        let magic: [[UInt8]] = [[35, 33], [77, 90], [127, 69, 76, 70], [0xfe, 0xed, 0xfa, 0xce],
                                 [0xfe, 0xed, 0xfa, 0xcf], [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf]]
        if magic.contains(where: { bytes.starts(with: $0) || ($0.count == 4 && bytes.starts(with: $0.reversed())) }) {
            throw refused
        }
    }
}

extension DesktopTargets {
    func validate(_ file: DesktopFile) async throws -> DesktopFile {
        try await desktopIO { [files] in
            guard try DesktopFile(file.url.path, policy: files().policy) == file else { throw staleTarget() }
            return file
        }
    }
}

struct DesktopFiles: DesktopAdapter {
    let bridge: DesktopTargets
    let domain = DesktopDomain.files
    private static let types: [String: LauncherFileType] = [
        "all": .all, "file": .file, "folder": .folder, "image": .image, "video": .video, "audio": .audio, "pdf": .pdf,
    ]
    var properties: [String: JSONValue] {
        ["query": Args.stringProp, "type": choices(Self.types.keys.sorted()), "limit": Args.intProp,
         "fileRef": Args.stringProp, "path": Args.stringProp, "copyAs": choices(["name", "path", "file"])]
    }

    private func direct(_ path: String) async throws -> DesktopFile {
        guard path.hasPrefix("/") || path.hasPrefix("~/"), path.count > 1,
              let text = MemoryWriteContext.current?.userText,
              let range = text.range(of: path, options: .literal),
              text[..<range.lowerBound].last.map({ !$0.isASCII || $0.isWhitespace || "\"'([=`".contains($0) }) ?? true,
              text[range.upperBound...].first.map({ $0.isWhitespace || "\"'),]，。！？；」】`".contains($0) }) ?? true
        else { throw invalidTarget("path") }
        return try await desktopIO {
            try DesktopFile((path as NSString).expandingTildeInPath, policy: bridge.files().policy)
        }
    }

    private func file(_ a: JSONValue) async throws -> DesktopFile {
        if let path = a["path"]?.stringValue, a["fileRef"] == nil { return try await direct(path) }
        guard a["path"] == nil, let ref = a["fileRef"]?.stringValue,
              case .file(let value) = try bridge.target(ref) else { throw invalidTarget("fileRef") }
        return try await bridge.validate(value)
    }

    func read(_ a: JSONValue) async throws -> AdapterOutput {
        let action = try validate(a, keys: [
            "search": ["query", "limit", "type"], "recent": ["limit", "type"],
            "children": ["fileRef", "path", "limit", "type"], "stat": ["fileRef", "path"], "preview": ["fileRef", "path"],
        ])
        if action == "stat" || action == "preview" {
            let value = try await file(a)
            var data = value.json(try bridge.issue(.file(value))).objectValue ?? [:]
            if action == "preview", let excerpt = try await desktopIO({ try value.excerpt() }) { data["excerpt"] = .string(excerpt) }
            return desktopResult(action, "completed", data)
        }

        let limit = Args.int(a["limit"], default: 10, max: 30)
        guard let type = Self.types[a["type"]?.stringValue ?? "all"] else { throw invalidTarget("type") }
        let settings = try await desktopIO { bridge.files() }
        let policy = try await desktopIO { settings.policy }
        let query = action == "search" ? try Args.requiredString(a, "query") : ""
        let paths: [String]
        let scopes = policy.roots.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if action == "children" {
            let parent = try await file(a)
            guard parent.folder else { throw invalidTarget("fileRef") }
            paths = try await ToolService.searchLauncherFolder(parent.url, query: "", excluded: settings.excluded,
                respectGitignore: settings.respectGitignore, limit: limit * 3, type: type).map(\.target.identifier)
        } else if LocalFileIndex.isDirectPath(query) {
            paths = [try await direct(query).url.path]
        } else if action == "recent" {
            let index = settings.index ?? LocalFileIndex(cacheDirectory: nil)
            paths = await index.recentFiles(scopes: scopes, excluded: settings.excluded, allowProtectedFolders: settings.allowProtected,
                respectGitignore: settings.respectGitignore, limit: limit * 2, timeout: .milliseconds(450), type: type).map(\.target.identifier)
        } else {
            let hits = try await desktopIO { settings.index?.searchCached(query, limit: limit * 2, type: type) }
            var results = hits ?? []
            if hits == nil || (results.count < limit && settings.index?.includesProtectedFolders != true) {
                results += await ToolService.searchLauncherFiles(query: query, scopes: scopes, excluded: settings.excluded,
                    respectGitignore: settings.respectGitignore, limit: limit * 2, type: type)
            }
            paths = results.map(\.target.identifier)
        }
        try bridge.check(domain)
        let matches = try await desktopIO {
            let current = bridge.files().policy
            guard current.configFingerprint == policy.configFingerprint else { throw staleTarget() }
            var seen = Set<String>()
            return paths.compactMap { path -> DesktopFile? in
                guard let value = try? DesktopFile(path, policy: current), type.matches(value.url),
                      seen.insert(value.url.path).inserted else { return nil }
                return value
            }
        }
        let items = try matches.prefix(limit).map { $0.json(try bridge.issue(.file($0))) }
        let state: String = switch settings.index?.currentStatus {
        case .ready: "ready"
        case .indexing: "indexing"
        default: "idle"
        }
        return desktopResult(action, "completed", ["items": .array(items), "indexStatus": .string(state)])
    }

    func plan(_ a: JSONValue) async throws -> DesktopWrite {
        let action = try validate(a, keys: ["open": ["fileRef", "path"], "reveal": ["fileRef", "path"],
                                            "copy": ["fileRef", "path", "copyAs"]])
        let copy = a["copyAs"]?.stringValue
        if action == "copy", !["name", "path", "file"].contains(copy ?? "") { throw invalidTarget("copyAs") }
        let value = try await file(a)
        if action == "open" { try await desktopIO { try value.requireSafeOpen() } }
        let title = action == "copy" ? CoreLocalization.text("复制") :
            (action == "open" ? CoreLocalization.format("打开 %@", value.url.lastPathComponent) : CoreLocalization.text("在访达中显示"))
        return DesktopWrite(definition, .init(target: value.url.path, changes: [title])) {
            try bridge.check(domain)
            guard try await file(a) == value else { throw staleTarget() }
            if action == "open" { try await desktopIO { try value.requireSafeOpen() } }
            return try await bridge.runtime.fileAction(action, value.url, copy)
        }
    }

    @MainActor static func perform(_ action: String, _ url: URL, _ copy: String?) throws -> AdapterOutput {
        try Task.checkCancellation()
        if action == "open" {
            let ok = NSWorkspace.shared.open(url)
            return desktopResult(action, ok ? "opened" : "failed", ["opened": .bool(ok)])
        }
        if action == "reveal" {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return desktopResult(action, "pending", ["submitted": true])
        }
        let ok = copy == "file" ? ClipboardAccess.copyFile(at: url) :
            ClipboardAccess.copyText(copy == "name" ? url.lastPathComponent : url.path)
        return desktopResult(action, ok ? "completed" : "failed", ["copied": .bool(ok)])
    }
}
