import Darwin
import Foundation
import Contracts
import os

public enum TerminalEvent: Sendable, Equatable {
    case stdout(String)
    case stderr(String)
    case exited(code: Int32, spilledOutput: URL?)
    case handedOffToTerminal
}

/// Runs an explicit, user-submitted command (never from AI without per-command authorization).
/// Output beyond `memoryLimit` bytes is streamed to a file; only a tail is kept in memory.
public final class TerminalRunner: Sendable {
    public static let interactiveCommands: Set<String> = [
        "vim", "vi", "nvim", "nano", "emacs", "top", "htop", "less", "more", "man", "ssh", "sftp", "ftp",
        "python", "python3", "node", "irb", "sqlite3", "mysql", "psql", "watch", "tmux", "screen", "claude",
    ]

    static let replCommands: Set<String> = ["python", "python3", "node", "irb", "sqlite3", "mysql", "psql"]

    public static func isInteractive(_ command: String) -> Bool {
        let parts = command.trimmingCharacters(in: .whitespaces).split(separator: " ")
        let exe = ((parts.first.map(String.init) ?? "") as NSString).lastPathComponent
        guard interactiveCommands.contains(exe) else { return false }
        // REPLs are only interactive without arguments (`python3 script.py` is fine).
        if replCommands.contains(exe) { return parts.count == 1 }
        return true
    }

    private struct ActiveProcess: @unchecked Sendable {
        let process: Process
        let launched: PluginProcessTree.Entry?
    }

    private final class LaunchRecord: @unchecked Sendable {
        var launched: PluginProcessTree.Entry?
    }

    private let process = OSAllocatedUnfairLock<ActiveProcess?>(initialState: nil)
    public let memoryLimit: Int
    public let spillDirectory: URL

    public static func pruneExpiredSpillLogs(in directory: URL) {
        Spill.prune(in: directory)
    }

    public init(memoryLimit: Int = 64 * 1024, spillDirectory: URL) {
        self.memoryLimit = memoryLimit
        self.spillDirectory = spillDirectory
    }

