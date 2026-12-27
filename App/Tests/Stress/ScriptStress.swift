import AppKit
import Contracts
import Darwin
import LocalStore
import ToolService

extension StressRun {
    func scripts(_ app: AppModel) async throws {
        var details: [String: Double] = [:]
        for cancel in [false, true] {
            let ids = try await stopScript(cancel: cancel)
            let prefix = cancel ? "cancel" : "timeout"
            details[prefix + "PID"] = Double(ids.0)
            details[prefix + "ChildPID"] = Double(ids.1)
        }

        let command = ScriptCommand(title: "Script benchmark", script: #"printf '%s\n%s\n' "$1" "$0""#,
                                    interpreter: .sh, argumentPlaceholder: "value")
        try app.scriptStore.upsert(command)
        app.reloadScriptCommands()
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                  clipboardTextProvider: { "" })
        let state = LauncherPresentationState()
        state.isPresented = true
        state.hasExpanded = true
        model.isPresented = true
        let window = panel(LauncherView(model: model, presentation: state))
        defer { window.close() }
        model.enterScript(command, text: "warmup")
        try draw(window)
        _ = try await Self.runOne(command, index: -1)
        try await Task.sleep(for: .milliseconds(300))

        let probe = StressProbe(ping: true)
        let before = try descriptorCount()
        var durations: [Double] = [], frames: [Double] = []
        let count = full ? 120 : 30
        for start in stride(from: 0, to: count, by: 3) {
            try await withThrowingTaskGroup(of: Double.self) { group in
                for i in start..<(start + 3) {
                    group.addTask { try await Self.runOne(command, index: i) }
                    let tick = Tick.now
                    model.inputText = "argument-\(i)"
                    window.contentView!.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    CATransaction.flush()
                    frames.append(elapsed(tick))
                    guard model.scriptArgument == "argument-\(i)", !window.isVisible, !NSApp.isActive else {
                        throw StressFailure("Lost input or visible Launcher")
                    }
                }
                for try await ms in group { durations.append(ms) }
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        let after = try descriptorCount()
        guard after <= before, durations.count == count else {
            throw StressFailure("Script runs \(durations.count)/\(count), descriptors \(before) -> \(after)")
        }
        details["fdBefore"] = Double(before)
        details["fdAfter"] = Double(after)
        details["cleanDirectories"] = Double(durations.count + 2)
        let runs = try await probe.finish("run", durations, details)
        rows.append(runs)
        rows.append(StressRow(name: "frame", latency: StressMetrics(frames), startMB: runs.startMB,
                              peakMB: runs.peakMB, endMB: runs.endMB, deltaMB: runs.deltaMB, hitch: runs.hitch, details: [:]))
    }

    private func descriptorCount() throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
    }

    private nonisolated static func runOne(_ command: ScriptCommand, index: Int) async throws -> Double {
        let tick = Tick.now
        let argument = "argument-\(index)"
        let result = try await ScriptCommandRunner.run(command, argument: argument)
        let duration = elapsed(tick)
        let lines = result.stdout.split(separator: "\n")
        guard result.exitCode == 0, result.stderr.isEmpty, lines.count == 2, lines[0] == argument,
              directoryRemoved(String(lines[1])) else { throw StressFailure("Bad script result or leftover file at \(index)") }
        return duration
    }

    private nonisolated static func directoryRemoved(_ path: String) -> Bool {
        let file = URL(filePath: path)
        return file.lastPathComponent == "command" && !FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path)
    }

    private func stopScript(cancel: Bool) async throws -> (pid_t, pid_t) {
        let record = root.appending(path: UUID().uuidString)
        // Both descendants ignore TERM. Publish the PIDs separately since cancellation discards captured output.
        let command = ScriptCommand(title: "Process tree", script: #"""
            trap '' TERM
            /bin/sleep 45 &
            printf '%s\n%s\n%s\n' "$$" "$!" "$0" > "$1"
            wait
            """#, interpreter: .sh, argumentPlaceholder: "record")
        let task = Task { try await ScriptCommandRunner.run(command, argument: record.path, timeout: cancel ? 10 : 1) }
        defer { task.cancel() }
        let deadline = Tick.now + .seconds(3)
        var lines: [Substring] = []
        while Tick.now < deadline {
            lines = (try? String(contentsOf: record, encoding: .utf8).split(separator: "\n")) ?? []
            if lines.count == 3 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard lines.count == 3, let pid = pid_t(lines[0]), let child = pid_t(lines[1]),
              pid > 1, child > 1, pid != child, getpgid(child) == pid, kill(pid, 0) == 0, kill(child, 0) == 0,
              FileManager.default.fileExists(atPath: String(lines[2])) else {
            throw StressFailure("Expected a running script group and its script file")
        }
        if cancel { task.cancel() }
        do {
            _ = try await task.value
            throw StressFailure("Slow script returned normally")
        } catch is CancellationError where cancel {
        } catch let error as ToolError where !cancel && error.code == .timeout {
        }
        for id in [pid, child] {
            guard kill(id, 0) == -1, errno == ESRCH else { throw StressFailure("Surviving PID \(id), cancel=\(cancel)") }
        }
        guard Self.directoryRemoved(String(lines[2])) else { throw StressFailure("Leaked script directory") }
        return (pid, child)
    }
}
