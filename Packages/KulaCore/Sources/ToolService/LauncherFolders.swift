import Foundation
import Contracts
import os

extension ToolService {
    public struct LauncherFileSelection: Sendable {
        public let folder: URL?
        public let preview: PreviewFile?
    }

    private static let selectionCache = OSAllocatedUnfairLock<(path: String, value: LauncherFileSelection, time: ContinuousClock.Instant)?>(initialState: nil)

    /// Share one metadata lookup between the preview shortcut and folder menu.
    public static func launcherFileSelection(at path: String) -> LauncherFileSelection {
        if let cached = selectionCache.withLock({ $0 }), cached.path == path,
           cached.time.duration(to: .now) < .seconds(1) { return cached.value }
        let original = URL(filePath: path, directoryHint: .notDirectory)
        let url = original.standardizedFileURL.resolvingSymlinksInPath()
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isRegularFileKey])
        let selection = LauncherFileSelection(
            folder: values?.isDirectory == true && values?.isPackage != true ? url : nil,
            preview: values?.isRegularFile == true ? PreviewFile(url: original) : nil
        )
        selectionCache.withLock { $0 = (path, selection, .now) }
        return selection
    }

    /// Packages (including .app bundles) keep their normal open behavior.
    public static func launcherFolder(at path: String) -> URL? {
        launcherFileSelection(at: path).folder
    }

    /// Empty input browses immediate children. Spotlight adds indexed descendants for a name search.
    /// Directory reads run off the UI thread; no private index or document-content scan is created.
    public static func searchLauncherFolder(_ folder: URL, query: String, excluded: [String],
                                            respectGitignore: Bool = true,
                                            limit: Int = 40, type: LauncherFileType = .all) async throws -> [SearchResult] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let children = try await Task.detached(priority: .userInitiated) {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: type == .all ? nil : [.contentTypeKey],
                                                        options: [.skipsHiddenFiles])
        }.value
        try Task.checkCancellation()
        var urls = children.filter {
            type.matches($0) && (text.isEmpty
                || $0.lastPathComponent.localizedStandardContains(text)
                || PinyinMatcher.matches(text, in: $0.lastPathComponent))
        }
        if !text.isEmpty {
            let paths = await LauncherFileMetadataSearch().run(text: text, scopes: [folder], timeout: .milliseconds(450), limit: limit * 4, type: type)
            urls += paths.map { URL(fileURLWithPath: $0) }
        }
        try Task.checkCancellation()
        let exclusions = LauncherFileExclusions(excluded)
        let root = folder.standardizedFileURL.path
        var seen = Set<String>()
        return urls.filter { url in
            let path = url.standardizedFileURL.path
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? nil
            return path.hasPrefix(root == "/" ? "/" : root + "/") &&
                !path.dropFirst(root.count).split(separator: "/").contains(where: { $0.hasPrefix(".") }) &&
                !exclusions.contains(path, isDirectory: isDir) &&
                (!respectGitignore || !GitignoreStack.isPathIgnored(path, boundaryRoot: root, isDirectory: isDir)) &&
                seen.insert(path).inserted
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(max(0, limit)).map { url in
                SearchResult(source: .file, target: TargetRef(kind: "file", identifier: url.path),
                             title: url.lastPathComponent,
                             subtitle: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                             actions: [.open, .revealInFinder])
            }
    }
}
