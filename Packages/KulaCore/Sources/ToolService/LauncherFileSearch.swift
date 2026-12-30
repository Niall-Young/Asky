import Foundation
import Contracts
import os
import UniformTypeIdentifiers

/// Use the same content type hierarchy for indexed results and direct folder browsing.
public enum LauncherFileType: CaseIterable, Sendable {
    case all, file, folder, image, video, audio, pdf

    private var contentType: UTType? {
        switch self {
        case .all: nil
        case .file, .folder: .folder
        case .image: .image
        case .video: .movie
        case .audio: .audio
        case .pdf: .pdf
        }
    }

    package func matches(_ url: URL) -> Bool {
        guard let contentType else { return true }
        guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType else { return false }
        return type.conforms(to: contentType) != (self == .file)
    }

    func predicate(matching name: NSPredicate) -> NSPredicate {
        guard let contentType else { return name }
        let type = NSPredicate(format: "%K == %@", NSMetadataItemContentTypeTreeKey, contentType.identifier)
        return NSCompoundPredicate(andPredicateWithSubpredicates: [
            name, self == .file ? NSCompoundPredicate(notPredicateWithSubpredicate: type) : type
        ])
    }
}

extension ToolService {
    /// Query only Spotlight metadata. Runs a fast filename-prefix query first (~15–20ms) so exact
    /// and prefix matches render immediately without waiting on full-home substring scans.
    public static func searchLauncherFiles(
        query: String,
        scopes: [URL],
        excluded: [String],
        respectGitignore: Bool = true,
        limit: Int = 8,
        timeout: Duration = .milliseconds(450),
        type: LauncherFileType = .all,
        onPreview: (@Sendable ([SearchResult]) async -> Void)? = nil
    ) async -> [SearchResult] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2, limit > 0, !scopes.isEmpty, !Task.isCancelled else { return [] }
        let start = ContinuousClock.now
        let prefixBudget = min(timeout, .milliseconds(150))
        let prefixPaths = await LauncherFileMetadataSearch().run(
            text: text,
            scopes: scopes,
            timeout: prefixBudget,
            type: type, matchMode: .prefix
        )
        guard !Task.isCancelled else { return [] }
        let prefixResults = await Task.detached(priority: .userInitiated) {
            LauncherFileRanking.results(paths: prefixPaths, query: text, excluded: excluded,
                                        respectGitignore: respectGitignore, limit: limit)
        }.value
        guard !Task.isCancelled else { return [] }
        // Every prefix hit scores >= 0.9, outranking any non-prefix substring hit (<= 0.8).
        if prefixResults.count >= limit {
            return prefixResults
        }
        if !prefixResults.isEmpty {
            await onPreview?(prefixResults)
        }
        let elapsed = start.duration(to: .now)
        let remaining = timeout - elapsed
        guard remaining > .milliseconds(15), !Task.isCancelled else {
            return prefixResults
        }
        let containsPaths = await LauncherFileMetadataSearch().run(
            text: text,
            scopes: scopes,
            timeout: remaining,
            type: type, matchMode: .contains
        )
        guard !Task.isCancelled else { return [] }
        if containsPaths.isEmpty {
            return prefixResults
        }
        let combined = prefixPaths + containsPaths
        return await Task.detached(priority: .userInitiated) {
            LauncherFileRanking.results(paths: combined, query: text, excluded: excluded,
                                        respectGitignore: respectGitignore, limit: limit)
        }.value
    }
}

