import Foundation
import Contracts
import os

extension ToolService {
    /// Query only Spotlight metadata. Filter and rank the gathered snapshot before applying
    /// the result limit, so recent cache files cannot crowd out an exact filename or folder.
    public static func searchLauncherFiles(query: String, scopes: [URL], excluded: [String],
                                           limit: Int = 8, timeout: Duration = .milliseconds(450)) async -> [SearchResult] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2, limit > 0, !scopes.isEmpty, !Task.isCancelled else { return [] }
        let paths = await LauncherFileMetadataSearch().run(text: text, scopes: scopes, timeout: timeout)
        guard !Task.isCancelled else { return [] }
        return await Task.detached(priority: .userInitiated) {
            LauncherFileRanking.results(paths: paths, query: text, excluded: excluded, limit: limit)
        }.value
    }
}

/// Pure snapshot processing; paths arrive newest first, which breaks equal-name-score ties.
enum LauncherFileRanking {
    static func results(paths: [String], query: String, excluded: [String], limit: Int) -> [SearchResult] {
        guard limit > 0 else { return [] }
        let normalize: (String) -> String = {
            $0.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        }
        let text = normalize(query)
        guard !text.isEmpty else { return [] }
        let exclusions = LauncherFileExclusions(excluded)
        var seen = Set<String>()
        var best: [(path: String, fileName: String, score: Double)] = []
        best.reserveCapacity(limit + 1)
        for path in paths {
            var isHiddenOrLibrary = false
            for segment in path.split(separator: "/") {
                if segment.hasPrefix(".") || segment == "Library" {
                    isHiddenOrLibrary = true
                    break
                }
            }
            guard !isHiddenOrLibrary,
                  !exclusions.contains(path),
                  seen.insert(path).inserted else { continue }
            let trimmedPath = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
            let fileName: String
            if let slash = trimmedPath.lastIndex(of: "/") {
                fileName = String(trimmedPath[trimmedPath.index(after: slash)...])
            } else {
                fileName = trimmedPath
            }
            let name = normalize(fileName)
            guard name.contains(text) else { continue }
            let words = name.split(whereSeparator: { " -_.".contains($0) })
            let score = name == text ? 1.0 : name.hasPrefix(text) ? 0.9 :
                words.contains(where: { $0.hasPrefix(text) }) ? 0.8 : 0.6
            // Keep only the best bounded batch while considering every gathered match.
            if best.count == limit, let lowest = best.last?.score, score <= lowest { continue }
            let index = best.firstIndex(where: { $0.score < score }) ?? best.endIndex
            if index < limit {
                best.insert((path, fileName, score), at: index)
                if best.count > limit { best.removeLast() }
            }
        }
        return best.map { entry in
            let url = URL(fileURLWithPath: entry.path)
            return SearchResult(source: .file, target: TargetRef(kind: "file", identifier: entry.path),
                                title: entry.fileName,
                                subtitle: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                                actions: [.open, .revealInFinder], score: entry.score)
        }
    }
}

struct LauncherFileExclusions {
    let absoluteExclusions: [String]
    let excludedNames: Set<Substring>

    init(_ excluded: [String]) {
        absoluteExclusions = excluded.filter { $0.hasPrefix("/") || $0.hasPrefix("~") }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }
        excludedNames = Set(excluded.filter { !$0.contains("/") && !$0.hasPrefix("~") }.map { $0[...] })
    }

    func contains(_ path: String) -> Bool {
        if !excludedNames.isEmpty && path.split(separator: "/").contains(where: { excludedNames.contains($0) }) {
            return true
        }
        return absoluteExclusions.contains { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") }
    }
}

/// Runs NSMetadataQuery on a dedicated background OperationQueue so gathering and result extraction
/// never stall @MainActor during typing.
final class LauncherFileMetadataSearch: @unchecked Sendable {
    private static let queryQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.asky.spotlight-search"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()

    private let finishBox = OSAllocatedUnfairLock<(@Sendable (Bool) -> Void)?>(initialState: nil)

    func run(text: String, scopes: [URL], timeout: Duration, limit: Int = 4000) async -> [String] {
        guard !Task.isCancelled else { return [] }
        return await withTaskCancellationHandler {
            await collect(text: text, scopes: scopes, timeout: timeout, limit: limit)
        } onCancel: {
            self.finishBox.withLock { $0 }?(true)
        }
    }

    private final class QueryState: @unchecked Sendable {
        let lock = OSAllocatedUnfairLock<Bool>(initialState: false)
        let query = NSMetadataQuery()
        var observer: NSObjectProtocol?
        var deadline: Task<Void, Never>?
    }

    private func collect(text: String, scopes: [URL], timeout: Duration, limit: Int) async -> [String] {
        guard !Task.isCancelled else { return [] }
        return await withCheckedContinuation { continuation in
            let queue = Self.queryQueue
            let state = QueryState()
            state.query.operationQueue = queue
            state.query.searchScopes = scopes
            state.query.predicate = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, text)
            state.query.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]

            let finishOnQueue: @Sendable (Bool) -> Void = { cancelled in
                queue.addOperation {
                    let alreadyFinished = state.lock.withLock { finished -> Bool in
                        if finished { return true }
                        finished = true
                        return false
                    }
                    guard !alreadyFinished else { return }
                    state.query.disableUpdates()
                    var paths: [String] = []
                    if !cancelled {
                        let count = min(limit, state.query.resultCount)
                        paths.reserveCapacity(count)
                        for i in 0..<count {
                            if let item = state.query.result(at: i) as? NSMetadataItem,
                               let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                                paths.append(path)
                            }
                        }
                    }
                    state.query.stop()
                    if let obs = state.observer { NotificationCenter.default.removeObserver(obs) }
                    state.observer = nil
                    state.deadline?.cancel()
                    state.deadline = nil
                    self.finishBox.withLock { $0 = nil }
                    continuation.resume(returning: paths)
                }
            }

            self.finishBox.withLock { $0 = finishOnQueue }
            state.observer = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering,
                object: state.query,
                queue: queue
            ) { _ in
                finishOnQueue(false)
            }
            queue.addOperation {
                guard state.query.start() else { finishOnQueue(true); return }
                state.deadline = Task {
                    do { try await Task.sleep(for: timeout) } catch { return }
                    finishOnQueue(false)
                }
            }
        }
    }
}
