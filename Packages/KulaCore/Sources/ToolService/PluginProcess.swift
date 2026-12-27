import Foundation
import DirectActions
import Contracts
import Darwin

typealias PluginProcessTree = DirectActions.PluginProcessTree

/// Launcher scripts and plugin RPCs can outlive their originating window.
/// Close admission before taking the quit snapshot, including in-flight launches.
final class CommandProcessRegistry: @unchecked Sendable {
    static let shared = CommandProcessRegistry()
    private let lock = NSLock()
    private let active = NSHashTable<PluginProcessControl>.weakObjects()
    private var closed = false

    func register(_ control: PluginProcessControl) throws {
        try lock.withLock {
            guard !closed else { throw CancellationError() }
            active.add(control)
        }
    }

    func remove(_ control: PluginProcessControl) {
        lock.withLock { active.remove(control) }
    }

    func shutdown() async {
        let controls = lock.withLock {
            closed = true
            return active.allObjects
        }
        await withTaskGroup(of: Void.self) { group in
            for control in controls {
                group.addTask {
                    await withCheckedContinuation { reply in
                        DispatchQueue.global(qos: .utility).async {
                            control.stopAndWait()
                            reply.resume()
                        }
                    }
                }
            }
        }
    }
}

extension ToolService {
    /// Final application quit only. Per-window cancellation stays request-scoped.
    public static func shutdownCommandProcesses() async {
        await CommandProcessRegistry.shared.shutdown()
    }
}

/// Owns only plugin workers and short-lived CLI clients, never the external Orca Agent.
final class PluginProcessControl: @unchecked Sendable {
    /// A process this control launched, with the identity it had at launch time.
    private struct Registration {
        let process: Process
        let identity: PluginProcessTree.Entry?
    }
    private let lock = NSLock()
    private var processes: [Registration] = []
    private var children: [PluginProcessControl] = []
    private var cancelled = false
    private var timedOut = false
    private var signalled = false
    private var deadline: ContinuousClock.Instant?
    private var parentWorker: Process?
    private let registry: CommandProcessRegistry

    init(registry: CommandProcessRegistry = .shared) { self.registry = registry }

    fileprivate func stopAndWait() {
        cancel()
        for registration in lock.withLock({ processes }) {
            PluginProcessTree.terminate(registration.process, launched: registration.identity, wait: true)
        }
    }

    @discardableResult
    func launch(_ process: Process) throws -> PluginProcessTree.Entry? {
        lock.lock(); defer { lock.unlock() }
        if timedOut { throw ToolError(.timeout, CoreLocalization.text("进程执行超时")) }
        if cancelled { throw CancellationError() }
        try registry.register(self)
        let identity: PluginProcessTree.Entry?
        do { identity = try PluginProcessTree.launch(process) }
        catch {
            if processes.isEmpty { registry.remove(self) }
            throw error
        }
        processes.append(Registration(process: process, identity: identity))
        return identity
    }

    func unregister(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        processes.removeAll { $0.process === process }
        if processes.isEmpty { registry.remove(self) }
    }
    func setDeadline(_ deadline: ContinuousClock.Instant) {
        lock.withLock { self.deadline = min(self.deadline ?? deadline, deadline) }
    }
    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if let parentWorker, !parentWorker.isRunning { throw CancellationError() }
        if let deadline, ContinuousClock.now >= deadline { timedOut = true }
        if timedOut { throw ToolError(.timeout, CoreLocalization.text("进程执行超时")) }
        if cancelled { throw CancellationError() }
    }
    func withChild<T>(_ body: (PluginProcessControl) throws -> T) throws -> T {
        let child = PluginProcessControl(registry: registry)
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            if let deadline { child.setDeadline(deadline) }
            child.parentWorker = processes.first?.process
            children.append(child)
        }
        defer {
            child.cancel()
            lock.withLock { children.removeAll { $0 === child } }
        }
        return try body(child)
    }

    func cancel(timedOut: Bool = false) {
        lock.lock()
        cancelled = true; self.timedOut = self.timedOut || timedOut
        // Cancellation can arrive repeatedly. Signal only once, while the
        // reported reason may still be refined by a later call.
        let first = !signalled; signalled = true
        let launched = processes, nested = children
        lock.unlock()
        for child in nested { child.cancel(timedOut: timedOut) }
        guard first else { return }
        // An exited wrapper can still have live group members. The worker's
        // defer joins teardown before returning its result.
        for registration in launched {
            PluginProcessTree.terminate(registration.process, launched: registration.identity)
        }
    }
}

/// Pipe access that never blocks past cancellation or timeout. Reads and writes poll in short
/// slices and re-check the control state, so a descendant holding a pipe open after its parent
/// died can no longer keep the caller — and the ToolService write lock it holds — waiting.
enum PluginPipe {
    private static let sliceMilliseconds: Int32 = 50
    private static let chunkSize = 8192

    private static func descriptor(_ handle: FileHandle) -> Int32 {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        // Per-descriptor only: a peer that closed its read end must surface as EPIPE, never as a
        // SIGPIPE that would take down the whole app. Process-wide signal handling stays untouched.
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        return fd
    }

    private static func failure() -> ToolError {
        ToolError(.adapterFailure, CoreLocalization.text("进程管道读写失败"))
    }

