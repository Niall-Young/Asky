import Contracts
import ToolService
import Foundation

/// Shared bootstrap for isolated probes, single completions and the chat transport.
final class CodexSession {
    private let cli: LocalAIProcess
    private let persistent: Bool
    private var sequence = 0
    private(set) var identity: JSONValue?

    init(_ cli: LocalAIProcess, forChat: Bool, persistent: Bool = false, configURL: URL = CodexSession.configURL) throws {
        self.persistent = persistent
        self.cli = cli
        let disabled = ["apps", "plugins", "hooks", "memories", "multi_agent", "shell_tool", "unified_exec",
                        "goals", "view_image", "browser_use", "computer_use", "in_app_browser", "image_generation", "js_repl"]
        var flags = disabled.flatMap { ["-c", "features.\($0)=false"] }
        flags += ["-c", "web_search=\"disabled\"", "-c", "project_doc_max_bytes=0", "-c", "notify=[]"]
        if forChat, let contents = try? String(contentsOf: configURL, encoding: .utf8) {
            for name in Self.serverNames(in: contents) {
                flags += ["-c", "mcp_servers.\(name).enabled=false"]
            }
        }
        try launch(flags)
        if forChat {
            // Verify the effective config before any turn. Merged settings or unfamiliar
            // TOML forms can still require a second launch with additional overrides.
            let servers = try enabledServers()
            if !servers.isEmpty {
                for name in servers {
                    guard name.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else {
                        throw LocalAIError.unavailable
                    }
                    flags += ["-c", "mcp_servers.\(name).enabled=false"]
                }
                try launch(flags)
                guard try enabledServers().isEmpty else { throw LocalAIError.unavailable }
            }
            identity = try account()
        }
    }

