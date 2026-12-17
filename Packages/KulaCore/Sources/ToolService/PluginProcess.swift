import Foundation
import Contracts
import Darwin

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
    func launch(_ process: Process) throws {
        lock.lock(); defer { lock.unlock() }
        if timedOut { throw ToolError(.timeout, CoreLocalization.text("进程执行超时")) }
        if cancelled { throw CancellationError() }
        try process.run()
        processes.append(Registration(process: process, identity: PluginProcessTree.identity(of: process.processIdentifier)))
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
        defer { lock.withLock { children.removeAll { $0 === child } } }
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
            // Registered once, here. The later SIGKILL escalates to exactly this set — never to a
            // fresh scan of the old group id, which could hit processes this launch never started.
            // Without a launch identity the group cannot be tied back to this launch, so nothing
            // beyond the direct child is signalled.
            let tree = registration.identity.map { PluginProcessTree.members(ofGroup: pid, startedAfter: $0) } ?? []
            if p.isRunning { p.terminate() }
            PluginProcessTree.signal(tree, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                // Identity-checked like every other signal: a recycled pid is never hit.
                if let identity = registration.identity { PluginProcessTree.signal([identity], SIGKILL) }
                PluginProcessTree.signal(tree, SIGKILL)
            }
        }
    }
}

/// Best-effort reclamation of what a plugin or CLI left behind. Foundation launches every child
/// as its own process group leader, and that group outlives the leader: members keep the pipe
/// ends we read, which is what makes an abandoned call wait forever.
enum PluginProcessTree {
    struct Entry: Sendable {
        let pid: pid_t
        let parent: pid_t
        let group: pid_t
        let startSeconds: UInt64
        let startMicroseconds: UInt64
    }

    private static func entry(for pid: pid_t) -> Entry? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Entry(pid: pid, parent: pid_t(Int32(bitPattern: info.pbi_ppid)),
                     group: pid_t(Int32(bitPattern: info.pbi_pgid)),
                     startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }

    private static func allEntries() -> [Entry] {
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard bytes > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.size)
        let filled = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        return pids.compactMap { $0 > 1 && $0 != getpid() ? entry(for: $0) : nil }
    }

    /// Identity of a process as it is right now, used to bind a launch to what it started.
    static func identity(of pid: pid_t) -> Entry? { entry(for: pid) }

    /// Live members of `group`, excluding the group leader itself, plus their descendants.
    /// `startedAfter` keeps a recycled group id from reaching processes older than this launch.
    static func members(ofGroup group: pid_t, startedAfter bound: Entry? = nil) -> [Entry] {
        // Never touch the group this process itself belongs to.
        guard group > 1, group != getpgrp() else { return [] }
        if let bound, let leader = entry(for: group),
           leader.startSeconds != bound.startSeconds || leader.startMicroseconds != bound.startMicroseconds {
            // The id now leads a different process: this is not the group we launched, and the
            // start-time bound cannot tell a newer unrelated group apart from ours.
            return []
        }
        let all = allEntries().filter { entry in
            guard let bound else { return true }
            return entry.startSeconds > bound.startSeconds
                || (entry.startSeconds == bound.startSeconds && entry.startMicroseconds >= bound.startMicroseconds)
        }
        var byParent: [pid_t: [Entry]] = [:]
        for snapshot in all { byParent[snapshot.parent, default: []].append(snapshot) }
        var found: [Entry] = [], seen: Set<pid_t> = [], queue: [pid_t] = []
        for member in all where member.group == group && member.pid != group {
            if seen.insert(member.pid).inserted { found.append(member); queue.append(member.pid) }
        }
        while let current = queue.first {
            queue.removeFirst()
            for child in byParent[current] ?? [] where seen.insert(child.pid).inserted {
                found.append(child); queue.append(child.pid)
            }
        }
        return found
    }

    /// Signals only pids that are still the very process we snapshotted, never a recycled pid.
    static func signal(_ entries: [Entry], _ signalNumber: Int32) {
        for snapshot in entries {
            guard let now = entry(for: snapshot.pid), now.startSeconds == snapshot.startSeconds,
                  now.startMicroseconds == snapshot.startMicroseconds else { continue }
            kill(snapshot.pid, signalNumber)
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
        try control.launch(p)
        // Always armed, even after the direct child exited: a surviving descendant can still hold
        // both pipes open, and only this deadline keeps the drain from waiting on it forever.
        let timer = DispatchWorkItem { control.cancel(timedOut: true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timer)
        let group = DispatchGroup(), stderr = PluginDataBox()
        group.enter()
        DispatchQueue.global().async {
            stderr.result = Result { try PluginPipe.drain(err.fileHandleForReading, limit: maxOutput, control: control) }
            group.leave()
        }
        let stdout = Result { try PluginPipe.drain(out.fileHandleForReading, limit: maxOutput, control: control) }
        group.wait()
        // Cancellation escalates to SIGKILL, so reaping stays bounded even when draining failed.
        p.waitUntilExit(); timer.cancel()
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
