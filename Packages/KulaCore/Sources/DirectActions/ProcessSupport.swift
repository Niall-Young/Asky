import Darwin
import Foundation

/// Best-effort reclamation of what a plugin or CLI left behind. Foundation launches every child
/// as its own process group leader, and that group outlives the leader: members keep the pipe
/// ends we read, which is what makes an abandoned call wait forever.
package enum PluginProcessTree {
    package struct Entry: Sendable {
        package let pid: pid_t
        package let parent: pid_t
        package let group: pid_t
        package let startSeconds: UInt64
        package let startMicroseconds: UInt64

        package init(pid: pid_t, parent: pid_t, group: pid_t, startSeconds: UInt64, startMicroseconds: UInt64) {
            self.pid = pid
            self.parent = parent
            self.group = group
            self.startSeconds = startSeconds
            self.startMicroseconds = startMicroseconds
        }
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
        // Launches between the sizing and read calls must not truncate the newest descendants.
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.size + 128)
        let filled = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        return pids.compactMap { $0 > 1 && $0 != getpid() ? entry(for: $0) : nil }
    }

    /// Identity of a process as it is right now, used to bind a launch to what it started.
    package static func identity(of pid: pid_t) -> Entry? { entry(for: pid) }

    /// Live members of `group`, excluding the group leader itself, plus their descendants.
    /// `startedAfter` keeps a recycled group id from reaching processes older than this launch.
    package static func members(ofGroup group: pid_t, startedAfter bound: Entry? = nil) -> [Entry] {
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
        for member in all where (member.group == group || member.parent == group) && member.pid != group {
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

    private static func isAlive(_ snapshot: Entry) -> Bool {
        guard let now = entry(for: snapshot.pid) else { return false }
        return now.startSeconds == snapshot.startSeconds && now.startMicroseconds == snapshot.startMicroseconds
    }

    /// Snapshot before closing stdin or signalling the parent. A shell may exit immediately,
    /// leaving a child that ignores TERM and retains the pipe descriptors.
    package static func terminate(_ process: Process, launched: Entry? = nil, wait: Bool = false) {
        guard process.isRunning || launched != nil else { return }
        let pid = process.processIdentifier
        guard pid > 1 else { return }
        let leader = launched ?? identity(of: pid)
        let children = leader.map { members(ofGroup: pid, startedAfter: $0) } ?? []
        if process.isRunning { process.terminate() }
        else if let leader { signal([leader], SIGTERM) }
        signal(children, SIGTERM)
        let escalate: @Sendable () -> Void = {
            // Rescan with the same launch identity before SIGKILL so grandchildren spawned
            // inside a TERM trap cannot escape; recycled pids are still excluded.
            let refreshed = leader.map { members(ofGroup: pid, startedAfter: $0) } ?? []
            var mergedByPID: [pid_t: Entry] = [:]
            for child in children { mergedByPID[child.pid] = child }
            for child in refreshed { mergedByPID[child.pid] = child }
            signal(Array(mergedByPID.values), SIGKILL)
            if process.isRunning { kill(pid, SIGKILL) }
            else if let leader { signal([leader], SIGKILL) }
        }
        if wait {
            var signalledPIDs = Set(children.map(\.pid))
            // Include process-table scans in the same 300 ms grace period as asynchronous teardown.
            let deadline = ContinuousClock.now + .milliseconds(300)
            repeat {
                let currentMembers = leader.map { members(ofGroup: pid, startedAfter: $0) } ?? []
                let newlySpawned = currentMembers.filter { signalledPIDs.insert($0.pid).inserted }
                if !newlySpawned.isEmpty { signal(newlySpawned, SIGTERM) }
                if !process.isRunning
                    && children.allSatisfy({ !isAlive($0) })
                    && currentMembers.isEmpty {
                    return
                }
                let remaining = ContinuousClock.now.duration(to: deadline)
                if remaining <= .zero { break }
                usleep(useconds_t(min(10_000, remaining.components.attoseconds / 1_000_000_000_000)))
            } while ContinuousClock.now < deadline
            escalate()
            for _ in 0..<50 {
                let remaining = leader.map { members(ofGroup: pid, startedAfter: $0) } ?? []
                if !process.isRunning && remaining.isEmpty { return }
                usleep(10_000)
            }
        } else {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3, execute: escalate)
        }
    }

    /// Signals only pids that are still the very process we snapshotted, never a recycled pid.
    package static func signal(_ entries: [Entry], _ signalNumber: Int32) {
        for snapshot in entries {
            guard let now = entry(for: snapshot.pid), now.startSeconds == snapshot.startSeconds,
                  now.startMicroseconds == snapshot.startMicroseconds else { continue }
            kill(snapshot.pid, signalNumber)
        }
    }
}

/// The child can write to either stream before it exits. Drain them on independent
/// utility queues, without waiting for EOF from a grandchild that inherited a pipe.
package final class CommandPipe: @unchecked Sendable {
    package let pipe = Pipe()
    private let queue = DispatchQueue(label: "app.asky.command.pipe", qos: .utility)
    private let reader: DispatchSourceRead
    private var data = Data() // confined to queue
    private var eof = false // confined to queue

    private let limit: Int

    package init(limit: Int = 1_048_576) throws {
        self.limit = limit
        let readHandle = pipe.fileHandleForReading
        let fd = readHandle.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw POSIXError(.EIO) }
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader.setEventHandler { [weak self] in self?.drain() }
        // Keep the descriptor alive until Dispatch has unregistered the read source.
        reader.setCancelHandler { try? readHandle.close() }
        reader.resume()
    }

    private func drain() {
        guard !eof else { return }
        let fd = pipe.fileHandleForReading.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 16384)
        // Yield to finish() even when a descendant continuously writes.
        for _ in 0..<64 {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 { data.append(contentsOf: buffer.prefix(min(count, limit - data.count))) }
            else if count < 0 && errno == EINTR { continue }
            else if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { return }
            else {
                eof = true
                reader.cancel()
                return
            }
        }
    }

    package func finish() -> String {
        String(decoding: finishData(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package func finishData() -> Data {
        queue.sync {
            if !eof { drain() }
            eof = true
            reader.cancel()
            return data
        }
    }

    deinit { reader.cancel() }
}
