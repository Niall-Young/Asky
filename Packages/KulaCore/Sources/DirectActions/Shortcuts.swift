import Foundation
import Contracts
import os

public enum ShortcutRunState: Sendable, Equatable {
    case started
    case completed(output: String)
    case failed(message: String)
}

/// macOS Shortcuts via the system `shortcuts` command-line interface.
public enum ShortcutsService {
    static let tool = URL(fileURLWithPath: "/usr/bin/shortcuts")

    public static func list() async -> [String] {
        (try? await fetchList()) ?? []
    }

    /// Interactive refresh must distinguish an empty library from a failed command.
    public static func fetchList() async throws -> [String] {
        try parseList(await runTool(["list"]))
    }

    static func parseList(_ r: ToolResult) throws -> [String] {
        guard r.status == 0 else {
            let message = r.stderr.isEmpty ? CoreLocalization.format("退出码 %@", String(describing: r.status)) : r.stderr
            throw NSError(domain: "ShortcutsService", code: Int(r.status), userInfo: [NSLocalizedDescriptionKey: message])
        }
        return r.stdout.split(separator: "\n").map { String($0) }.filter { !$0.isEmpty }
    }

    public static func run(name: String, input: String? = nil) -> AsyncStream<ShortcutRunState> {
        AsyncStream { c in
            c.yield(.started)
            let task = Task {
                var inputFile: URL?
                var args = ["run", name]
                if let input {
                    let u = FileManager.default.temporaryDirectory.appendingPathComponent("kula-sc-\(UUID().uuidString).txt")
                    try? input.write(to: u, atomically: true, encoding: .utf8)
                    inputFile = u
                    args += ["--input-path", u.path]
                }
                let outFile = FileManager.default.temporaryDirectory.appendingPathComponent("kula-sc-out-\(UUID().uuidString)")
                args += ["--output-path", outFile.path]
                defer {
                    if let inputFile { try? FileManager.default.removeItem(at: inputFile) }
                    try? FileManager.default.removeItem(at: outFile)
                }
                do {
                    let r = try await runTool(args)
                    if r.status == 0 {
                        let values = try? outFile.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                        let out: String
                        if values?.isRegularFile == true, let size = values?.fileSize, size <= 1_048_576 {
                            out = (try? String(contentsOf: outFile, encoding: .utf8)) ?? r.stdout
                        } else {
                            out = r.stdout
                        }
                        c.yield(.completed(output: String(out.prefix(16 * 1024))))
                    } else {
                        c.yield(.failed(message: r.stderr.isEmpty ? CoreLocalization.format("退出码 %@", String(describing: r.status)) : r.stderr))
                    }
                } catch {
                    c.yield(.failed(message: error.localizedDescription))
                }
                c.finish()
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    struct ToolResult { var status: Int32; var stdout: String; var stderr: String }

    static func runTool(_ args: [String], executable: URL = tool, timeout: TimeInterval = 60) async throws -> ToolResult {
        let p = Process(), out = try CommandPipe(), err = try CommandPipe()
        p.executableURL = executable
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out.pipe
        p.standardError = err.pipe
        let state = OSAllocatedUnfairLock(
            initialState: (cancelled: false, launched: Optional<PluginProcessTree.Entry>.none)
        )
        return try await withTaskCancellationHandler {
            try state.withLock { current in
                guard !current.cancelled else { throw CancellationError() }
                try p.run()
                current.launched = PluginProcessTree.identity(of: p.processIdentifier)
            }
            let result = await withCheckedContinuation { (continuation: CheckedContinuation<ToolResult, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    let launched = state.withLock { $0.launched }
                    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                    timer.schedule(deadline: .now() + timeout)
                    timer.setEventHandler { PluginProcessTree.terminate(p, launched: launched) }
                    timer.resume()
                    p.waitUntilExit()
                    timer.cancel()
                    // A wrapper can exit on TERM before its child, or leave a pipe open on success.
                    // Reap its original group on the blocking queue before reporting completion.
                    if let launched, !PluginProcessTree.members(ofGroup: p.processIdentifier, startedAfter: launched).isEmpty {
                        PluginProcessTree.terminate(p, launched: launched, wait: true)
                    }
                    continuation.resume(returning: ToolResult(status: p.terminationStatus,
                                                               stdout: out.finish(), stderr: err.finish()))
                }
            }
            try Task.checkCancellation()
            return result
        } onCancel: {
            let launched = state.withLock { current -> PluginProcessTree.Entry? in
                current.cancelled = true
                return current.launched
            }
            DispatchQueue.global(qos: .utility).async {
                PluginProcessTree.terminate(p, launched: launched)
            }
        }
    }
}
