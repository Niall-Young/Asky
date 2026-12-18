import Foundation
import os

// MARK: - Chunked Head-Only / Bounded-Image URLSession Delegate

final class LinkStreamDelegate: NSObject, URLSessionDataDelegate, Sendable {
    enum Kind: Sendable {
        case html(maxBytes: Int)
        case image(maxBytes: Int)
        case json(maxBytes: Int)
    }

    private struct TaskState {
        let kind: Kind
        var data = Data()
        var response: HTTPURLResponse?
        var finished = false
        var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    }

    private let redirects: PublicPageRedirects
    private let policy: PublicFetchPolicy
    private let state = OSAllocatedUnfairLock(initialState: [Int: TaskState]())
    private static let headCloseBytes = Array("</head>".utf8)

    init(policy: PublicFetchPolicy = .shared) {
        self.policy = policy
        self.redirects = PublicPageRedirects(policy: policy)
        super.init()
    }

    func fetch(request: URLRequest, on session: URLSession, kind: Kind) async throws -> (Data, HTTPURLResponse) {
        let task = session.dataTask(with: request)
        let id = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldResumeCancelled = state.withLock { tasks -> Bool in
                    if Task.isCancelled { return true }
                    tasks[id] = TaskState(kind: kind, continuation: continuation)
                    return false
                }
                if shouldResumeCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                task.resume()
            }
        } onCancel: {
            let continuation = state.withLock { tasks -> CheckedContinuation<(Data, HTTPURLResponse), Error>? in
                guard var entry = tasks.removeValue(forKey: id), !entry.finished else { return nil }
                entry.finished = true
                return entry.continuation
            }
            task.cancel()
            continuation?.resume(throwing: CancellationError())
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        redirects.urlSession(session, task: task, willPerformHTTPRedirection: response,
                             newRequest: request, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let id = dataTask.taskIdentifier
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let finalURL = http.url, policy.allows(finalURL) else {
            fail(taskID: id, error: URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }
        let allowed = state.withLock { tasks -> Bool in
            guard var entry = tasks[id], !entry.finished else { return false }
            let mime = http.mimeType?.lowercased() ?? ""
            switch entry.kind {
            case .html:
                guard mime == "text/html" || mime == "application/xhtml+xml" else { return false }
            case .image(let maxBytes):
                if http.expectedContentLength > Int64(maxBytes) { return false }
                if mime.hasPrefix("text/") || mime == "application/json" || mime == "application/javascript" || mime == "application/xhtml+xml" {
                    return false
                }
            case .json(let maxBytes):
                if http.expectedContentLength > Int64(maxBytes) { return false }
                if mime == "text/html" || mime == "application/xhtml+xml" { return false }
            }
            entry.response = http
            tasks[id] = entry
            return true
        }
        if allowed {
            completionHandler(.allow)
        } else {
            fail(taskID: id, error: URLError(.badServerResponse))
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        enum Action {
            case keepGoing
            case complete(CheckedContinuation<(Data, HTTPURLResponse), Error>, Data, HTTPURLResponse)
            case fail(CheckedContinuation<(Data, HTTPURLResponse), Error>, Error)
        }

        let action = state.withLock { tasks -> Action in
            guard var entry = tasks[id], !entry.finished else { return .keepGoing }
            let oldCount = entry.data.count
            entry.data.append(data)
            switch entry.kind {
            case .html(let maxBytes):
                let reachedCap = entry.data.count >= maxBytes
                let foundHeadClose = Self.containsHeadClose(in: entry.data, from: max(0, oldCount - 8))
                if reachedCap || foundHeadClose {
                    if reachedCap && entry.data.count > maxBytes {
                        entry.data = entry.data.prefix(maxBytes)
                    }
                    entry.finished = true
                    let continuation = entry.continuation
                    entry.continuation = nil
                    tasks[id] = entry
                    if let continuation, let response = entry.response {
                        return .complete(continuation, entry.data, response)
                    }
                } else {
                    tasks[id] = entry
                }
                return .keepGoing

            case .image(let maxBytes), .json(let maxBytes):
                if entry.data.count > maxBytes {
                    entry.finished = true
                    let continuation = entry.continuation
                    entry.continuation = nil
                    tasks[id] = entry
                    if let continuation {
                        return .fail(continuation, URLError(.dataLengthExceedsMaximum))
                    }
                } else {
                    tasks[id] = entry
                }
                return .keepGoing
            }
        }

        switch action {
        case .keepGoing:
            break
        case .complete(let continuation, let payload, let response):
            dataTask.cancel()
            continuation.resume(returning: (payload, response))
        case .fail(let continuation, let error):
            dataTask.cancel()
            continuation.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        let entry = state.withLock { tasks -> TaskState? in
            guard var existing = tasks.removeValue(forKey: id), !existing.finished else { return nil }
            existing.finished = true
            return existing
        }
        guard let continuation = entry?.continuation else { return }
        if let error {
            continuation.resume(throwing: error)
        } else if let response = entry?.response {
            continuation.resume(returning: (entry?.data ?? Data(), response))
        } else {
            continuation.resume(throwing: URLError(.badServerResponse))
        }
    }

    private func fail(taskID: Int, error: Error) {
        let continuation = state.withLock { tasks -> CheckedContinuation<(Data, HTTPURLResponse), Error>? in
            guard var entry = tasks.removeValue(forKey: taskID), !entry.finished else { return nil }
            entry.finished = true
            return entry.continuation
        }
        continuation?.resume(throwing: error)
    }

    /// Case-insensitive ASCII search for `</head>` starting near the newly arrived chunk.
    private static func containsHeadClose(in data: Data, from start: Int) -> Bool {
        let needle = headCloseBytes
        let count = data.count
        guard count >= needle.count, start < count else { return false }
        let limit = count - needle.count
        guard start <= limit else { return false }
        return data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            for i in start...limit {
                if ptr[i] == 0x3C && ptr[i + 1] == 0x2F { // "</"
                    var matched = true
                    for j in 2..<needle.count {
                        var b = ptr[i + j]
                        if b >= 0x41 && b <= 0x5A { b += 32 } // ASCII tolower
                        if b != needle[j] { matched = false; break }
                    }
                    if matched { return true }
                }
            }
            return false
        }
    }
}
