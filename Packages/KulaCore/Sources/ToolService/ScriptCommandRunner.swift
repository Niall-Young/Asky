import Contracts
import DirectActions
import Foundation
import LocalStore

public enum ScriptCommandRunner {
    public struct Output: Sendable {
        public let stdout: String
        public let stderr: String
        public let exitCode: Int32

        public var text: String {
            stdout + (stdout.isEmpty || stdout.hasSuffix("\n") || stderr.isEmpty ? "" : "\n") + stderr
        }

        public var summary: String? {
            let preferred = exitCode == 0 ? [stdout, stderr] : [stderr, stdout]
            for stream in preferred {
                for line in stream.split(whereSeparator: \.isNewline).reversed() {
                    let value = line.trimmingCharacters(in: .whitespaces)
                    if !value.isEmpty { return String(value.prefix(160)) }
                }
            }
            return nil
        }
    }

    public static func run(_ item: ScriptCommand, argument: String? = nil, timeout: TimeInterval = 30) async throws -> Output {
        guard item.isEnabled, item.isValid, !item.requiresArgument || argument != nil,
              argument?.utf8.contains(0) != true else { throw ToolError(.invalidArguments, CoreLocalization.text("快捷脚本或参数无效")) }
        await LocalAIProcess.loadLoginPath.value
        let control = PluginProcessControl()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try execute(item, argument: argument, timeout: timeout, control: control)
                    })
                }
            }
        } onCancel: { control.cancel() }
    }

    private static func execute(_ item: ScriptCommand, argument: String?, timeout: TimeInterval,
                                control: PluginProcessControl) throws -> Output {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appending(path: "command")
        try Data(item.script.utf8).write(to: file, options: .withoutOverwriting)
        let home = fm.homeDirectoryForCurrentUser
        let path = (item.workingDirectory ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cwd = path.isEmpty ? home : URL(filePath: (path as NSString).expandingTildeInPath, directoryHint: .isDirectory, relativeTo: home).absoluteURL
        var env = TerminalRunner.sanitizedEnvironment()
        env["PATH"] = LocalAIProcess.searchPath.joined(separator: ":")
        var command = item.interpreter.rawValue.split(separator: " ").map(String.init)
        if item.script.hasPrefix("#!") {
            // Let the kernel interpret the exact shebang, including env -S and interpreter flags.
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            command.removeAll()
        }
        command.append(file.path)
        let executable = command.removeFirst()
        if item.requiresArgument, let argument { command.append(argument) }
        let result = try PluginProcess.commandSync(executable, command, cwd: cwd, seconds: timeout, environment: env, control: control)
        return Output(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode)
    }
}

extension ScriptCommandRunner {
    public struct Run: Sendable {
        public let record: ScriptRunRecord
        public let result: Result<Output, Error>
        public let persistenceError: String?
    }

    /// Only saved commands use this entry point. The form's draft test calls run directly.
    public static func runRecorded(_ item: ScriptCommand, argument: String?, in store: LocalStore,
                                   timeout: TimeInterval = 30, finished: (@MainActor @Sendable () -> Void)? = nil) async -> Run {
        let startedAt = Date()
        let start = DispatchTime.now().uptimeNanoseconds
        let result: Result<Output, Error>
        do { result = .success(try await run(item, argument: argument, timeout: timeout)) }
        catch { result = .failure(error) }
        let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        await finished?()
        let record: ScriptRunRecord
        switch result {
        case .success(let output):
            record = ScriptRunRecord(command: item, argument: argument, exitCode: output.exitCode, errorMessage: nil,
                                     durationMs: elapsed, startedAt: startedAt, output: output.text)
        case .failure(let error):
            record = ScriptRunRecord(command: item, argument: argument, exitCode: -1, errorMessage: error.localizedDescription,
                                     durationMs: elapsed, startedAt: startedAt, output: "")
        }
        do {
            try await store.scriptRunHistory.append(record)
            return Run(record: record, result: result, persistenceError: nil)
        } catch {
            return Run(record: record, result: result, persistenceError: error.localizedDescription)
        }
    }
}
