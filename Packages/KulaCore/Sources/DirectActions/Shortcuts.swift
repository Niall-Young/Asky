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
                        let out = (try? String(contentsOf: outFile, encoding: .utf8)) ?? r.stdout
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

    static func runTool(_ args: [String]) async throws -> ToolResult {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = tool
        p.arguments = args
        p.standardOutput = out
        p.standardError = err
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try cancelled.withLock { stopped in
                guard !stopped else { throw CancellationError() }
                try p.run()
            }
            let result = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ToolResult, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    let group = DispatchGroup()
                    let stdoutBox = OSAllocatedUnfairLock<Result<String, Error>?>(initialState: nil)
                    let stderrBox = OSAllocatedUnfairLock<Result<String, Error>?>(initialState: nil)
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let r = Result { try drain(out.fileHandleForReading) }
                        stdoutBox.withLock { $0 = r }
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let r = Result { try drain(err.fileHandleForReading) }
                        stderrBox.withLock { $0 = r }
                        group.leave()
                    }
                    p.waitUntilExit()
                    group.wait()
                    continuation.resume(with: Result {
                        let outText = try stdoutBox.withLock { $0 }!.get()
                        let errText = try stderrBox.withLock { $0 }!.get()
                        return ToolResult(status: p.terminationStatus, stdout: outText, stderr: errText)
                    })
                }
            }
            try Task.checkCancellation()
            return result
        } onCancel: {
            cancelled.withLock { stopped in
                stopped = true
                if p.isRunning {
                    p.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                    }
                }
            }
        }
    }

    private static func drain(_ handle: FileHandle) throws -> String {
        var data = Data()
        while let chunk = try handle.read(upToCount: 16384), !chunk.isEmpty {
            data.append(chunk.prefix(min(chunk.count, 1024 * 1024 - data.count)))
        }
        return String(decoding: data, as: UTF8.self)
    }
}
