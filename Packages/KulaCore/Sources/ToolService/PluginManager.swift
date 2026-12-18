import Foundation
import ImageIO
import UniformTypeIdentifiers
import Contracts
import LocalStore

public actor PluginManager {
    public static let maxStateBytes = 256 * 1024

    public static let officialRepositories = SystemPlugin.allCases.map(\.repository)
    public nonisolated let initialSystemPlugins: SystemPluginState
    public nonisolated let systemPluginChanges: AsyncStream<SystemPluginState>
    private let changes: AsyncStream<SystemPluginState>.Continuation
    let store: LocalStore
    private let runtime: PluginRuntimeConfiguration
    let root: URL
    private var installationCommand: @Sendable (String, [String], URL?, Double) async throws -> PluginCommandResult = { executable, args, cwd, seconds in
        try await PluginProcess.command(executable, args, cwd: cwd, seconds: seconds)
    }
    private var releaseLookup: @Sendable (String) async throws -> PluginRelease? = { repository in
        try await PluginReleaseLookup.shared.latest(for: repository)
    }
    private var releaseLookupCustomized = false
    private var releaseDownloader: @Sendable (URL, URL) async throws -> Void = { url, destination in
        let (data, response) = try await PluginPackage.fetch(AppUpdate.request(url), limit: PluginPackage.downloadLimit)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        try data.write(to: destination, options: .withoutOverwriting)
    }
    private var releaseFetcher: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
        try await PluginPackage.fetch(request, limit: 128 * 1024)
    }
    // Test seams for deterministic clone/release install failure and recovery coverage.
    func setInstallationCommand(_ command: @escaping @Sendable (String, [String], URL?, Double) async throws -> PluginCommandResult) {
        installationCommand = command
        if !releaseLookupCustomized {
            releaseLookup = { _ in nil }
        }
    }
    func setReleaseLookup(_ lookup: @escaping @Sendable (String) async throws -> PluginRelease?) {
        releaseLookupCustomized = true
        releaseLookup = lookup
    }
    func setReleaseDownloader(_ downloader: @escaping @Sendable (URL, URL) async throws -> Void) {
        releaseDownloader = downloader
    }
    func setReleaseFetcher(_ fetcher: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        releaseFetcher = fetcher
    }
    private var active: [String: Int] = [:]
    private var changing = Set<String>()
    private var leases: [String: InstalledPlugin] = [:]
    private(set) var records: [InstalledPlugin]
    public init(store: LocalStore, runtime: PluginRuntimeConfiguration = .init()) {
        self.store = store; self.runtime = runtime
        root = store.root.appending(path: "plugins")
        var installed = store.codableSetting("plugins.installed", as: [InstalledPlugin].self) ?? []
        // Retire only the former v3 package. Local installs keep their source directory.
        let retiredID = "asky-ai-quick-actions"
        if installed.contains(where: { $0.id == retiredID && $0.manifest.apiVersion == 3 }) {
            installed.removeAll { $0.id == retiredID && $0.manifest.apiVersion == 3 }
            store.setCodableSetting("plugins.installed", installed)
            try? FileManager.default.removeItem(at: Self.directory(retiredID, in: root))
            try? FileManager.default.removeItem(at: Self.directory(retiredID, in: root, previous: true))
        }
        records = installed
        initialSystemPlugins = SystemPluginState(records.map { Self.project($0, store: store) }, root: root)
        (systemPluginChanges, changes) = AsyncStream.makeStream(of: SystemPluginState.self, bufferingPolicy: .bufferingNewest(1))
    }
    deinit { changes.finish() }
    public func systemPlugins() -> SystemPluginState {
        SystemPluginState(records.map(projected), root: root)
    }
    /// Keep old commandless records and their files intact, outside the active catalog.
    public func installed() -> [InstalledPlugin] {
        records.filter { $0.systemPlugin != nil || $0.manifest.commands?.isEmpty == false }.map(projected)
    }
    /// Read presentation resources through the same confined path rules as plugin code.
    public func iconData(for id: String) -> Data? {
        guard let plugin = records.first(where: { $0.id == id }), let path = plugin.manifest.icon,
              path.range(of: #"^assets/[A-Za-z0-9_-]+\.png\z"#, options: .regularExpression) != nil,
              let data = try? PluginManifest.read(path, at: Self.directory(id, in: root), limit: 2 * 1024 * 1024),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width == height, (40...512).contains(width),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { return nil }
        return data
    }
    static func uiState(_ plugin: InstalledPlugin, store: LocalStore) -> JSONValue {
        let state = store.codableSetting("plugin.ui.\(plugin.id)", as: JSONValue.self) ?? [:]
        guard let list = plugin.manifest.settingsList, let initial = list.initialItems,
              let key = plugin.manifest.commands?.first(where: { $0.name == list.command })?.indexKey,
              var values = state.objectValue, values[key] == nil else { return state }
        values[key] = .array(initial)
        return .object(values)
    }

    /// Project explicitly declared collections from local data. Search never evaluates plugin code.
    private static func project(_ plugin: InstalledPlugin, store: LocalStore) -> InstalledPlugin {
        guard plugin.manifest.apiVersion == 4, let commands = plugin.manifest.commands,
              commands.contains(where: { $0.indexKey != nil }) else { return plugin }
        let state = uiState(plugin, store: store)
        var result = plugin
        var indexed: [PluginCommand] = []
        var seen = Set<String>()
        for command in commands {
            guard let key = command.indexKey, let items = state[key]?.arrayValue else { continue }
            for item in items {
                guard indexed.count < 500 else { break }
                guard let id = item["id"]?.stringValue, !id.isEmpty, id.utf8.count <= 96,
                      id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                          (97...122).contains($0) || $0 == 45 || $0 == 95 }),
                      let title = item["title"]?.stringValue ?? item["name"]?.stringValue,
                      !title.isEmpty, title.count <= 200, seen.insert(command.name + "." + id).inserted else { continue }
                var row = command
                row.name += "." + id
                row.title = title
                row.keyword = nil
                row.subtitle = plugin.manifest.settingsList?.command == command.name
                    ? item["subtitle"]?.stringValue : plugin.manifest.name
                indexed.append(row)
            }
        }
        result.manifest.commands = commands + indexed
        return result
    }

    func projected(_ plugin: InstalledPlugin) -> InstalledPlugin { Self.project(plugin, store: store) }
    func publishCatalog() { changes.yield(systemPlugins()) }

    private func save() {
        store.setCodableSetting("plugins.installed", records)
        publishCatalog()
    }
    public static func repositoryURL(_ input: String) throws -> String {
        guard let u = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              u.scheme == "https", u.host?.lowercased() == "github.com", u.user == nil, u.password == nil,
              u.query == nil, u.fragment == nil, u.port == nil else { throw ToolError(.invalidArguments, CoreLocalization.text("请输入公开 GitHub HTTPS 仓库链接")) }
        let pieces = u.path.split(separator: "/").map(String.init)
        guard pieces.count == 2 else { throw ToolError(.invalidArguments, CoreLocalization.text("链接必须指向仓库根目录")) }
        let repo = pieces[1].hasSuffix(".git") ? String(pieces[1].dropLast(4)) : pieces[1]
        guard [pieces[0], repo].allSatisfy({ $0.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil && $0 != "." && $0 != ".." }) else {
            throw ToolError(.invalidArguments, CoreLocalization.text("GitHub 仓库链接无效"))
        }
        // GitHub names are case insensitive. Preserve canonical official spelling for display.
        let url = "https://github.com/\(pieces[0])/\(repo)"
        return officialRepositories.first { $0.lowercased() == url.lowercased() } ?? url
    }
    public static func localDirectoryPath(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请选择有效的本地插件文件夹"))
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请选择有效的本地插件文件夹"))
        }
        let url = URL(filePath: expanded).resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            throw ToolError(.invalidArguments, CoreLocalization.text("本地插件文件夹不存在"))
        }
        guard FileManager.default.fileExists(atPath: url.appending(path: "asky-plugin.json").path) else {
            throw ToolError(.invalidArguments, CoreLocalization.text("所选文件夹根目录缺少 asky-plugin.json"))
        }
        return url.path
    }
    // Validate both names before changing either. Never follow an alias to another plugin.
    static func directory(_ id: String, in root: URL, previous: Bool = false) throws -> URL {
        guard PluginManifest.validID(id) else { throw PluginManifest.invalidUI }
        let name = previous ? id + ".previous" : id
        let target = root.appending(path: name)
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: root.path)) == nil,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) == nil,
              target.resolvingSymlinksInPath().standardizedFileURL.path == base.path + "/" + name
        else { throw PluginManifest.invalidUI }
        return target
    }

    private func beginChange(_ id: String) throws {
        guard changing.insert(id).inserted else { throw ToolError(.conflict, CoreLocalization.text("已有插件安装或更新正在进行")) }
    }
    private func withChangeLock<T>(_ id: String, _ body: () async throws -> T) async throws -> T {
        try beginChange(id)
        defer { changing.remove(id) }
        return try await body()
    }
    private func waitUntilIdle(_ id: String) async throws {
        while (active[id] ?? 0) > 0 { try await Task.sleep(for: .milliseconds(100)) }
    }
    private func checked(_ r: PluginCommandResult) throws -> String {
        guard r.exitCode == 0 else { throw ToolError(.adapterFailure, r.stderr.isEmpty ? r.stdout : r.stderr) }
        return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func manifest(at directory: URL) throws -> PluginManifest {
        let data = try PluginManifest.read("asky-plugin.json", at: directory)
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: data)
        try manifest.validate(at: directory)
        return manifest
    }
    private static func copyDirectoryContents(_ source: URL, to staging: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let ignored: Set<String> = [".git", ".DS_Store", "__MACOSX"]
        _ = try PluginManifest.boundedResource("asky-plugin.json", at: source)
        try PluginPackage.validateTree(source, ignoring: ignored)
        let items = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        for item in items where !ignored.contains(item.lastPathComponent) {
            try fm.copyItem(at: item, to: staging.appending(path: item.lastPathComponent))
        }
    }
    private static func locatePluginRoot(in extracted: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: extracted.appending(path: "asky-plugin.json").path) {
            return extracted
        }
        let ignored: Set<String> = [".DS_Store", "__MACOSX"]
        let children = try fm.contentsOfDirectory(at: extracted, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { !ignored.contains($0.lastPathComponent) }
        if children.count == 1,
           let only = children.first,
           (try? only.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
           fm.fileExists(atPath: only.appending(path: "asky-plugin.json").path) {
            return only
        }
        throw ToolError(.invalidArguments, CoreLocalization.text("插件压缩包缺少 asky-plugin.json"))
    }
    private func populateFromArchive(_ archiveURL: URL, checksumURL: URL?, to staging: URL) async throws {
        guard archiveURL.scheme?.lowercased() == "https" else {
            throw ToolError(.invalidArguments, CoreLocalization.text("插件压缩包下载地址无效"))
        }
        let work = root.appending(path: ".release-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }

        let archive = work.appending(path: "plugin.zip")
        do {
            try await releaseDownloader(archiveURL, archive)
            _ = try PluginManifest.boundedResource("plugin.zip", at: work, limit: PluginPackage.downloadLimit)
        } catch let error as ToolError {
            throw error
        } catch where AppUpdate.isCancellation(error) {
            throw CancellationError()
        } catch {
            throw ToolError(.adapterFailure, CoreLocalization.format("无法连接 GitHub：%@", error.localizedDescription))
        }

        if let checksumURL {
            guard checksumURL.scheme?.lowercased() == "https" else {
                throw ToolError(.invalidArguments, CoreLocalization.text("安装包校验失败，已停止安装。"))
            }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await releaseFetcher(AppUpdate.request(checksumURL, timeoutInterval: 20))
            } catch let error as ToolError {
                throw error
            } catch where AppUpdate.isCancellation(error) {
                throw CancellationError()
            } catch {
                throw ToolError(.adapterFailure, CoreLocalization.format("无法连接 GitHub：%@", error.localizedDescription))
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw ToolError(.adapterFailure, CoreLocalization.format("无法连接 GitHub：%@", "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"))
            }
            guard let expected = AppUpdate.parseChecksum(String(decoding: data, as: UTF8.self)),
                  try AppUpdate.sha256(of: archive) == expected else {
                throw ToolError(.invalidArguments, CoreLocalization.text("安装包校验失败，已停止安装。"))
            }
        }

        let extracted = work.appending(path: "extracted")
        try await Task.detached {
            try PluginPackage.extract(archive, to: extracted)
            let pluginRoot = try Self.locatePluginRoot(in: extracted)
            try Self.copyDirectoryContents(pluginRoot, to: staging)
        }.value
    }
    private func installRepositoryLocked(source: String, release: PluginRelease?,
                                         expectedID: String? = nil,
                                         skipIfSameCommit: String? = nil) async throws -> PluginUpdateOutcome {
        // Official system packages are data only. GitHub supplies a ZIP even before the
        // first release and for tags without assets. Do not trigger a developer-tools install.
        if let plugin = SystemPlugin.official(source), release?.archiveURL == nil {
            let ref = release.map { "tags/" + $0.tag } ?? "heads/main"
            guard !ref.split(separator: "/").contains(".."), release?.tag.isEmpty != true else {
                throw SystemPlugin.invalid
            }
            let remote = URL(string: "https://codeload.github.com")!
                .appending(path: try PluginReleaseLookup.repositorySlug(from: plugin.repository))
                .appending(path: "zip/refs").appending(path: ref)
            return try await installPreparedLocked(source: source, release: release, expectedID: expectedID,
                                                   skipIfSameCommit: skipIfSameCommit) { staging in
                try await self.populateFromArchive(remote, checksumURL: nil, to: staging)
            } revision: { staging in
                let manifest = try self.manifest(at: staging)
                let rules = try PluginManifest.boundedResource(manifest.entry, at: staging)
                let hash = try AppUpdate.sha256(of: PluginManifest.boundedResource("asky-plugin.json", at: staging))
                return try "rules:" + hash + ":" + AppUpdate.sha256(of: rules)
            }
        }
        if let release {
            if let archiveURL = release.archiveURL {
                return try await installPreparedLocked(source: source, release: release, expectedID: expectedID, skipIfSameCommit: nil) { staging in
                    try await self.populateFromArchive(archiveURL, checksumURL: release.checksumURL, to: staging)
                } revision: { _ in
                    "release:\(release.tag)"
                }
            }
            guard !release.tag.isEmpty, !release.tag.hasPrefix("-"),
                  !release.tag.contains(where: \.isWhitespace) else {
                throw ToolError(.invalidArguments, CoreLocalization.text("插件压缩包下载地址无效"))
            }
            return try await installPreparedLocked(source: source, release: release, expectedID: expectedID, skipIfSameCommit: nil) { staging in
                _ = try self.checked(await self.installationCommand("git", ["clone", "--depth", "1", "--branch", release.tag, "--", source + ".git", staging.path], nil, 120))
            } revision: { staging in
                try self.checked(await self.installationCommand("git", ["rev-parse", "HEAD"], staging, 60))
            }
        }
        return try await installPreparedLocked(source: source, release: nil, expectedID: expectedID, skipIfSameCommit: skipIfSameCommit) { staging in
            _ = try self.checked(await self.installationCommand("git", ["clone", "--depth", "1", "--", source + ".git", staging.path], nil, 120))
        } revision: { staging in
            try self.checked(await self.installationCommand("git", ["rev-parse", "HEAD"], staging, 60))
        }
    }
    private func installLocalLocked(source: String, expectedID: String? = nil) async throws -> PluginUpdateOutcome {
        let sourceURL = URL(filePath: source)
        return try await installPreparedLocked(source: source, release: nil, expectedID: expectedID, skipIfSameCommit: nil) { staging in
            try await Task.detached { try Self.copyDirectoryContents(sourceURL, to: staging) }.value
        } revision: { _ in
            "local-" + UUID().uuidString.prefix(8).lowercased()
        }
    }
    public func install(repository: String) async throws {
        let source = try Self.repositoryURL(repository)
        let release = try await releaseLookup(source)
        _ = try await installRepositoryLocked(source: source, release: release)
    }
    public func install(localDirectory: String) async throws {
        let source = try Self.localDirectoryPath(localDirectory)
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        if source == resolvedRoot || source.hasPrefix(resolvedRoot + "/") || resolvedRoot.hasPrefix(source + "/") {
            throw ToolError(.invalidArguments, CoreLocalization.text("不能从 Asky 插件安装目录内安装插件"))
        }
        _ = try await installLocalLocked(source: source)
    }
    @discardableResult
    public func update(_ id: String, release preferredRelease: PluginRelease? = nil) async throws -> PluginUpdateOutcome {
        try await withChangeLock(id) {
            guard let plugin = records.first(where: { $0.id == id }) else {
                throw ToolError(.targetNotFound, CoreLocalization.text("插件未安装"))
            }
            if plugin.isLocal {
                let source = try Self.localDirectoryPath(plugin.repository)
                return try await installLocalLocked(source: source, expectedID: id)
            }
            let release: PluginRelease?
            if let preferredRelease {
                release = preferredRelease
            } else {
                release = try await releaseLookup(plugin.repository)
            }
            if let release {
                if plugin.releaseTag == release.tag || AppUpdate.isNewer(plugin.installedVersion, than: release.version) {
                    return .upToDate
                }
                return try await installRepositoryLocked(source: plugin.repository, release: release, expectedID: id)
            }
            let sameCommit = plugin.releaseTag == nil ? plugin.commit : nil
            return try await installRepositoryLocked(source: plugin.repository, release: nil, expectedID: id, skipIfSameCommit: sameCommit)
        }
    }
    public func checkForUpdate(_ id: String) async throws -> PluginRelease? {
        guard let plugin = records.first(where: { $0.id == id }) else {
            throw ToolError(.targetNotFound, CoreLocalization.text("插件未安装"))
        }
        guard !plugin.isLocal else { return nil }
        guard let release = try await releaseLookup(plugin.repository), release.isUpdate(for: plugin) else {
            return nil
        }
        return release
    }
    public func checkForUpdates() async -> PluginUpdateCheckReport {
        let githubPlugins = installed().filter { !$0.isLocal }
        guard !githubPlugins.isEmpty else {
            return PluginUpdateCheckReport(available: [:], failures: [:], checkedCount: 0)
        }
        let lookup = releaseLookup
        var available: [String: PluginRelease] = [:]
        var failures: [String: String] = [:]
        await withTaskGroup(of: (String, Result<PluginRelease?, Error>).self) { group in
            for plugin in githubPlugins {
                group.addTask {
                    do {
                        let release = try await lookup(plugin.repository)
                        let update = release.flatMap { $0.isUpdate(for: plugin) ? $0 : nil }
                        return (plugin.id, .success(update))
                    } catch {
                        return (plugin.id, .failure(error))
                    }
                }
            }
            for await (pluginID, result) in group {
                switch result {
                case .success(let release):
                    if let release { available[pluginID] = release }
                case .failure(let error):
                    if !AppUpdate.isCancellation(error) {
                        failures[pluginID] = error.localizedDescription
                    }
                }
            }
        }
        return PluginUpdateCheckReport(available: available, failures: failures, checkedCount: githubPlugins.count)
    }
    private func installPreparedLocked(source: String, release: PluginRelease?, expectedID: String?, skipIfSameCommit: String?,
                                       populate: (URL) async throws -> Void,
                                       revision: (URL) async throws -> String) async throws -> PluginUpdateOutcome {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: root.path)) == nil,
              release.map({ PluginRelease.validPageURL($0.pageURL) }) ?? true else { throw PluginManifest.invalidUI }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = root.appending(path: ".install-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        try await populate(staging)
        try await Task.detached { try PluginPackage.validateTree(staging) }.value
        let m = try manifest(at: staging)
        try SystemPlugin.checkSource(source, manifest: m)
        if let expectedID, m.id != expectedID {
            throw ToolError(.invalidArguments, CoreLocalization.text("插件清单无效或 API 版本不兼容"))
        }
        // Updates already own this id. Fresh installs only know it after parsing the manifest.
        if expectedID == nil { try beginChange(m.id) }
        defer { if expectedID == nil { changing.remove(m.id) } }
        if let existing = records.first(where: { $0.id == m.id }) {
            let sameSource = existing.isLocal ? existing.repository == source : existing.repository.lowercased() == source.lowercased()
            guard sameSource else { throw ToolError(.conflict, CoreLocalization.text("插件 ID 已被另一个仓库占用")) }
            try await waitUntilIdle(m.id)
        }
        let package = staging.appending(path: "package.json")
        if m.apiVersion == 1 && FileManager.default.fileExists(atPath: package.path) {
            let value = try JSONDecoder().decode(JSONValue.self, from: PluginManifest.read("package.json", at: staging, limit: 2_097_152))
            if !(value["dependencies"]?.objectValue ?? [:]).isEmpty {
                guard FileManager.default.fileExists(atPath: staging.appending(path: "package-lock.json").path) else { throw ToolError(.invalidArguments, CoreLocalization.text("插件依赖需要 package-lock.json")) }
                _ = try PluginManifest.boundedResource("package-lock.json", at: staging, limit: 16 * 1024 * 1024)
                _ = try checked(await installationCommand("npm", ["ci", "--omit=dev", "--ignore-scripts", "--no-audit", "--no-fund"], staging, 120))
                try await Task.detached { try PluginPackage.validateTree(staging) }.value
            }
        }
        // Revalidate after installing dependencies; do not execute plugin code during installation.
        try m.validate(at: staging)
        let commit = try await revision(staging)
        if let skipIfSameCommit, commit == skipIfSameCommit {
            return .upToDate
        }
        let destination = try Self.directory(m.id, in: root)
        let previous = try Self.directory(m.id, in: root, previous: true)
        let old = records.first { $0.id == m.id }
        let hasPrevious = old != nil && FileManager.default.fileExists(atPath: destination.path)
        if hasPrevious {
            try? FileManager.default.removeItem(at: previous)
            try FileManager.default.moveItem(at: destination, to: previous)
        }
        do { try FileManager.default.moveItem(at: staging, to: destination) }
        catch { if hasPrevious { try? FileManager.default.moveItem(at: previous, to: destination) }; throw error }
        var config = old?.configuration ?? [:]
        for f in m.configuration ?? [] where config[f.key] == nil { config[f.key] = f.defaultValue }
        let installed = InstalledPlugin(
            manifest: m,
            repository: source,
            commit: commit,
            enabled: Self.preserveEnabled(old, replacingWith: m),
            configuration: config,
            previousCommit: hasPrevious ? old?.commit : nil,
            releaseTag: release?.tag,
            releasePageURL: release?.pageURL,
            previousReleaseTag: hasPrevious ? old?.releaseTag : nil,
            previousReleasePageURL: hasPrevious ? old?.releasePageURL : nil
        )
        records.removeAll { $0.id == m.id }; records.append(installed); save()
        return .updated(installed)
    }
    public func rollback(_ id: String) async throws {
        try await withChangeLock(id) {
            try await waitUntilIdle(id)
            guard let index = records.firstIndex(where: { $0.id == id }), let commit = records[index].previousCommit else { throw ToolError(.unavailable, CoreLocalization.text("没有可回退的版本")) }
            let current = try Self.directory(id, in: root)
            let previous = try Self.directory(id, in: root, previous: true)
            let m = try manifest(at: previous)
            try SystemPlugin.checkSource(records[index].repository, manifest: m)
            guard m.id == id else { throw ToolError(.invalidArguments, CoreLocalization.text("旧版插件 ID 不匹配")) }
            // Both directories are siblings. Atomically exchange them or leave both untouched.
            guard renameatx_np(AT_FDCWD, current.path, AT_FDCWD, previous.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let restoredReleaseTag = records[index].previousReleaseTag
            let restoredReleasePageURL = records[index].previousReleasePageURL
            records[index].previousCommit = records[index].commit
            records[index].previousReleaseTag = records[index].releaseTag
            records[index].previousReleasePageURL = records[index].releasePageURL
            records[index].commit = commit
            records[index].releaseTag = restoredReleaseTag
            records[index].releasePageURL = restoredReleasePageURL
            records[index].enabled = Self.preserveEnabled(records[index], replacingWith: m)
            records[index].manifest = m
            save()
        }
    }
    public func uninstall(_ id: String) async throws {
        try await withChangeLock(id) {
            try await waitUntilIdle(id)
            guard PluginManifest.validID(id), records.contains(where: { $0.id == id }) else {
                throw ToolError(.targetNotFound, CoreLocalization.text("插件未安装"))
            }
            let directory = try Self.directory(id, in: root)
            let previous = try Self.directory(id, in: root, previous: true)
            for path in [previous, directory] where FileManager.default.fileExists(atPath: path.path) {
                try FileManager.default.removeItem(at: path)
            }
            store.setSetting("plugins.state.\(id)", nil)
            store.setSetting("plugin.ui.\(id)", nil)
            records.removeAll { $0.id == id }; save()
            // Handoff state and execution history deliberately remain in LocalStore.
        }
    }
    public func setEnabled(_ id: String, _ enabled: Bool) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].enabled = enabled; save()
    }
    func clearItemOverrides(pluginID: String, name: String) {
        guard let index = records.firstIndex(where: { $0.id == pluginID }) else { return }
        let keyword = records[index].configuration.removeValue(forKey: "$keyword." + name)
        let disabled = records[index].configuration.removeValue(forKey: "$disabled." + name)
        if keyword != nil || disabled != nil { save() }
    }

    public func configure(_ id: String, values: [String: JSONValue]) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw ToolError(.targetNotFound, CoreLocalization.text("插件未安装")) }
        if records[index].manifest.apiVersion == 4 {
            var keywords = Set<String>()
            for command in projected(records[index]).manifest.commands ?? [] {
                let value = values["$keyword." + command.name]?.stringValue ?? command.keyword ?? ""
                if value.isEmpty { continue }
                guard value.count <= 64, !value.contains(where: \.isWhitespace),
                      keywords.insert(value.lowercased()).inserted else { throw PluginManifest.invalidUI }
            }
        }
        for (key, value) in values {
            if key.hasPrefix("$keyword."), value.stringValue == nil { throw PluginManifest.invalidUI }
            if key.hasPrefix("$disabled.") || key.hasPrefix("$background."), value.boolValue == nil { throw PluginManifest.invalidUI }
        }
        for field in records[index].manifest.configuration ?? [] {
            // A legacy invalid default must not lock the user out of editing unrelated settings.
            guard let value = values[field.key], value != records[index].configuration[field.key] else { continue }
            guard field.isValid(value) else { throw ToolError(.invalidArguments, CoreLocalization.format("配置值类型错误：%@", field.label)) }
        }
        records[index].configuration = values; save()
    }
    public func launcherCommands() -> [PluginLauncherCommand] {
        records.map(projected).flatMap(\.availableCommands)
    }
    private func definition(_ t: PluginTool, plugin: String) -> ToolDefinition {
        ToolDefinition(name: "plugin_\(plugin)__\(t.name)", summary: t.description, inputSchema: t.inputSchema,
                       source: .plugins, effect: t.effect, writeKind: t.effect == .write ? .handoff : nil,
                       confirmation: t.confirmation, externallyExposable: false, agentExposable: false)
    }
    func adapter(named name: String, origin: CallerOrigin) -> (any ToolAdapter)? {
        guard case .launcher = origin else { return nil }
        for p in records where p.enabled && !p.needsConfiguration {
            if let t = p.manifest.tools.first(where: { "plugin_\(p.id)__\($0.name)" == name }),
               p.manifest.commands?.contains(where: { $0.tool == t.name }) == true {
                return PluginAdapter(definition: definition(t, plugin: p.id), executionTimeout: .seconds(t.timeoutSeconds ?? 20),
                                     pluginID: p.id, pluginName: p.manifest.name, toolName: t.name, manager: self)
            }
        }
        return nil
    }
    func acquire(_ id: String, requestID: String) async throws {
        while (active[id] ?? 0) > 0 {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !changing.contains(id), let p = records.first(where: { $0.id == id }), p.enabled && !p.needsConfiguration else {
            throw ToolError(.sourceDisabled, CoreLocalization.text("插件已停用或正在更新"))
        }
        active[id, default: 0] += 1; leases[requestID] = p
    }
    func release(_ id: String, requestID: String) {
        if leases.removeValue(forKey: requestID) != nil { active[id, default: 1] -= 1 }
    }
    func invoke(pluginID: String, tool: String, arguments: JSONValue, requestID: String, readback: Bool, output: JSONValue?) async throws -> JSONValue {
        guard let p = leases[requestID], p.id == pluginID,
              readback || records.first(where: { $0.id == pluginID })?.enabled == true else { throw ToolError(.sourceDisabled, CoreLocalization.text("插件已停用或正在更新")) }
        let directory = try Self.directory(pluginID, in: root)
        let entry = try PluginManifest.resource(p.manifest.entry, at: directory)
        let stateKey = "plugins.state.\(pluginID)"
        let currentState = store.codableSetting(stateKey, as: JSONValue.self) ?? [:]
        let payload: JSONValue = ["entry": .string(entry.path), "tool": .string(tool), "arguments": arguments,
                                  "requestID": .string(requestID), "configuration": .object(p.configuration),
                                  "state": currentState, "inputSchema": p.manifest.tools.first(where: { $0.name == tool })?.inputSchema ?? [:], "readback": .bool(readback), "output": output ?? .null]
        if !readback { try PluginArguments.validate(arguments, schema: payload["inputSchema"] ?? [:]) }
        let executable: String, workerArguments: [String]
        if p.manifest.apiVersion == 2 {
            executable = entry.path; workerArguments = []
        } else {
            guard let node = runtime.nodePath ?? (try? PluginProcess.executable("node")), let runner = runtime.runnerPath else {
                throw ToolError(.unavailable, CoreLocalization.text("此旧版 JavaScript 插件需要本机 Node.js 22+；请安装 Node 或更新为原生 API v2 插件。"))
            }
            executable = node; workerArguments = [runner]
        }
        let maxStateBytes = runtime.maxStateBytes
        return try await PluginWorker.run(executable: executable, arguments: workerArguments, directory: directory, payload: payload,
                                         saveState: { [store] value in
                                             let encoded = try JSONEncoder().encode(value)
                                             guard encoded.count <= maxStateBytes else {
                                                 throw ToolError(.invalidArguments, CoreLocalization.format("插件状态数据超过大小上限（%d KB）", max(1, maxStateBytes / 1024)))
                                             }
                                             store.setSetting(stateKey, String(decoding: encoded, as: UTF8.self))
                                         })
    }
}
private struct PluginAdapter: ToolAdapter {
    let definition: ToolDefinition
    let executionTimeout: Duration?
    var deduplicatesArguments: Bool { false }
    let pluginID: String
    let pluginName: String
    let toolName: String
    let manager: PluginManager
    func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        PluginConfirmation.preview(pluginName: pluginName, arguments: arguments)
    }
    func prepare(requestID: String) async throws { try await manager.acquire(pluginID, requestID: requestID) }
    func finish(requestID: String) async { await manager.release(pluginID, requestID: requestID) }
    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        let id = UUID().uuidString
        try await prepare(requestID: id)
        do { let output = try await execute(arguments, requestID: id); await finish(requestID: id); return output }
        catch { await finish(requestID: id); throw error }
    }
    func execute(_ arguments: JSONValue, requestID: String) async throws -> AdapterOutput {
        AdapterOutput(output: try await manager.invoke(pluginID: pluginID, tool: toolName, arguments: arguments, requestID: requestID, readback: false, output: nil))
    }
    func readback(_ arguments: JSONValue, output: AdapterOutput?, requestID: String) async -> JSONValue? {
        let manager = manager, pluginID = pluginID, toolName = toolName
        let value = try? await withTimeout(.seconds(20)) {
            try await manager.invoke(pluginID: pluginID, tool: toolName, arguments: arguments, requestID: requestID, readback: true, output: output?.output)
        }
        return value == .null ? nil : value
    }
}
