import Contracts
import Foundation
import os
import DirectActions

/// Confined to a worker queue. Short poll intervals bound cancellation even if the CLI
/// never reads its stdin or ignores SIGTERM. Callers opting into stderr must drain it and scrub diagnostics.
package final class LocalAIProcess {
    // Interactive login reads .zshrc as well as the profile. Ignore banners and logout output.
    package static let loadLoginPath = Task.detached(priority: .utility) {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        let paths = await probeLoginPath(shell: shell.hasPrefix("/") ? shell : "/bin/zsh")
        TerminalRunner.loginDirectories.withLock { $0 = paths }
    }

    static func probeLoginPath(shell: String, environment: [String: String] = TerminalRunner.sanitizedEnvironment()) async -> [String] {
        let bash = shell.hasSuffix("/bash") ? #"if [ -r "$HOME/.bashrc" ]; then . "$HOME/.bashrc"; fi; "# : ""
        let command = bash + #"/usr/bin/printf '\0'; /usr/bin/printenv PATH; /usr/bin/printf '\0'"#
        guard let result = try? await PluginProcess.command(shell, ["-ilc", command],
            cwd: FileManager.default.homeDirectoryForCurrentUser, seconds: 3, environment: environment),
            result.exitCode == 0 else { return [] }
        let fields = result.stdout.components(separatedBy: "\0")
        guard fields.count >= 3 else { return [] }
        return fields[fields.count - 2].split(separator: "\n").first?.split(separator: ":")
            .filter { $0.hasPrefix("/") }.map(String.init) ?? []
    }

    package static var searchPath: [String] { TerminalRunner.searchPath }

    package let workspace: URL
    let executable: URL
    private let timeout: TimeInterval
    private let uptime: () -> TimeInterval
    private let cancelled: OSAllocatedUnfairLock<Bool>
    private var deadline: TimeInterval
    private var absoluteDeadline: TimeInterval
    private var process: Process?
    private var launched: PluginProcessTree.Entry?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    private var readOffset = 0
    private var scanOffset = 0
    #if DEBUG
    private(set) var scannedBytes = 0
    #endif
    private var received = 0
    private var responseLimit = 32 * 1024 * 1024

    deinit {
        cleanup()
    }

    package init(_ executable: URL, timeout: TimeInterval, cancelled: OSAllocatedUnfairLock<Bool>,
                 uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        self.executable = executable
        self.timeout = timeout
        self.cancelled = cancelled
        self.uptime = uptime
        let now = uptime()
        absoluteDeadline = now + max(timeout * 4, 300)
        deadline = now + timeout
        workspace = FileManager.default.temporaryDirectory.appendingPathComponent("asky-ai-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
    }

    package func cleanup() {
        stop()
        try? FileManager.default.removeItem(at: workspace)
    }

    private func stop() {
        if let process { PluginProcessTree.terminate(process, launched: launched, wait: true) }
        finishInput()
        try? output?.close()
        output = nil
        process = nil
        launched = nil
        clearBuffer()
    }

    private func clearBuffer() {
        buffer.removeAll()
        readOffset = 0
        scanOffset = 0
    }

    package func start(_ arguments: [String], environment: [String: String] = [:],
                       inheriting: Set<String>? = nil, discardOutput: Bool = false,
                       stderr: Pipe? = nil, onExit: (@Sendable () -> Void)? = nil) throws {
        stop()
        try check()
        let child = Process(), stdin = Pipe(), stdout = Pipe()
        child.executableURL = executable
        child.arguments = arguments
        child.currentDirectoryURL = workspace
        var env = ProcessInfo.processInfo.environment
        if let inheriting { env = env.filter { inheriting.contains($0.key) } }
        env["PWD"] = workspace.path
        env["NO_COLOR"] = "1"
        env["PATH"] = ([executable.deletingLastPathComponent().path] + Self.searchPath).joined(separator: ":")
        child.environment = env.merging(environment) { _, new in new }
        child.standardInput = stdin
        if discardOutput { child.standardOutput = FileHandle.nullDevice } else { child.standardOutput = stdout }
        if let stderr { child.standardError = stderr } else { child.standardError = FileHandle.nullDevice }
        // A persistent CLI can die while a grandchild still owns stdout. In that
        // case the DispatchSourceRead used by Claude/Codex never receives EOF.
        // Publish the launch identity before even a very fast exit can use it.
        let bound = OSAllocatedUnfairLock<PluginProcessTree.Entry?>(initialState: nil)
        child.terminationHandler = { exited in
            onExit?()
            if let identity = bound.withLock({ $0 }) {
                PluginProcessTree.terminate(exited, launched: identity)
            }
        }
        do {
            launched = try bound.withLock { identity in
                identity = try PluginProcessTree.launch(child)
                return identity
            }
        } catch { throw LocalAIError.unavailable }
        process = child
        input = stdin.fileHandleForWriting
        output = discardOutput ? nil : stdout.fileHandleForReading
        let fd = stdin.fileHandleForWriting.fileDescriptor
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
    }

    private func check() throws {
        if cancelled.withLock({ $0 }) { throw CancellationError() }
        if uptime() >= min(deadline, absoluteDeadline) { throw LocalAIError.timeout }
    }

    package func finishInput() {
        try? input?.close()
        input = nil
    }

    package func send(_ frame: JSONValue) throws { try write(frame.canonicalData() + [10]) }

    package func write(_ data: Data) throws {
        guard let fd = input?.fileDescriptor else { throw LocalAIError.disconnected }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try check()
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), min(8192, bytes.count - offset))
                if n > 0 { offset += n }
                else if errno == EAGAIN || errno == EINTR { try read(timeout: 20) }
                else { throw LocalAIError.disconnected }
            }
        }
    }

    private func read(timeout: Int32 = 100) throws {
        try check()
        guard let output else { throw LocalAIError.disconnected }
        var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let n = poll(&descriptor, 1, timeout)
        if n == 0 || (n < 0 && errno == EINTR) { return }
        guard n > 0 else { throw LocalAIError.disconnected }
        var chunk = [UInt8](repeating: 0, count: 16_384)
        let bytesRead = chunk.withUnsafeMutableBytes { ptr in
            Darwin.read(output.fileDescriptor, ptr.baseAddress!, ptr.count)
        }
        if bytesRead < 0 {
            if errno == EINTR || errno == EAGAIN { return }
            throw LocalAIError.disconnected
        }
        if bytesRead == 0 {
            try? self.output?.close()
            self.output = nil
            return
        }
        try appendOutput(Data(chunk[0..<bytesRead]))
    }

    func appendOutput(_ data: Data) throws {
        received += data.count
        guard received <= responseLimit else { throw LocalAIError.tooLarge }
        if self.timeout > 30 { deadline = uptime() + self.timeout }
        buffer.append(data)
    }

    /// Persistent app-server sessions bound each control write independently.
    /// Their per-turn progress timers are managed by the caller.
    func beginResponse(limit: Int) {
        responseLimit = limit
        received = buffer.count - readOffset
        resetDeadline()
    }

    package func resetDeadline() {
        // Explicit requests begin a new budget. Receiving bytes can extend only the idle timer.
        let now = uptime()
        absoluteDeadline = now + max(timeout * 4, 300)
        deadline = now + timeout
    }

    package var outputDescriptor: Int32? { output?.fileDescriptor }
    package var running: Bool { process?.isRunning == true }

    package func availableFrames(readOutput: Bool) throws -> [JSONValue] {
        // Each event-driven drain is independent. Blocking reads retain their request budget.
        resetDeadline()
        if readOutput { try read(timeout: 0) }
        var frames: [JSONValue] = []
        while let value = try next(bufferedOnly: true) { frames.append(value) }
        received = buffer.count - readOffset
        return frames
    }

    package func next(bufferedOnly: Bool = false) throws -> JSONValue? {
        while true {
            if let frame = try nextFrame(atEOF: output == nil) { return frame }
            if bufferedOnly || output == nil { return nil }
            try read()
        }
    }

    /// The unconsumed prefix before scanOffset has already been checked for LF.
    func nextFrame(atEOF: Bool) throws -> JSONValue? {
        while true {
            try check()
            let newline = buffer[scanOffset...].firstIndex(of: 10)
            #if DEBUG
            scannedBytes += (newline.map { $0 + 1 } ?? buffer.endIndex) - scanOffset
            #endif
            guard let newline else {
                scanOffset = buffer.endIndex
                guard atEOF, readOffset < scanOffset else { return nil }
                let tail = Data(buffer[readOffset...])
                clearBuffer()
                return try JSONDecoder().decode(JSONValue.self, from: tail)
            }
            let data = Data(buffer[readOffset..<newline])
            readOffset = newline + 1
            if readOffset >= 64 * 1024 || readOffset == buffer.endIndex {
                buffer.removeSubrange(0..<readOffset)
                readOffset = 0
            }
            scanOffset = readOffset
            if !data.isEmpty { return try JSONDecoder().decode(JSONValue.self, from: data) }
        }
    }

    package func requireSuccess(accepted: Set<Int32> = [0]) throws {
        while process?.isRunning == true { try check(); usleep(10_000) }
        guard let status = process?.terminationStatus, accepted.contains(status) else { throw LocalAIError.unavailable }
    }

    package func exitStatus(_ arguments: [String], inheriting: Set<String>) throws -> Int32 {
        try start(arguments, inheriting: inheriting, discardOutput: true)
        finishInput()
        while process?.isRunning == true { try check(); usleep(10_000) }
        guard let process, process.terminationReason == .exit else { throw LocalAIError.unavailable }
        return process.terminationStatus
    }

    package func capture(_ arguments: [String], environment: [String: String] = [:],
                 inheriting: Set<String>? = nil, accepted: Set<Int32> = [0]) throws -> Data {
        try start(arguments, environment: environment, inheriting: inheriting)
        finishInput()
        while output != nil { try read() }
        try requireSuccess(accepted: accepted)
        return buffer
    }
}
