import Foundation
import Darwin
import Contracts

enum PluginWorker {
    private static let maxSessionLogBytes = 1024 * 1024
    private static let truncationMarker = Data("\n[stderr truncated at 1 MiB]\n".utf8)
    private static let logLock = NSLock()

    static func run(executable: String, arguments: [String], directory: URL, payload: JSONValue,
                    saveState: @escaping @Sendable (JSONValue) throws -> Void) async throws -> JSONValue {
        let control = PluginProcessControl()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try runSync(
                            executable: executable,
                            arguments: arguments,
                            directory: directory,
                            payload: payload,
                            control: control,
                            saveState: saveState
                        )
                    })
                }
            }
        } onCancel: { control.cancel() }
    }

    private static func appendLog(_ data: Data, to log: URL) {
        guard !data.isEmpty else { return }
        logLock.withLock {
            if !FileManager.default.fileExists(atPath: log.path) {
                FileManager.default.createFile(atPath: log.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: log) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    private static func drain(_ readHandle: FileHandle, to log: URL) {
        let fd = readHandle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var written = 0
        var truncated = false
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            if truncated { continue }
            let remaining = maxSessionLogBytes - written
            if count <= remaining {
                appendLog(Data(buffer[0..<count]), to: log)
                written += count
            } else {
                if remaining > 0 {
                    appendLog(Data(buffer[0..<remaining]), to: log)
                    written += remaining
                }
                appendLog(truncationMarker, to: log)
                truncated = true
            }
        }
    }

    private static func runSync(
        executable: String,
        arguments: [String],
        directory: URL,
        payload: JSONValue,
        control: PluginProcessControl,
        saveState: @escaping @Sendable (JSONValue) throws -> Void
    ) throws -> JSONValue {
        let p = Process(), input = Pipe(), output = Pipe(), errorPipe = Pipe()
        p.executableURL = URL(filePath: executable); p.arguments = arguments
        p.currentDirectoryURL = directory; p.environment = PluginProcess.environment()
        p.standardInput = input; p.standardOutput = output; p.standardError = errorPipe
        let log = directory.appending(path: "execution.log")
        try logLock.withLock {
            if !FileManager.default.fileExists(atPath: log.path) {
                FileManager.default.createFile(atPath: log.path, contents: nil)
            }
            // Bound the retained diagnostic log between calls.
            if (try? log.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 > maxSessionLogBytes {
                try Data().write(to: log)
            }
        }
        try control.launch(p)
        let errorReader = errorPipe.fileHandleForReading
        let stderrDone = DispatchGroup()
        stderrDone.enter()
        DispatchQueue.global(qos: .utility).async {
            defer {
                try? errorReader.close()
                stderrDone.leave()
            }
            Self.drain(errorReader, to: log)
        }
        // Cancellation reclaims the worker and any descendant still holding our pipes, then
        // reaps the child; the SIGKILL escalation keeps that wait bounded.
        defer {
            control.cancel()
            try? input.fileHandleForWriting.close(); try? output.fileHandleForReading.close()
            p.waitUntilExit()
            _ = stderrDone.wait(timeout: .now() + 1.0)
        }
        func send(_ value: JSONValue) throws {
            var data = try JSONEncoder().encode(value); data.append(10)
            try PluginPipe.write(data, to: input.fileHandleForWriting, control: control)
        }
        try send(payload)
        var buffer = Data()
        while true {
            let data = try PluginPipe.read(output.fileHandleForReading, control: control)
            if data.isEmpty { break }
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                guard line.count <= PluginProcess.maxOutput else { throw ToolError(.adapterFailure, CoreLocalization.text("插件响应过大")) }
                let frame = try JSONDecoder().decode(JSONValue.self, from: line)
                if frame["type"]?.stringValue == "result" {
                    if let error = frame["error"]?.stringValue { throw ToolError(frame["errorCode"]?.stringValue == "invalidArguments" ? .invalidArguments : .adapterFailure, error) }
                    return frame["value"] ?? .null
                }
                guard frame["type"]?.stringValue == "rpc", let id = frame["id"] else { throw ToolError(.protocolError, CoreLocalization.text("插件运行协议无效")) }
                let value: JSONValue
                do {
                    switch frame["method"]?.stringValue {
                    case "state":
                        guard let state = frame["value"] else { throw ToolError(.invalidArguments, CoreLocalization.text("缺少状态")) }
                        try saveState(state); value = true
                    case "exec":
                        guard let executable = frame["executable"]?.stringValue,
                              let args = frame["arguments"]?.arrayValue,
                              args.allSatisfy({ $0.stringValue != nil }) else { throw ToolError(.invalidArguments, CoreLocalization.text("CLI 参数无效")) }
                        let cwd = frame["cwd"]?.stringValue.map { URL(filePath: $0) } ?? directory
                        let timeout = min(120, max(1, frame["timeoutSeconds"]?.numberValue ?? 20))
                        value = try control.withChild { child in
                            try PluginProcess.commandSync(executable, args.compactMap(\.stringValue), cwd: cwd, seconds: timeout, control: child).json
                        }
                    default: throw ToolError(.protocolError, CoreLocalization.text("未知插件宿主调用"))
                    }
                    try send(["id": id, "value": value])
                } catch {
                    try control.check()
                    try send(["id": id, "error": .string(error.localizedDescription)])
                }
            }
            guard buffer.count <= PluginProcess.maxOutput else { throw ToolError(.adapterFailure, CoreLocalization.text("插件响应过大")) }
        }
        try control.check()
        throw ToolError(.adapterFailure, CoreLocalization.text("插件执行进程异常退出；查看 execution.log"))
    }
}