/// Pure snapshot processing; paths arrive newest first, which breaks equal-name-score ties.
enum LauncherFileRanking {
    static func results(paths: [String], query: String, excluded: [String],
                        respectGitignore: Bool = true, limit: Int) -> [SearchResult] {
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
            if respectGitignore && GitignoreStack.isPathIgnored(trimmedPath) { continue }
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

/// Runs each NSMetadataQuery on its own serial background OperationQueue so cancelled intermediate
/// keystrokes never block newer queries and gathering never stalls @MainActor during typing.
final class LauncherFileMetadataSearch: @unchecked Sendable {
    enum MatchMode: Sendable {
        case prefix
        case contains
        case recentlyUsed
    }

    private let finishBox = OSAllocatedUnfairLock<(cancelled: Bool, finish: (@Sendable (Bool) -> Void)?)>(
        initialState: (cancelled: false, finish: nil)
    )

    func run(
        text: String,
        scopes: [URL],
        timeout: Duration,
        limit: Int = 4000,
        type: LauncherFileType = .all,
        matchMode: MatchMode = .contains
    ) async -> [String] {
        guard !Task.isCancelled else { return [] }
        return await withTaskCancellationHandler {
            await collect(text: text, scopes: scopes, timeout: timeout, limit: limit, type: type, matchMode: matchMode)
        } onCancel: {
            let finish = self.finishBox.withLock { state -> (@Sendable (Bool) -> Void)? in
                state.cancelled = true
                return state.finish
            }
            finish?(true)
        }
    }

    private final class QueryState: @unchecked Sendable {
        let lock = OSAllocatedUnfairLock<Bool>(initialState: false)
        let query = NSMetadataQuery()
        var observer: NSObjectProtocol?
        var deadline: Task<Void, Never>?
    }

    private static func isHiddenOrLibraryPath(_ path: String) -> Bool {
        for segment in path.split(separator: "/") {
            if segment.hasPrefix(".") || segment == "Library" {
                return true
            }
        }
        return false
    }

    private func collect(
        text: String,
        scopes: [URL],
        timeout: Duration,
        limit: Int,
        type: LauncherFileType,
        matchMode: MatchMode
    ) async -> [String] {
        guard !Task.isCancelled else { return [] }
        return await withCheckedContinuation { continuation in
            let queue = OperationQueue()
            queue.name = "com.asky.spotlight-search"
            queue.maxConcurrentOperationCount = 1
            queue.qualityOfService = .userInitiated

            let state = QueryState()
            state.query.operationQueue = queue
            state.query.searchScopes = scopes
            let name: NSPredicate
            let dateKey = matchMode == .recentlyUsed ? NSMetadataItemLastUsedDateKey : NSMetadataItemFSContentChangeDateKey
            switch matchMode {
            case .recentlyUsed:
                name = NSPredicate(format: "%K >= %@", dateKey, Date(timeIntervalSinceNow: -90 * 86400) as NSDate)
                state.query.sortDescriptors = [NSSortDescriptor(key: dateKey, ascending: false)]
            case .prefix:
                name = NSPredicate(format: "%K BEGINSWITH[cd] %@", NSMetadataItemFSNameKey, text)
            case .contains:
                name = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, text)
            }

            state.query.predicate = type.predicate(matching: name)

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
                        let total = state.query.resultCount
                        let scanCap = min(total, max(limit * 3, 12_000))
                        var candidates: [(path: String, timestamp: TimeInterval, order: Int)] = []
                        candidates.reserveCapacity(min(limit, total))
                        for i in 0..<scanCap {
                            guard candidates.count < limit else { break }
                            guard let item = state.query.result(at: i) as? NSMetadataItem,
                                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                                  !Self.isHiddenOrLibraryPath(path) else { continue }
                            let date = (item.value(forAttribute: dateKey) as? Date)?.timeIntervalSinceReferenceDate ?? -.infinity
                            candidates.append((path, date, i))
                        }
                        candidates.sort { lhs, rhs in
                            if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
                            return lhs.order < rhs.order
                        }
                        paths = candidates.map(\.path)
                    }
                    state.query.stop()
                    if let obs = state.observer { NotificationCenter.default.removeObserver(obs) }
                    state.observer = nil
                    state.deadline?.cancel()
                    state.deadline = nil
                    self.finishBox.withLock { $0.finish = nil }
                    continuation.resume(returning: paths)
                }
            }

            let cancelledEarly = self.finishBox.withLock { state -> Bool in
                if state.cancelled { return true }
                state.finish = finishOnQueue
                return false
            }
            if cancelledEarly {
                continuation.resume(returning: [])
                return
            }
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