    /// One available chunk; empty data means end of stream.
    static func read(_ handle: FileHandle, control: PluginProcessControl, worker: Process? = nil) throws -> Data {
        let fd = descriptor(handle)
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            try control.check()
            // Check before poll so a final buffered result always gets a read.
            let exited = worker?.isRunning == false
            var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiting, 1, sliceMilliseconds)
            if ready < 0 {
                if errno == EINTR { continue }
                throw failure()
            }
            if ready == 0 && exited { return Data() }
            if ready == 0 { continue }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                throw failure()
            }
            if count == 0 { return Data() }
            return Data(buffer[0..<count])
        }
    }

    /// Multiplex the two streams on the worker already running this command. A second
    /// blocking GCD job per command can starve both stderr readers and timeout timers.
    static func collect(_ streams: [FileHandle], process: Process, limit: Int,
                        control: PluginProcessControl) throws -> [Data] {
        var pipes = streams.map { pollfd(fd: descriptor($0), events: Int16(POLLIN), revents: 0) }
        var data = streams.map { _ in Data() }
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var drainBy: ContinuousClock.Instant?
        let count = nfds_t(pipes.count)
        while true {
            try control.check()
            if !process.isRunning {
                if pipes.allSatisfy({ $0.fd < 0 }) { return data }
                // An inherited writer cannot extend a finished command's lifetime
                // to its full install deadline. Preserve incomplete-output failures.
                if drainBy == nil { drainBy = .now + .seconds(2) }
                if let drainBy, ContinuousClock.now >= drainBy {
                    throw ToolError(.timeout, CoreLocalization.text("进程执行超时"))
                }
            }
            if pipes.allSatisfy({ $0.fd < 0 }) {
                usleep(5_000) // EOF can precede process exit.
                continue
            }
            let ready = poll(&pipes, count, sliceMilliseconds)
            if ready < 0 && errno == EINTR { continue }
            guard ready >= 0 else { throw failure() }
            for index in pipes.indices where pipes[index].fd >= 0 && pipes[index].revents != 0 {
                let n = Darwin.read(pipes[index].fd, &buffer, chunkSize)
                if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard n >= 0 else { throw failure() }
                if n == 0 { pipes[index].fd = -1; continue }
                guard data[index].count + n <= limit else {
                    throw ToolError(.adapterFailure, CoreLocalization.text("进程输出超出 512 KiB 上限"))
                }
                data[index].append(contentsOf: buffer.prefix(n))
            }
        }
    }

    static func write(_ data: Data, to handle: FileHandle, control: PluginProcessControl, worker: Process? = nil) throws {
        let fd = descriptor(handle)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                try control.check()
                if let worker, !worker.isRunning { throw failure() }
                var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&waiting, 1, sliceMilliseconds)
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw failure()
                }
                if ready == 0 { continue }
                let count = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if count < 0 {
                    // EPIPE means the reader is gone for good: report it instead of retrying.
                    if errno == EINTR || errno == EAGAIN { continue }
                    throw failure()
                }
                offset += count
            }
        }
    }
}

struct PluginCommandResult: Sendable {
    var stdout: String
    var stderr: String
    var exitCode: Int32
    var json: JSONValue { ["stdout": .string(stdout), "stderr": .string(stderr), "exitCode": .number(Double(exitCode))] }
}

enum PluginProcess {
    static let maxOutput = 512 * 1024
    static func environment() -> [String: String] {
        let env = ProcessInfo.processInfo.environment
        return ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "HOME": env["HOME"] ?? NSHomeDirectory(),
                "TMPDIR": NSTemporaryDirectory(), "LANG": env["LANG"] ?? "en_US.UTF-8"]
    }
    static func executable(_ name: String) throws -> String {
        let paths = name.hasPrefix("/") ? [name] : (environment()["PATH"] ?? "").split(separator: ":").map { "\($0)/\(name)" } + [NSHomeDirectory() + "/.local/bin/" + name]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw ToolError(.unavailable, CoreLocalization.format("未找到可执行程序：%@", String(describing: name)))
        }
        return path
    }
    /// Blocking work runs off the UI/actor. Both pipes drain concurrently to avoid deadlocks.
    static func commandSync(_ executable: String, _ arguments: [String], cwd: URL?, seconds: Double,
                            environment custom: [String: String]? = nil,
                            control: PluginProcessControl) throws -> PluginCommandResult {
        try control.check()
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(filePath: try self.executable(executable)); p.arguments = arguments
        p.environment = custom ?? environment(); p.currentDirectoryURL = cwd
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        let identity = try control.launch(p)
        control.setDeadline(.now + .seconds(seconds))
        defer {
            PluginProcessTree.terminate(p, launched: identity, wait: true)
            control.unregister(p)
            try? out.fileHandleForReading.close()
            try? err.fileHandleForReading.close()
        }
        let output = try PluginPipe.collect([out.fileHandleForReading, err.fileHandleForReading],
                                            process: p, limit: maxOutput, control: control)
        try control.check()
        return PluginCommandResult(stdout: String(decoding: output[0], as: UTF8.self),
                                   stderr: String(decoding: output[1], as: UTF8.self), exitCode: p.terminationStatus)
    }
    static func command(_ executable: String, _ arguments: [String], cwd: URL? = nil, seconds: Double = 60,
                        environment: [String: String]? = nil) async throws -> PluginCommandResult {
        let control = PluginProcessControl()
        return try await withTaskCancellationHandler {
            // Pipe polling and tree teardown block. Keep the cooperative executor available
            // for cancellation and timeouts while ZIP installs or other commands run.
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try commandSync(executable, arguments, cwd: cwd, seconds: seconds, environment: environment, control: control)
                    })
                }
            }
        } onCancel: { control.cancel() }
    }
}
