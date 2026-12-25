import Foundation
import Testing
@testable import ToolService

@Suite struct LauncherFileSearchTests {
    @Test func recursiveRescanKeepsReadersResponsiveAndPurgesSparseBranches() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let wide = root.appending(path: "Tree/Nested")
        try FileManager.default.createDirectory(at: wide, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<2_000 { try Data().write(to: wide.appending(path: "snapshot-\(i).txt")) }
        let index = LocalFileIndex(cacheDirectory: nil)
        index.configure(scopes: [root], excluded: [], allowProtectedFolders: true)
        for _ in 0..<200 where !index.hasReadySnapshot { try await Task.sleep(for: .milliseconds(25)) }
        // The index stores realpath roots. Foundation shortens /private/var to /var.
        let anchor = try #require(LocalFileCrawlPolicy.canonicalPath(wide.appending(path: "snapshot-999.txt").path))
        #expect(index.searchCached(anchor, limit: 1)?.first?.target.identifier == anchor)
        #expect(index.searchCached(anchor, limit: 1, type: .folder) == [])

        let additions = wide.appending(path: "Delta/Branch")
        try FileManager.default.createDirectory(at: additions, withIntermediateDirectories: true)
        for i in 0..<300 { try Data().write(to: additions.appending(path: "增量-\(i).pdf")) }
        let overlay = try #require(LocalFileCrawlPolicy.canonicalPath(additions.appending(path: "增量-22.pdf").path))
        let writer = Task.detached {
            for _ in 0..<3 { index.syncDirectories([root.path], recursive: true) }
        }
        var longest = Duration.zero
        for _ in 0..<100 {
            let start = ContinuousClock.now
            let ready = index.hasReadySnapshot
            let hit = index.searchCached(anchor, limit: 1)
            longest = max(longest, start.duration(to: .now))
            #expect(ready && hit?.first?.target.identifier == anchor)
            try await Task.sleep(for: .milliseconds(1))
        }
        await writer.value
        #expect(longest < .milliseconds(250))
        #expect(index.searchCached(overlay, limit: 1, type: .pdf)?.first?.target.identifier == overlay)
        #expect(index.searchCached("增量", limit: 400)?.count == 300)
        try FileManager.default.removeItem(at: root.appending(path: "Tree"))
        try Data().write(to: root.appending(path: "Tree"))
        index.syncDirectories([root.path], recursive: true)
        #expect(index.searchCached("增量", limit: 1) == [])
        #expect(index.searchCached("snapshot", limit: 1) == [])
        #expect(index.searchCached("Tree", limit: 1, type: .file)?.first?.title == "Tree")
    }

    @Test func indexChangeHandlerCanBeReplacedDuringNotification() {
        let index = LocalFileIndex(cacheDirectory: nil)
        index.onChanged = { [weak index] in index?.onChanged = nil }
        index.configure(scopes: [], excluded: [], allowProtectedFolders: false)
        #expect(index.onChanged == nil)
    }

