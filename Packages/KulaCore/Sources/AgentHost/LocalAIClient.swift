import Contracts
import Foundation
import os
import ToolService

/// One private working directory per probe or completion. Never invoke a login shell.
struct LocalAIClient: Sendable {
    let provider: LocalAIProvider
    let executable: URL?
    init(_ provider: LocalAIProvider, executable: URL? = nil) {
        self.provider = provider
        self.executable = executable ?? Self.locate(provider)
    }

    static func locate(_ provider: LocalAIProvider) -> URL? {
        let names = provider == .cursor ? ["cursor-agent", "agent"] : [provider.rawValue]
        for name in names {
            for directory in LocalAIProcess.searchPath {
                let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: url.path), url.isFileURL,
                   (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                    return url
                }
            }
        }
        return nil
    }

    func run<T: Sendable>(timeout: TimeInterval, _ body: @escaping @Sendable (LocalAIProcess) throws -> T) async throws -> T {
        guard let executable else { throw LocalAIError.missing }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        let session = try LocalAIProcess(executable, timeout: timeout, cancelled: cancelled)
                        defer { session.cleanup() }
                        return try body(session)
                    })
                }
            }
        } onCancel: { cancelled.withLock { $0 = true } }
    }
}