    public func run(_ command: String, workingDirectory: URL,
                    environment: [String: String]? = nil) -> AsyncStream<TerminalEvent> {
        AsyncStream { continuation in
            if Self.isInteractive(command) {
                continuation.yield(.handedOffToTerminal)
                continuation.finish()
                return
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-c", command]
            p.currentDirectoryURL = workingDirectory
            if let environment { p.environment = environment }
            p.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err

            DispatchQueue.global(qos: .utility).async { [spillDirectory] in
                Spill.prune(in: spillDirectory)
            }
            let spill = Spill(limit: memoryLimit, directory: spillDirectory)
            let readers = OutputReaders()
            let record = LaunchRecord()
            do {
                for (pipe, isErr) in [(out, false), (err, true)] {
                    try readers.watch(pipe.fileHandleForReading) { data in
                        guard spill.append(data) else { return }
                        let s = String(decoding: data, as: UTF8.self)
                        continuation.yield(isErr ? .stderr(s) : .stdout(s))
                    }
                }
                p.terminationHandler = { [process] proc in
                    let code = proc.terminationStatus
                    let launched = process.withLock { _ in record.launched }
                    if let launched,
                       !PluginProcessTree.members(ofGroup: proc.processIdentifier, startedAfter: launched).isEmpty {
                        PluginProcessTree.terminate(proc, launched: launched, wait: true)
                    }
                    process.withLock { current in
                        if current?.process === proc { current = nil }
                    }
                    readers.finish {
                        continuation.yield(.exited(code: code, spilledOutput: spill.finish()))
                        continuation.finish()
                    }
                }
                try process.withLock { current in
                    if let current { Self.stop(current.process, launched: current.launched) }
                    try p.run()
                    let identity = PluginProcessTree.identity(of: p.processIdentifier)
                    record.launched = identity
                    current = ActiveProcess(process: p, launched: identity)
                }
            } catch {
                p.terminationHandler = nil
                let message = CoreLocalization.format("无法启动命令：%@\n", String(describing: error.localizedDescription))
                readers.cancel()
                readers.finish {
                    continuation.yield(.stderr(message))
                    continuation.yield(.exited(code: -1, spilledOutput: nil))
                    continuation.finish()
                }
                return
            }

            continuation.onTermination = { [process] reason in
                if case .cancelled = reason {
                    let launched = process.withLock { _ in record.launched }
                    Self.stop(p, launched: launched)
                    readers.cancel()
                }
            }
        }
    }

    public var isRunning: Bool { process.withLock { $0?.process.isRunning == true } }

    /// Terminates the running command (SIGTERM, then SIGKILL after 300 ms).
    public func stop() {
        if let active = process.withLock({ $0 }) {
            Self.stop(active.process, launched: active.launched)
        }
    }

    /// Terminates the running command and waits synchronously for its process tree to exit.
    public func stopAndWait() {
        if let active = process.withLock({ $0 }) {
            PluginProcessTree.terminate(active.process, launched: active.launched, wait: true)
        }
    }

    /// Terminates the running command and awaits full process-tree cleanup off the cooperative pool.
    public func stopAndWait() async {
        let active = process.withLock { $0 }
        guard let active else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                PluginProcessTree.terminate(active.process, launched: active.launched, wait: true)
                continuation.resume()
            }
        }
    }

    private static func stop(_ p: Process, launched: PluginProcessTree.Entry?) {
        PluginProcessTree.terminate(p, launched: launched)
    }

    /// Sources are installed before launch. Their cancellation handlers run after the
    /// last read, even if the shell exited while a descendant was still writing.
    private final class OutputReaders: @unchecked Sendable {
        private let queue = DispatchQueue(label: "app.asky.terminal.output", qos: .utility)
        private let group = DispatchGroup()
        private var sources: [DispatchSourceRead] = []

        func watch(_ handle: FileHandle, receive: @escaping @Sendable (Data) -> Void) throws {
            let fd = handle.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw POSIXError(.EIO) }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            sources.append(source)
            group.enter()
            source.setEventHandler {
                var buffer = [UInt8](repeating: 0, count: 16_384)
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 { receive(Data(buffer.prefix(count))) }
                else if count == 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK) {
                    source.cancel()
                }
            }
            source.setCancelHandler { [group] in
                try? handle.close()
                group.leave()
            }
            source.resume()
        }

        func cancel() {
            for source in sources { source.cancel() }
        }

        func finish(_ completion: @escaping @Sendable () -> Void) {
            group.notify(queue: queue, execute: completion)
            queue.asyncAfter(deadline: .now() + .milliseconds(150)) { self.cancel() }
        }
    }

    /// Keeps up to `limit` bytes for live display; once exceeded, everything goes to a file.
    final class Spill: @unchecked Sendable {
        let limit: Int
        let directory: URL
        private let lock = NSLock()
        private var buffered = Data()
        private var file: FileHandle?
        private var url: URL?
        private var remaining = 16 * 1024 * 1024
        private var spilling = false
        private var finished = false

        static func prune(in directory: URL) {
            let manager = FileManager.default
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
            guard let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
            let cutoff = Date().addingTimeInterval(-86400)
            for file in files where file.lastPathComponent.hasPrefix("terminal-") && file.pathExtension == "log" {
                guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                      let modified = info.contentModificationDate, modified < cutoff else { continue }
                try? manager.removeItem(at: file)
            }
        }

        init(limit: Int, directory: URL) {
            self.limit = limit
            self.directory = directory
        }

        /// Returns true if the chunk should still be shown live.
        func append(_ data: Data) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard !finished else { return false }
            if !spilling, buffered.count + data.count <= min(limit, remaining) {
                buffered.append(data)
                return true
            }
            do {
                if !spilling {
                    spilling = true
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let u = directory.appendingPathComponent("terminal-\(UUID().uuidString).log")
                    try buffered.write(to: u)
                    file = try FileHandle(forWritingTo: u)
                    try file?.seekToEnd()
                    url = u
                    remaining -= buffered.count
                    buffered.removeAll()
                }
                if remaining > 0, let file {
                    let chunk = data.prefix(remaining)
                    try file.write(contentsOf: chunk)
                    remaining -= chunk.count
                }
            } catch {
                remaining = 0
            }
            return false
        }

        func finish() -> URL? {
            lock.lock(); defer { lock.unlock() }
            finished = true
            try? file?.close()
            return url
        }
    }
}
