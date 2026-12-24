import Foundation
import ToolService

// Keep blocking filesystem, process and database work off the cooperative pool.
func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result { try autoreleasepool(invoking: work) })
        }
    }
}

private func project(_ tree: URL, count: Int) throws -> [URL] {
    let fm = FileManager.default
    try fm.createDirectory(at: tree, withIntermediateDirectories: true)
    try fm.createDirectory(at: tree.appending(path: ".git"), withIntermediateDirectories: true)
    try Data("*.tmp\n".utf8).write(to: tree.appending(path: ".gitignore"))
    let folders = ["Sources", "Tests", "Resources", "Docs", "Modules", "build", "node_modules"]
    var files = [URL]()
    for d in 0..<(count / 100) {
        let dir = tree.appending(path: "Package\(d / 7)/\(folders[d % 7])/Components")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<100 {
            let n = d * 100 + i
            let ext = ["swift", "json", "ts", "md", "pdf", "tmp"][i % 6]
            let name = n == 0 ? "项目报告-42784.txt" : "ProjectRenderer-\(n).\(ext)"
            let url = dir.appending(path: name)
            try Data("// \(name)\n".utf8).write(to: url)
            files.append(url)
        }
    }
    return files
}

extension StressRun {
    func files() async throws {
        let count = full ? 30_000 : 5_000
        let tree = root.appending(path: "workspace").resolvingSymlinksInPath()
        let files = try await background { try project(tree, count: count) }
        let excluded = ["build", "node_modules"]
        let index = LocalFileIndex(cacheDirectory: root.appending(path: "cache"))
        let scan = StressProbe(ping: false)
        let start = Tick.now
        index.configure(scopes: [tree], excluded: excluded, allowProtectedFolders: true)
        while !index.hasReadySnapshot {
            if elapsed(start) > 60_000 { throw StressFailure("Index timeout: \(index.currentStatus)") }
            try await Task.sleep(for: .milliseconds(2))
        }
        guard case .ready(let indexed, _, _) = index.currentStatus,
              indexed > count / 2, indexed < count,
              index.searchCached("ProjectRenderer-5.tmp", limit: 1)?.isEmpty == true,
              index.searchCached("ProjectRenderer-500.swift", limit: 1)?.isEmpty == true else {
            throw StressFailure("Missing snapshot or ignored files indexed: \(index.currentStatus)")
        }
        rows.append(try await scan.finish("scan", [elapsed(start)], ["files": Double(count), "indexed": Double(indexed)]))

        let changes = try await background {
            var paths = [String]()
            for d in stride(from: 0, to: count / 100, by: 7) {
                let dir = files[d * 100].deletingLastPathComponent()
                try FileManager.default.removeItem(at: files[d * 100 + 1])
                try FileManager.default.moveItem(at: files[d * 100 + 2], to: dir.appending(path: "Renamed-\(d).ts"))
                try Data().write(to: dir.appending(path: "Created-\(d).md"))
                paths.append(dir.path)
            }
            return paths
        }
        let sync = StressProbe(ping: false)
        let rescan = Tick.now
        index.syncDirectories(changes)
        while index.searchCached("Renamed-", limit: count)?.count != changes.count ||
              index.searchCached("Created-", limit: count)?.count != changes.count ||
              index.searchCached("ProjectRenderer-1.json", limit: 1)?.contains(where: { $0.title == "ProjectRenderer-1.json" }) != false {
            if elapsed(rescan) > 10_000 { throw StressFailure("Incremental update incomplete") }
            try await Task.sleep(for: .milliseconds(2))
        }
        rows.append(try await sync.finish("rescan", [elapsed(rescan)], ["changes": Double(changes.count * 3)]))
        let queries: [(String, String, LauncherFileType)] = [
            ("exact", "ProjectRenderer-3.md", .all), ("fuzzy", "proj rend", .all),
            ("pinyin", "xiangmubaogao42784", .all), ("pdf", "Project", .pdf), ("miss", "absentzzz", .all)
        ]
        for (label, query, type) in queries {
            try await engine("query.\(label)", count: full ? 30 : 5) { _ in
                guard let results = index.searchCached(query, limit: 30, type: type),
                      results.isEmpty == (label == "miss"),
                      label != "pdf" || results.allSatisfy({ $0.title.hasSuffix(".pdf") })
                else { throw StressFailure("Unexpected file results for \(label)") }
                return results.count
            }
        }
        let matcher = LauncherFileExclusions(excluded + ["*.tmp", "**/generated/**"], homeDirectoryPath: root.path)
        let paths = files.map(\.path)
        try await engine("ignore", count: full ? 8 : 2) { _ in
            let hits = paths.reduce(0) { $0 + (matcher.contains($1, isDirectory: false) ? 1 : 0) }
            guard hits > 0, hits < count else { throw StressFailure("Exclusion checks failed") }
            return hits
        }
    }
}
