import Contracts
import Foundation
import os
import ToolService

/// One private working directory per probe or completion. Never invoke a login shell.
struct LocalAIClient: Sendable {
    let provider: LocalAIProvider
    let executable: URL?
    let homeDirectory: URL
    init(_ provider: LocalAIProvider, executable: URL? = nil,
         homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.provider = provider
        self.executable = executable ?? Self.locate(provider)
        self.homeDirectory = homeDirectory
    }

    /// Detects whether an `asky-mcp` bridge entry is configured locally for Cursor or OpenCode,
    /// unlocking Asky tool integration without hardcoding `supportsTools = false`.
    static func isAskyMCPBridgeConfigured(
        for provider: LocalAIProvider,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        switch provider {
        case .codex, .claude:
            return true
        case .cursor:
            return cursorMCPBridgeURL(homeDirectory: homeDirectory) != nil
        case .opencode:
            return openCodeAskyMCPEntry(homeDirectory: homeDirectory) != nil
        }
    }

    static func cursorMCPBridgeURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let url = homeDirectory.appending(path: ".cursor/mcp.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              let asky = root["mcpServers"]?["asky"]?.objectValue,
              asky["disabled"] != .bool(true),
              let command = asky["command"]?.stringValue,
              command.contains("asky-mcp") || command.contains("kulahere-mcp") else {
            return nil
        }
        return url
    }

    static func openCodeAskyMCPEntry(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> JSONValue? {
        let candidates: [URL]
        if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
            candidates = [
                URL(filePath: xdg).appending(path: "opencode/opencode.json"),
                homeDirectory.appending(path: ".config/opencode/opencode.json")
            ]
        } else {
            candidates = [homeDirectory.appending(path: ".config/opencode/opencode.json")]
        }
        for url in candidates {
            guard let data = try? Data(contentsOf: url),
                  let root = try? JSONDecoder().decode(JSONValue.self, from: data),
                  let asky = root["mcp"]?["asky"],
                  let obj = asky.objectValue,
                  obj["enabled"] != .bool(false) else {
                continue
            }
            let commandText: String
            if let str = obj["command"]?.stringValue {
                commandText = str
            } else if let arr = obj["command"]?.arrayValue {
                commandText = arr.compactMap(\.stringValue).joined(separator: " ")
            } else {
                continue
            }
            if commandText.contains("asky-mcp") || commandText.contains("kulahere-mcp") {
                return asky
            }
        }
        return nil
    }

    static func locate(_ provider: LocalAIProvider) -> URL? {
        let names = provider == .cursor ? ["cursor-agent", "agent"] : [provider.rawValue]
        for name in names {
            for directory in LocalAIProcess.searchPath {
                let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: url.path), url.isFileURL,
                   (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                    return url
                }
            }
        }
        return nil
    }

    func run<T: Sendable>(timeout: TimeInterval, _ body: @escaping @Sendable (LocalAIProcess) throws -> T) async throws -> T {
        guard let executable else { throw LocalAIError.missing }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        let session = try LocalAIProcess(executable, timeout: timeout, cancelled: cancelled)
                        defer { session.cleanup() }
                        return try body(session)
                    })
                }
            }
        } onCancel: { cancelled.withLock { $0 = true } }
    }
}
