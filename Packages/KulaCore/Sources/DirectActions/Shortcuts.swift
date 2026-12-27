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
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ToolResult, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    guard !cancelled.withLock({ $0 }) else { return continuation.resume(throwing: CancellationError()) }
                    let launched: PluginProcessTree.Entry?
                    do { launched = try PluginProcessTree.launch(p) }
                    catch { return continuation.resume(throwing: error) }
                    let deadline = ContinuousClock.now + .milliseconds(Int(max(1, timeout * 1000)))
                    while p.isRunning && !cancelled.withLock({ $0 }) && ContinuousClock.now < deadline {
                        usleep(10_000)
                    }
                    // Reap the whole group before reporting, so no descendant keeps the pipes open.
                    // A timeout ends as the killed wrapper's non-zero status, never as a thrown error.
                    PluginProcessTree.terminate(p, launched: launched, wait: true)
                    let stdout = out.finish(), stderr = err.finish()
                    if cancelled.withLock({ $0 }) { continuation.resume(throwing: CancellationError()) }
                    else { continuation.resume(returning: ToolResult(status: p.terminationStatus, stdout: stdout, stderr: stderr)) }
                }
            }
            try Task.checkCancellation()
            return result
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}
