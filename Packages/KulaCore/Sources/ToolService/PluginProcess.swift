import Foundation
import DirectActions
import Contracts
import Darwin

typealias PluginProcessTree = DirectActions.PluginProcessTree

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
    @discardableResult
    func launch(_ process: Process) throws -> PluginProcessTree.Entry? {
        lock.lock(); defer { lock.unlock() }
        if timedOut { throw ToolError(.timeout, CoreLocalization.text("进程执行超时")) }
        if cancelled { throw CancellationError() }
        var before = timeval()
        gettimeofday(&before, nil)
        try process.run()
        let identity = Self.launchBound(process.processIdentifier, before: before)
        processes.append(Registration(process: process, identity: identity))
        return identity
    }

    /// A fast shell can already be reaped when Process.run returns. In that case only,
    /// keep the pre-spawn lower bound for its still-live group. Every member is checked
    /// against its own start time before signalling. A new leader invalidates the bound.
    static func launchBound(_ pid: pid_t, before: timeval) -> PluginProcessTree.Entry? {
        if let entry = PluginProcessTree.identity(of: pid) { return entry }
        guard pid > 1, pid != getpgrp(), before.tv_sec > 0,
              kill(pid, 0) == -1, errno == ESRCH, killpg(pid, 0) == 0 else { return nil }
        return PluginProcessTree.Entry(pid: pid, parent: getpid(), group: pid,
                                       startSeconds: UInt64(before.tv_sec), startMicroseconds: UInt64(before.tv_usec))
    }

    func unregister(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        processes.removeAll { $0.process === process }
    }
    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if timedOut { throw ToolError(.timeout, CoreLocalization.text("进程执行超时")) }
        if cancelled { throw CancellationError() }
    }
    func withChild<T>(_ body: (PluginProcessControl) throws -> T) throws -> T {
        let child = PluginProcessControl()
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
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
        // A timer and a defer both land here: snapshotting and signalling happen once, while the
        // reported reason may still be refined by a later call.
        let first = !signalled; signalled = true
        let launched = processes, nested = children
        lock.unlock()
        for child in nested { child.cancel(timedOut: timedOut) }
        guard first else { return }
        // Every launched process, not only the running ones: a child that already exited on its
        // own still has a process group whose members keep our pipes open.
        for registration in launched {
            let p = registration.process, pid = p.processIdentifier
            let identity = registration.identity
            // Without a launch identity the group cannot be tied back to this launch, so nothing
            // beyond the direct child is signalled.
            let tree = identity.map { PluginProcessTree.members(ofGroup: pid, startedAfter: $0) } ?? []
            if let identity { PluginProcessTree.signal([identity], SIGTERM) }
            else if p.isRunning { p.terminate() }
            PluginProcessTree.signal(tree, SIGTERM)
            // A shell blocked on a TERM-resistant foreground child defers its trap.
            // Reap those children first, leaving the leader time to run the handler
            // before the final group rescan also collects anything the trap launches.
            if let identity {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.35) {
                    guard p.isRunning else { return }
                    let remaining = PluginProcessTree.members(ofGroup: pid, startedAfter: identity)
                    PluginProcessTree.signal(remaining, SIGKILL)
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                // Rescan with the same launch identity before escalating to SIGKILL so grandchildren
                // spawned inside a TERM trap cannot escape; recycled pids are still excluded.
                let refreshed = identity.map { PluginProcessTree.members(ofGroup: pid, startedAfter: $0) } ?? []
                var mergedByPID: [pid_t: PluginProcessTree.Entry] = [:]
                for entry in tree { mergedByPID[entry.pid] = entry }
                for entry in refreshed { mergedByPID[entry.pid] = entry }
                if let identity { PluginProcessTree.signal([identity], SIGKILL) }
                PluginProcessTree.signal(Array(mergedByPID.values), SIGKILL)
            }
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
    static func read(_ handle: FileHandle, control: PluginProcessControl) throws -> Data {
        let fd = descriptor(handle)
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            try control.check()
            var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiting, 1, sliceMilliseconds)
            if ready < 0 {
                if errno == EINTR { continue }
                throw failure()
            }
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

    /// Drains to end of stream, keeping the per-stream size limit.
    static func drain(_ handle: FileHandle, limit: Int, control: PluginProcessControl) throws -> Data {
        var data = Data()
        while true {
            let chunk = try read(handle, control: control)
            if chunk.isEmpty { return data }
            guard data.count + chunk.count <= limit else {
                control.cancel()
                throw ToolError(.adapterFailure, CoreLocalization.text("进程输出超出 512 KiB 上限"))
            }
            data.append(chunk)
        }
    }

    static func write(_ data: Data, to handle: FileHandle, control: PluginProcessControl) throws {
        let fd = descriptor(handle)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                try control.check()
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
        // Always armed, even after the direct child exited: a surviving descendant can still hold
        // both pipes open, and only this deadline keeps the drain from waiting on it forever.
        // Use a DispatchSourceTimer so cancelling it immediately releases `control`, `p`, and both pipes.
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        timer.schedule(deadline: .now() + seconds)
        timer.setEventHandler { control.cancel(timedOut: true) }
        timer.resume()
        let group = DispatchGroup(), stderr = PluginDataBox()
        group.enter()
        DispatchQueue.global().async {
            stderr.result = Result { try PluginPipe.drain(err.fileHandleForReading, limit: maxOutput, control: control) }
            group.leave()
        }
        let stdout = Result { try PluginPipe.drain(out.fileHandleForReading, limit: maxOutput, control: control) }
        group.wait()
        // Cancellation escalates to SIGKILL, so reaping stays bounded even when draining failed.
        p.waitUntilExit()
        timer.cancel()
        // The wrapper may have exited just as a descendant was being launched.
        // Let the tree cleanup perform its own identity-bound rescan before returning.
        if let identity {
            PluginProcessTree.terminate(p, launched: identity, wait: true)
        }
        control.unregister(p)
        try? out.fileHandleForReading.close()
        try? err.fileHandleForReading.close()
        let output = try stdout.get(), diagnostic = try stderr.result!.get()
        try control.check()
        return PluginCommandResult(stdout: String(decoding: output, as: UTF8.self),
                                   stderr: String(decoding: diagnostic, as: UTF8.self), exitCode: p.terminationStatus)
    }
    static func command(_ executable: String, _ arguments: [String], cwd: URL? = nil, seconds: Double = 60,
                        environment: [String: String]? = nil) async throws -> PluginCommandResult {
        let control = PluginProcessControl()
        return try await withTaskCancellationHandler {
            // Pipe drains and waitUntilExit block. Keep the cooperative executor available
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
private final class PluginDataBox: @unchecked Sendable {
    // Written by one pipe-reader, read only after DispatchGroup.wait().
    var result: Result<Data, Error>?
}
