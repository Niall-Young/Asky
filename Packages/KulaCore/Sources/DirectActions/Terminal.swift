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
    package static let loginDirectories = OSAllocatedUnfairLock(initialState: [String]())

    package static var searchPath: [String] {
        buildSearchPath(
            home: FileManager.default.homeDirectoryForCurrentUser.path,
            inherited: (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init),
            loginDirectories: loginDirectories.withLock { $0 }
        )
    }

    /// Version-managed Node bins (`nvm`, `fnm`) come before hard-coded package-manager paths.
    /// Interactive shells prepend them during startup, and a stale global install (for example
    /// an older Homebrew `claude` lacking current CLI flags) must not shadow the active version
    /// when the login-shell probe is unavailable or times out.
    package static func buildSearchPath(home: String, inherited: [String], loginDirectories: [String]) -> [String] {
        let nodeBins = ["/.nvm/versions/node", "/.fnm/node-versions", "/.local/share/fnm/node-versions",
                        "/Library/Application Support/fnm/node-versions", "/.local/share/mise/installs/node",
                        "/.asdf/installs/nodejs"]
            .flatMap { root -> [String] in
                let versions = (try? FileManager.default.contentsOfDirectory(atPath: home + root)) ?? []
                return versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                    .map { home + root + "/" + $0 + (root.contains("fnm") ? "/installation/bin" : "/bin") }
            }
        // Explicit PATH entries stay authoritative when version-managed bins are available,
        // except for the two global package-manager directories also present in the fallback
        // list below. Those are deliberately demoted so a stale global CLI cannot shadow the
        // version-managed one. Without any version manager the inherited order is left intact.
        let globalInstallDirectories: Set<String> = ["/opt/homebrew/bin", "/usr/local/bin"]
        func normalizedDirectory(_ directory: String) -> String {
            directory.count > 1 && directory.hasSuffix("/") ? String(directory.dropLast()) : directory
        }
        let inherited = nodeBins.isEmpty ? inherited
            : inherited.filter { !globalInstallDirectories.contains(normalizedDirectory($0)) }
        let paths = loginDirectories + inherited + nodeBins + [
            home + "/.local/bin", home + "/go/bin", home + "/.opencode/bin", home + "/.bun/bin",
            home + "/.npm-global/bin", "/opt/homebrew/bin", "/usr/local/bin",
            "/Applications/Codex.app/Contents/Resources", "/Applications/ChatGPT.app/Contents/Resources",
            home + "/.volta/bin", home + "/.local/share/mise/shims", home + "/.asdf/shims",
            home + "/.cargo/bin", home + "/.local/share/uv/bin",
            "/usr/bin", "/bin"
        ]
        var seen = Set<String>()
        return paths.filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }

    public static let interactiveCommands: Set<String> = [
        "vim", "vi", "nvim", "nano", "emacs", "top", "htop", "less", "more", "man", "ssh", "sftp", "ftp",
        "python", "python3", "node", "irb", "sqlite3", "mysql", "psql", "watch", "tmux", "screen", "claude",
    ]

    static let replCommands: Set<String> = ["python", "python3", "node", "irb", "sqlite3", "mysql", "psql"]

    private static let baseAllowedEnvironmentKeys: Set<String> = [
        "PATH", "HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "SSH_AUTH_SOCK",
        "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
        "http_proxy", "https_proxy", "all_proxy", "no_proxy",
        "XDG_CONFIG_HOME",
    ]

    /// Returns true when an environment variable name carries host credentials, dynamic loader hooks,
    /// or secret tokens that must never leak to child CLI processes.
    public static func isForbiddenEnvironmentKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let upper = trimmed.uppercased()
        if upper.hasPrefix("ASKY_") || upper.hasPrefix("KULAHERE_") || upper.hasPrefix("DYLD_") {
            return true
        }
        if upper == "API_KEY" || upper.hasSuffix("_API_KEY") || upper.hasSuffix("_KEY") {
            return true
        }
        if upper == "TOKEN" || upper.hasSuffix("_TOKEN") {
            return true
        }
        if upper == "SECRET" || upper.hasSuffix("_SECRET") {
            return true
        }
        if upper == "CREDENTIAL" || upper.hasSuffix("_CREDENTIAL") || upper == "PASSWORD" || upper.hasSuffix("_PASSWORD") {
            return true
        }
        return false
    }

    /// Constructs a sanitized child-process environment from a safe allowlist while forcibly stripping
    /// `ASKY_*`, `KULAHERE_*`, `DYLD_*`, `*_API_KEY`, `*_KEY`, `*_TOKEN`, and `*_SECRET`.
    public static func sanitizedEnvironment(
        from source: [String: String] = ProcessInfo.processInfo.environment,
        allowedKeys: [String] = []
    ) -> [String: String] {
        let extraAllowed = Set(
            allowedKeys
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !isForbiddenEnvironmentKey($0) }
        )
        var result: [String: String] = [:]
        for (key, value) in source {
            guard !isForbiddenEnvironmentKey(key) else { continue }
            let upper = key.uppercased()
            if baseAllowedEnvironmentKeys.contains(key)
                || baseAllowedEnvironmentKeys.contains(upper)
                || upper.hasPrefix("LC_")
                || extraAllowed.contains(key)
            {
                result[key] = value
            }
        }
        if result["PATH"] == nil {
            result["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        }
        if result["HOME"] == nil {
            result["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        }
        if result["TMPDIR"] == nil {
            result["TMPDIR"] = NSTemporaryDirectory()
        }
        if result["LANG"] == nil {
            result["LANG"] = "en_US.UTF-8"
        }
        return result
    }

    /// Length of `buf` excluding any trailing UTF-8 lead byte (1–3 bytes) whose continuation bytes
    /// have not all arrived in the current pipe read chunk.
    public static func completeUTF8PrefixLength(_ buf: Data) -> Int {
        let len = buf.count
        guard len > 0 else { return 0 }
        let maxLookback = min(3, len)
        for back in 1...maxLookback {
            let idx = len - back
            let byte = buf[buf.startIndex + idx]
            if (byte & 0xC0) == 0x80 {
                continue
            }
            let needed: Int
            switch byte {
            case 0xC2...0xDF: needed = 2
            case 0xE0...0xEF: needed = 3
            case 0xF0...0xF4: needed = 4
            default: needed = 1
            }
            return needed > back ? idx : len
        }
        return len
    }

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
            // Never forward Asky's full process environment (credentials, DYLD hooks) to a user shell.
            var env = environment ?? Self.sanitizedEnvironment()
            if environment == nil { env["PATH"] = Self.searchPath.joined(separator: ":") }
            p.environment = env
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
                    let identity = try PluginProcessTree.launch(p)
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
            let carry = UTF8Carry()
            source.setEventHandler {
                var buffer = [UInt8](repeating: 0, count: 16_384)
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    if let complete = carry.push(Data(buffer.prefix(count))) { receive(complete) }
                } else if count == 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK) {
                    source.cancel()
                }
            }
            source.setCancelHandler { [group] in
                // Flush any trailing bytes of an incomplete sequence exactly once at end of stream.
                if let rest = carry.flush() { receive(rest) }
                try? handle.close()
                group.leave()
            }
            source.resume()
        }

        func cancel() {
            for source in sources { source.cancel() }
        }

        /// Holds the 1–3 trailing bytes of a UTF-8 sequence split across pipe reads.
        /// Confined to the serial reader queue.
        private final class UTF8Carry: @unchecked Sendable {
            private var pending = Data()

            func push(_ chunk: Data) -> Data? {
                pending.append(chunk)
                let cut = TerminalRunner.completeUTF8PrefixLength(pending)
                guard cut > 0 else { return nil }
                let complete = pending.prefix(cut)
                pending = Data(pending.dropFirst(cut))
                return Data(complete)
            }

            func flush() -> Data? {
                guard !pending.isEmpty else { return nil }
                defer { pending.removeAll() }
                return pending
            }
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