    private static var configURL: URL {
        if let path = ProcessInfo.processInfo.environment["CODEX_HOME"], !path.isEmpty {
            return URL(filePath: path).appending(path: "config.toml")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/config.toml")
    }

    static func serverNames(in config: String) -> [String] {
        let header = #/^\s*\[\s*mcp_servers\s*\.\s*(["']?)([A-Za-z0-9_-]+)\1\s*(?:\.[^\]]+)?\]\s*(?:#.*)?$/#
        return Set(config.split(whereSeparator: \.isNewline).compactMap { line in
            line.firstMatch(of: header).map { String($0.2) }
        }).sorted()
    }

    private func launch(_ flags: [String]) throws {
        try cli.start(flags + ["app-server"])
        _ = try request("initialize", [
            "clientInfo": ["name": "asky", "version": "1.0"],
            "capabilities": ["experimentalApi": true]
        ])
        try cli.send(["method": "initialized", "params": [:]])
    }

    private func enabledServers() throws -> [String] {
        let response = try request("config/read")
        guard let config = response["config"]?.objectValue else { throw LocalAIError.unavailable }
        return (config["mcp_servers"]?.objectValue ?? [:]).compactMap { name, entry in
            entry["enabled"] == false ? nil : name
        }
    }

    private func account() throws -> JSONValue? {
        let response = try request("account/read", ["refreshToken": false])
        guard response["account"]?.objectValue != nil || response["requiresOpenaiAuth"] == false else {
            throw LocalAIError.signedOut
        }
        return response["account"]
    }

    func catalog() throws -> LocalAICatalog {
        let plan = try account()?["planType"]?.stringValue
        var models = [LocalAIModel]()
        var cursor: JSONValue = .null
        repeat {
            let page = try request("model/list", ["cursor": cursor, "limit": 100])
            for entry in page["data"]?.arrayValue ?? [] where entry["hidden"] != true {
                guard let id = entry["model"]?.stringValue ?? entry["id"]?.stringValue else { continue }
                let levels = entry["supportedReasoningEfforts"]?.arrayValue?.compactMap { $0["reasoningEffort"]?.stringValue }
                let model = LocalAIModel(id, efforts: levels ?? [], preferred: entry["defaultReasoningEffort"]?.stringValue,
                                         images: entry["inputModalities"]?.arrayValue?.contains("image") ?? false)
                if entry["isDefault"] == true { models.insert(model, at: 0) } else { models.append(model) }
            }
            cursor = page["nextCursor"] ?? .null
        } while cursor.stringValue?.isEmpty == false && models.count < 1000
        return try LocalAICatalog(models, plan: plan)
    }

    private func request(_ method: String, _ params: JSONValue = [:]) throws -> JSONValue {
        if persistent { cli.resetDeadline() }
        sequence += 1
        let id = JSONValue.number(Double(sequence))
        try cli.send(["id": id, "method": .string(method), "params": params])
        while let frame = try cli.next() {
            guard frame["method"] == nil else {
                if frame["id"] != nil { throw LocalAIError.unavailable }
                continue
            }
            guard frame["id"] == id else { continue }
            if let error = frame["error"] { throw LocalAIClient.failure(error) }
            guard let result = frame["result"] else { throw LocalAIError.unavailable }
            return result
        }
        throw LocalAIError.disconnected
    }

    static func toolSpecs(_ tools: [JSONValue]) -> [JSONValue] {
        tools.compactMap { $0["function"] }.map {
            ["type": "function", "name": $0["name"] ?? "", "description": $0["description"] ?? "",
             "inputSchema": $0["parameters"] ?? [:], "deferLoading": false]
        }
    }

    func complete(_ config: RuntimeLaunchConfig, prompt: LocalAIPrompt, tools: [JSONValue],
                  delta: (String) -> Void, onActivity: (@Sendable () -> Void)? = nil) throws -> NativeCompletion {
        let functions = tools.compactMap { $0["function"] }
        let specs = Self.toolSpecs(tools)
        let thread = try request("thread/start", [
            "model": .string(config.model), "cwd": .string(cli.workspace.path),
            "sandbox": "read-only", "ephemeral": true, "approvalPolicy": "untrusted",
            "baseInstructions": .string(prompt.instructions), "dynamicTools": .array(specs)
        ])
        guard let id = thread["thread"]?["id"]?.stringValue else { throw LocalAIError.unavailable }
        var input: [JSONValue] = [["type": "text", "text": .string(prompt.text)]]
        input += prompt.images.map { ["type": "image", "url": .string($0)] }
        var params: [String: JSONValue] = ["threadId": .string(id), "input": .array(input)]
        if let effort = config.reasoningEffort { params["effort"] = .string(effort.rawValue) }
        _ = try request("turn/start", .object(params))
        var text = "", final = ""
        while let frame = try cli.next() {
            guard let event = frame["params"], event["threadId"] == .string(id) else { continue }
            onActivity?()
            switch frame["method"] {
            case "item/agentMessage/delta":
                if let part = event["delta"]?.stringValue { text += part; delta(part) }
            case "item/completed":
                if event["item"]?["type"] == "agentMessage" { final = event["item"]?["text"]?.stringValue ?? "" }
            case "item/tool/call":
                guard frame["id"] != nil, let name = event["tool"]?.stringValue,
                      functions.contains(where: { $0["name"] == .string(name) }),
                      let arguments = event["arguments"], arguments.objectValue != nil else {
                    throw NativeModelError.failure(.invalidToolCall)
                }
                // No execution in Codex. The next completion receives the checked result from Asky.
                return NativeCompletion(text: text, calls: [[
                    "id": .string(UUID().uuidString), "type": "function",
                    "function": ["name": .string(name), "arguments": .string(String(decoding: arguments.canonicalData(), as: UTF8.self))]
                ]])
            case "error":
                if event["willRetry"] != true { throw LocalAIClient.failure(event["error"]) }
            case "turn/completed":
                guard event["turn"]?["status"] == "completed" else { throw LocalAIClient.failure(event["turn"]?["error"]) }
                return NativeCompletion(text: final.isEmpty ? text : final)
            default:
                if frame["id"] != nil { throw LocalAIError.unavailable }
            }
        }
        throw LocalAIError.disconnected
    }
}