    @Test func folderTypeFilteringPrecedesLimitAndDoesNotGuessFromFolderNames() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "a.png"), withIntermediateDirectories: true)
        for file in ["b.txt", "c.pdf", "d.png", "e.mov", "f.mp3"] {
            try Data().write(to: root.appending(path: file))
        }
        for (type, name) in [(LauncherFileType.folder, "a.png"), (.file, "b.txt"), (.pdf, "c.pdf"),
                             (.image, "d.png"), (.video, "e.mov"), (.audio, "f.mp3")] {
            let rows = try await ToolService.searchLauncherFolder(root, query: "", excluded: [], limit: 1, type: type)
            #expect(rows.map(\.title) == [name])
        }
    }

    @Test func excludedRecentCachesCannotStarveExactFolder() {
        let caches = (0..<100).map { "/Users/test/Library/Application Support/orca/orca-cache-\($0).json" }
        let paths = caches + ["/Users/test/work/2026-orca-cli.md", "/Users/test/orca"]
        let rows = LauncherFileRanking.results(paths: paths, query: "orca", excluded: [], limit: 8)
        #expect(rows.map(\.title) == ["orca", "2026-orca-cli.md"])
    }

    @Test func relevancePrecedesRecencyAndLimit() {
        let partials = (0..<100).map { "/Users/test/work/notes-orca-\($0).md" }
        let rows = LauncherFileRanking.results(paths: partials + ["/Users/test/orca-tools", "/Users/test/Orca"],
                                               query: "ORCA", excluded: [], limit: 2)
        #expect(rows.map(\.title) == ["Orca", "orca-tools"])
        #expect(rows.first?.score == 1)
    }

    @Test func exclusionsRespectNamesAndPathBoundaries() {
        let paths = ["/Users/test/node_modules/orca.js", "/Users/test/.git/orca", "/Users/test/.hidden/orca",
                     "/Users/test/orca/Asky/build/NSAppearanceNameDarkAqua-orca.png",
                     "/Users/test/orca/DerivedData/orca-1/orca.png",
                     "/Users/test/private/orca", "/Users/test/private-copy/orca", "/Users/test/orca"]
        let rows = LauncherFileRanking.results(paths: paths, query: "orca",
                                               excluded: ["node_modules", "build", "DerivedData", "/Users/test/private"], limit: 8)
        #expect(rows.map(\.target.identifier) == ["/Users/test/private-copy/orca", "/Users/test/orca"])
    }

    @Test func equalMatchesKeepRecencyAndDeduplicate() {
        let paths = ["/new/orca.md", "/new/orca.md", "/old/orca.md"]
        #expect(LauncherFileRanking.results(paths: paths, query: "orca", excluded: [], limit: 8)
            .map(\.target.identifier) == ["/new/orca.md", "/old/orca.md"])
        #expect(LauncherFileRanking.results(paths: paths, query: "orca", excluded: [], limit: 0).isEmpty)
        #expect(LauncherFileRanking.results(paths: paths, query: "orca", excluded: ["/"], limit: 8).isEmpty)
    }

    @Test func disabledScopesAndCancelledSearchReturnNothing() async {
        #expect(await ToolService.searchLauncherFiles(query: "orca", scopes: [], excluded: []).isEmpty)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await ToolService.searchLauncherFiles(query: "orca", scopes: [URL(fileURLWithPath: "/")], excluded: [])
        }
        task.cancel()
        #expect(await task.value.isEmpty)
    }

    @Test func recentItemsRespectScopeExclusionsTypeAndLiveChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = root.appending(path: "Files")
        try FileManager.default.createDirectory(at: files.appending(path: "build"), withIntermediateDirectories: true)
        for (offset, name) in ["old.pdf", "new.pdf", "note.txt", ".secret.pdf", "build/skip.pdf"].enumerated() {
            let file = files.appending(path: name)
            try Data().write(to: file)
            let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(offset))
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        let index = LocalFileIndex(cacheDirectory: root.appending(path: "Cache"))
        let policy = LocalFileCrawlPolicy(scopes: [files], excluded: ["build"], allowProtectedFolders: true)
        index.configure(scopes: [files], excluded: ["build"], allowProtectedFolders: true)
        for _ in 0..<100 where !index.hasReadySnapshot { try await Task.sleep(for: .milliseconds(25)) }
        let all = index.recentlyModified(policy: policy, limit: 10, type: .all)
        #expect(all.map(\.title) == ["note.txt", "new.pdf", "old.pdf"])
        #expect(index.recentlyModified(policy: policy, limit: 1, type: .pdf).map(\.title) == ["new.pdf"])
        #expect(index.recentlyModified(policy: policy, limit: 10, type: .folder).isEmpty)
        #expect(index.searchCached("", limit: 5, requireRootThreshold: true) == [])
        let restricted = LocalFileCrawlPolicy(scopes: [files], excluded: ["build", "note.txt"], allowProtectedFolders: true)
        #expect(index.recentlyModified(policy: restricted, limit: 10, type: .all).isEmpty)
        try FileManager.default.removeItem(at: files.appending(path: "new.pdf"))
        try Data().write(to: files.appending(path: "latest.pdf"))
        index.syncDirectories([files.path])
        #expect(index.recentlyModified(policy: policy, limit: 3, type: .pdf).map(\.title) == ["latest.pdf", "old.pdf"])
    }

    @Test func localFileIndexBuildsMmapSnapshotAndDiscoversLiveAdditionsRenamesAndDeletions() async throws {
        let workspace = FileManager.default.temporaryDirectory.appending(path: "asky-local-index-\(UUID().uuidString)")
        let scopeDir = workspace.appending(path: "Scope", directoryHint: .isDirectory)
        let cacheDir = workspace.appending(path: "Cache", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: workspace) }

        try FileManager.default.createDirectory(at: scopeDir.appending(path: "orca"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scopeDir.appending(path: "build"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scopeDir.appending(path: "SampleTool.app/Contents"), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: scopeDir.appending(path: "build/NSAppearanceNameDarkAqua-orca.png"))
        try Data("plist".utf8).write(to: scopeDir.appending(path: "SampleTool.app/Contents/Info.plist"))
        try Data("readme".utf8).write(to: scopeDir.appending(path: "orca/README.md"))

        let index = LocalFileIndex(cacheDirectory: cacheDir)
        index.configure(
            scopes: [scopeDir],
            excluded: ["node_modules", "build", "DerivedData"],
            allowProtectedFolders: true
        )

        for _ in 0..<60 where !index.hasReadySnapshot {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(index.hasReadySnapshot)
        #expect(index.includesProtectedFolders)

        // Excluded build directory and internal .app bundle files must never appear.
        let orcaHits = try #require(index.searchCached("orca", limit: 8, requireRootThreshold: true))
        #expect(orcaHits.map(\.title) == ["orca"])
        #expect(index.searchCached("or", limit: 8, requireRootThreshold: true) == [])
        #expect(index.searchCached("SampleTool", limit: 8)?.map(\.title) == ["SampleTool.app"])
        // A watcher event inside a package must obey the same traversal boundary as the crawl.
        index.syncDirectories([scopeDir.appending(path: "SampleTool.app/Contents").path])
        #expect(index.searchCached("Info.plist", limit: 8)?.isEmpty == true)

        // Reloading a fresh LocalFileIndex against the same cacheDirectory maps file-index-v1.bin in <1ms.
        let reloaded = LocalFileIndex(cacheDirectory: cacheDir)
        reloaded.configure(
            scopes: [scopeDir],
            excluded: ["node_modules", "build", "DerivedData"],
            allowProtectedFolders: true
        )
        #expect(reloaded.hasReadySnapshot)
        #expect(reloaded.searchCached("orca", limit: 5)?.map(\.title) == ["orca"])

        // Allow multiple 1.5s coalescing windows on a busy host. Each poll
        // still returns as soon as the live stream has delivered the change.
        // 1. Live file creation + PDF/type filter + Chinese Pinyin via real macOS FSEvents.
        let pdfURL = scopeDir.appending(path: "BrandNewInvoice2026.pdf")
        let cnURL = scopeDir.appending(path: "项目架构说明.md")
        let nestedDir = scopeDir.appending(path: "FreshRepo/src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try Data("pdf".utf8).write(to: pdfURL)
        try Data("cn".utf8).write(to: cnURL)
        try Data("swift".utf8).write(to: nestedDir.appending(path: "InstantFeature.swift"))

        for _ in 0..<150 {
            if index.searchCached("BrandNewInvoice", limit: 5, type: .pdf)?.first?.title == "BrandNewInvoice2026.pdf",
               index.searchCached("InstantFeature", limit: 5)?.first?.title == "InstantFeature.swift",
               index.searchCached("架构", limit: 5, requireRootThreshold: true)?.first?.title == "项目架构说明.md" {
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(index.searchCached("BrandNewInvoice", limit: 5, type: .pdf)?.map(\.title) == ["BrandNewInvoice2026.pdf"])
        #expect(index.searchCached("BrandNewInvoice", limit: 5, type: .folder)?.isEmpty == true)
        #expect(index.searchCached("InstantFeature", limit: 5)?.map(\.title) == ["InstantFeature.swift"])
        #expect(index.searchCached("架构", limit: 5, requireRootThreshold: true)?.map(\.title) == ["项目架构说明.md"])
        #expect(index.searchCached("xiangmujiagou", limit: 5)?.map(\.title) == ["项目架构说明.md"])

        // 2. Live rename: old name disappears, new name appears immediately.
        let renamedURL = scopeDir.appending(path: "FinalApprovedInvoice2026.pdf")
        try FileManager.default.moveItem(at: pdfURL, to: renamedURL)
        for _ in 0..<150 {
            if index.searchCached("FinalApprovedInvoice", limit: 5)?.first?.title == "FinalApprovedInvoice2026.pdf",
               index.searchCached("BrandNewInvoice", limit: 5)?.isEmpty == true {
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(index.searchCached("BrandNewInvoice", limit: 5)?.isEmpty == true)
        #expect(index.searchCached("FinalApprovedInvoice", limit: 5)?.map(\.title) == ["FinalApprovedInvoice2026.pdf"])

        // 3. Live folder deletion: entire subtree vanishes immediately.
        try FileManager.default.removeItem(at: scopeDir.appending(path: "FreshRepo"))
        for _ in 0..<150 {
            if index.searchCached("InstantFeature", limit: 5)?.isEmpty == true {
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(index.searchCached("InstantFeature", limit: 5)?.isEmpty == true)
    }

    @Test func globPatternsExcludeTempFilesCachesAndMultiSegmentWorktrees() {
        let patterns = [
            "*.tmp", "*.temp",
            "**/tmp/**", "**/temp/**",
            "**/[Cc]ache/**", "**/[Cc]aches/**",
            "**/conductor/workspaces/**"
        ]
        let exclusions = LauncherFileExclusions(patterns, homeDirectoryPath: "/Users/test")

        #expect(exclusions.contains("/Users/test/docs/draft-orca.tmp", isDirectory: false))
        #expect(exclusions.contains("/Users/test/docs/draft-orca.temp", isDirectory: false))
        #expect(exclusions.contains("/Users/test/project/Cache/orca.png", isDirectory: false))
        #expect(exclusions.contains("/Users/test/project/cache", isDirectory: true))
        #expect(exclusions.contains("/Users/test/project/Caches/index.db", isDirectory: false))
        #expect(exclusions.contains("/Users/test/project/tmp/scratch.md", isDirectory: false))
        #expect(!exclusions.contains("/Users/test/project/tmp", isDirectory: false))
        #expect(exclusions.contains("/Users/test/conductor/workspaces/repo-a/orca.swift", isDirectory: false))
        #expect(exclusions.contains("/Users/test/conductor/workspaces", isDirectory: true))
        #expect(!exclusions.contains("/Users/test/conductor/README.md", isDirectory: false))
        #expect(!exclusions.contains("/Users/test/orca/Asky/README.md", isDirectory: false))

        let tildeExclusions = LauncherFileExclusions(["~/Downloads/*.tmp", "~/Projects/secret-dir"], homeDirectoryPath: "/Users/test")
        #expect(tildeExclusions.contains("/Users/test/Downloads/installer.tmp", isDirectory: false))
        #expect(!tildeExclusions.contains("/Users/test/Documents/installer.tmp", isDirectory: false))
        #expect(tildeExclusions.contains("/Users/test/Projects/secret-dir/note.md", isDirectory: false))
    }

    @Test func localFileIndexRespectsGitignoreDotIgnoreNegationAndToggle() async throws {
        let workspace = FileManager.default.temporaryDirectory.appending(path: "asky-gitignore-\(UUID().uuidString)")
        let scopeDir = workspace.appending(path: "Scope", directoryHint: .isDirectory)
        let cacheDir = workspace.appending(path: "Cache", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: workspace) }

        // 1. Git repository with `.git/info/exclude`, `.gitignore` (anchored, unanchored, negation), and nested `.gitignore`.
        let repo = scopeDir.appending(path: "Repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo.appending(path: ".git/info"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo.appending(path: "artifacts"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo.appending(path: "logs"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo.appending(path: "src/sub"), withIntermediateDirectories: true)

        try Data("local_secret.txt\n".utf8).write(to: repo.appending(path: ".git/info/exclude"))
        let rootGitignore = """
        # Build outputs and generated sources
        /artifacts/
        *.generated.swift
        logs/**
        !logs/keep_audit.log
        """
        try Data(rootGitignore.utf8).write(to: repo.appending(path: ".gitignore"))
        try Data("draft_only.md\n".utf8).write(to: repo.appending(path: "src/sub/.gitignore"))

        try Data("ok".utf8).write(to: repo.appending(path: "src/RealFeature.swift"))
        try Data("gen".utf8).write(to: repo.appending(path: "src/Mock.generated.swift"))
        try Data("art".utf8).write(to: repo.appending(path: "artifacts/BundleOut.bin"))
        try Data("drop".utf8).write(to: repo.appending(path: "logs/debug_drop.log"))
        try Data("keep".utf8).write(to: repo.appending(path: "logs/keep_audit.log"))
        try Data("sec".utf8).write(to: repo.appending(path: "local_secret.txt"))
        try Data("sub".utf8).write(to: repo.appending(path: "src/sub/draft_only.md"))

        // 2. Non-git folder: stray `.gitignore` must NOT hide user files, while `.ignore` always applies.
        let plainDir = scopeDir.appending(path: "PlainNotes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
        try Data("*.md\n".utf8).write(to: plainDir.appending(path: ".gitignore"))
        try Data("ignored_by_dotignore.txt\n".utf8).write(to: plainDir.appending(path: ".ignore"))
        try Data("note".utf8).write(to: plainDir.appending(path: "KeptOutsideGit.md"))
        try Data("skip".utf8).write(to: plainDir.appending(path: "ignored_by_dotignore.txt"))

        // 3. Git worktree (`.git` is a regular file rather than a directory) also activates `.gitignore`.
        let worktree = scopeDir.appending(path: "WorktreeRepo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try Data("gitdir: /tmp/fake-gitdir\n".utf8).write(to: worktree.appending(path: ".git"))
        try Data("worktree_build_out.txt\n".utf8).write(to: worktree.appending(path: ".gitignore"))
        try Data("wt-skip".utf8).write(to: worktree.appending(path: "worktree_build_out.txt"))
        try Data("wt-keep".utf8).write(to: worktree.appending(path: "WorktreeMain.swift"))

        let index = LocalFileIndex(cacheDirectory: cacheDir)
        index.configure(
            scopes: [scopeDir],
            excluded: ["*.tmp", "**/[Cc]ache/**"],
            allowProtectedFolders: true,
            respectGitignore: true
        )
        for _ in 0..<80 where !index.hasReadySnapshot {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(index.hasReadySnapshot)

        #expect(index.searchCached("RealFeature", limit: 5)?.map(\.title) == ["RealFeature.swift"])
        #expect(index.searchCached("keep_audit", limit: 5)?.map(\.title) == ["keep_audit.log"])
        #expect(index.searchCached("KeptOutsideGit", limit: 5)?.map(\.title) == ["KeptOutsideGit.md"])
        #expect(index.searchCached("WorktreeMain", limit: 5)?.map(\.title) == ["WorktreeMain.swift"])

        #expect(index.searchCached("Mock.generated", limit: 5)?.isEmpty == true)
        #expect(index.searchCached("BundleOut", limit: 5)?.isEmpty == true)
        #expect(index.searchCached("debug_drop", limit: 5)?.isEmpty == true)
        #expect(index.searchCached("local_secret", limit: 5)?.isEmpty == true)
        #expect(index.searchCached("draft_only", limit: 5)?.isEmpty == true)
        #expect(index.searchCached("ignored_by_dotignore", limit: 5)?.isEmpty == true)
        #expect(index.searchCached("worktree_build_out", limit: 5)?.isEmpty == true)

        // Turning off `respectGitignore` rebuilds and exposes previously gitignored files.
        index.configure(
            scopes: [scopeDir],
            excluded: ["*.tmp", "**/[Cc]ache/**"],
            allowProtectedFolders: true,
            respectGitignore: false
        )
        for _ in 0..<80 {
            if index.searchCached("Mock.generated", limit: 5)?.first?.title == "Mock.generated.swift" {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(index.searchCached("Mock.generated", limit: 5)?.map(\.title) == ["Mock.generated.swift"])
        #expect(index.searchCached("BundleOut", limit: 5)?.map(\.title) == ["BundleOut.bin"])
        #expect(index.searchCached("ignored_by_dotignore", limit: 5)?.map(\.title) == ["ignored_by_dotignore.txt"])
    }

    @Test func metadataSearchHandlesImmediateCancellationWindowWithoutHanging() async {
        let scope = FileManager.default.temporaryDirectory
        for iteration in 0..<20 {
            let search = LauncherFileMetadataSearch()
            let task = Task {
                await search.run(
                    text: "asky-nonexistent-\(iteration)",
                    scopes: [scope],
                    timeout: .seconds(5),
                    limit: 100,
                    type: .all,
                    matchMode: .contains
                )
            }
            if iteration % 2 == 0 {
                task.cancel()
            } else {
                try? await Task.sleep(for: .microseconds(300))
                task.cancel()
            }
            let start = ContinuousClock.now
            let result = await task.value
            let elapsed = start.duration(to: .now)
            #expect(result.isEmpty)
            #expect(elapsed < .seconds(2))
        }
    }
}
