import Foundation

enum PluginPackage {
    static let downloadLimit = 32 * 1024 * 1024
    static let expandedLimit = 128 * 1024 * 1024
    private static let entryLimit = 16_384

    static func fetch(_ request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
        let session = URLSession(configuration: AppUpdate.sessionConfiguration(requestTimeout: 30, resourceTimeout: 120))
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard response.expectedContentLength <= limit else { throw PluginManifest.invalidUI }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw PluginManifest.invalidUI }
            data.append(byte)
        }
        return (data, response)
    }

    // Check local and cloned packages, including nested links and dependency executables.
    static func validateTree(_ root: URL, ignoring: Set<String> = []) throws {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var failed = false
        guard (try? fm.destinationOfSymbolicLink(atPath: root.path)) == nil,
              let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in
                  failed = true
                  return false
              }) else { throw PluginManifest.invalidUI }
        var remaining = expandedLimit, count = 0
        for case let file as URL in files {
            if ignoring.contains(file.lastPathComponent), file.deletingLastPathComponent().path == root.path {
                files.skipDescendants()
                continue
            }
            count += 1
            guard count <= entryLimit else { throw PluginManifest.invalidUI }
            let info = try file.resourceValues(forKeys: keys)
            if info.isSymbolicLink == true {
                let target = try fm.destinationOfSymbolicLink(atPath: file.path)
                guard !target.hasPrefix("/"), fm.fileExists(atPath: file.path),
                      file.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base.path + "/")
                else { throw PluginManifest.invalidUI }
            } else if info.isDirectory != true {
                guard info.isRegularFile == true, let size = info.fileSize, (0...remaining).contains(size)
                else { throw PluginManifest.invalidUI }
                remaining -= size
            }
        }
        guard !failed else { throw PluginManifest.invalidUI }
    }

    // macOS ships libarchive without a Swift module. Use its ZIP reader only, never its
    // filesystem writer. Enforce the budget on actual output even for forged ZIP headers.
    static func extract(_ archive: URL, to destination: URL, limit: Int = expandedLimit) throws {
        guard let library = dlopen("/usr/lib/libarchive.2.dylib", RTLD_LOCAL | RTLD_NOW) else {
            throw PluginManifest.invalidUI
        }
        defer { dlclose(library) }
        func symbol<T>(_ name: String) throws -> T {
            guard let function = dlsym(library, name) else { throw PluginManifest.invalidUI }
            return unsafeBitCast(function, to: T.self)
        }
        typealias Handle = OpaquePointer
        let create: @convention(c) () -> Handle? = try symbol("archive_read_new")
        let free: @convention(c) (Handle) -> Int32 = try symbol("archive_read_free")
        let enableZip: @convention(c) (Handle) -> Int32 = try symbol("archive_read_support_format_zip_seekable")
        let openFile: @convention(c) (Handle, UnsafePointer<CChar>, Int) -> Int32 = try symbol("archive_read_open_filename")
        let next: @convention(c) (Handle, UnsafeMutablePointer<Handle?>) -> Int32 = try symbol("archive_read_next_header")
        let pathname: @convention(c) (Handle) -> UnsafePointer<CChar>? = try symbol("archive_entry_pathname")
        let mode: @convention(c) (Handle) -> mode_t = try symbol("archive_entry_mode")
        let read: @convention(c) (Handle, UnsafeMutableRawPointer, Int) -> Int = try symbol("archive_read_data")

        guard let reader = create() else { throw PluginManifest.invalidUI }
        defer { _ = free(reader) }
        guard enableZip(reader) == 0, openFile(reader, archive.path, 65536) == 0 else { throw PluginManifest.invalidUI }
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        var buffer = [UInt8](repeating: 0, count: 65536)
        var remaining = limit, count = 0
        while true {
            var header: Handle?
            let status = next(reader, &header)
            if status == 1 { return } // ARCHIVE_EOF
            count += 1
            guard status == 0, count <= entryLimit, let header, let raw = pathname(header),
                  let name = String(validatingCString: raw), !name.hasPrefix("/"),
                  !name.split(separator: "/").contains(".."), name.utf8.count <= 1024,
                  name.split(separator: "/").count <= 64 else { throw PluginManifest.invalidUI }
            let file = destination.appending(path: name).standardizedFileURL
            let permissions = mode(header)
            guard file.path.hasPrefix(destination.standardizedFileURL.path + "/") else { throw PluginManifest.invalidUI }
            switch permissions & S_IFMT {
            case S_IFDIR:
                try fm.createDirectory(at: file, withIntermediateDirectories: true)
            case S_IFREG:
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let fd = Darwin.open(file.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW, permissions & 0o111 == 0 ? 0o600 : 0o700)
                guard fd >= 0 else { throw PluginManifest.invalidUI }
                let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? output.close() }
                while true {
                    let n = read(reader, &buffer, buffer.count)
                    guard (0...remaining).contains(n) else { throw PluginManifest.invalidUI }
                    if n == 0 { break }
                    remaining -= n
                    try output.write(contentsOf: buffer.prefix(n))
                }
            default:
                throw PluginManifest.invalidUI
            }
        }
    }
}
