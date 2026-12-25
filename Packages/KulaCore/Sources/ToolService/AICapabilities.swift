import Foundation
import Contracts
import DirectActions
import LocalStore

/// How Asky's own AI may run an authorized command-line tool.
public enum CLIApprovalPolicy: String, Codable, Sendable, CaseIterable {
    /// Every run shows a native confirmation.
    case confirm
    /// Runs directly when the user explicitly asked for it; AI-initiated runs still confirm.
    case explicitDirect
    /// Always runs without confirmation. Only for tools the user trusts to be read-only.
    case direct
}

public struct AuthorizedCLI: Codable, Sendable, Hashable, Identifiable {
    public var id: String { command }
    /// Bare executable name, resolved on Asky's search path at run time (never a shell string).
    public var command: String
    public var policy: CLIApprovalPolicy
    public var enabled: Bool
    /// Extra environment variable names the user explicitly forwards to this CLI.
    /// Credential-like names (`ASKY_*`, `*_TOKEN`, `*_SECRET`, `*_API_KEY`, `DYLD_*`) are always stripped.
    public var allowedEnvKeys: [String]
    /// Extra argv prefixes the user marks as read-only for this CLI (e.g. `["project", "list"]`).
    public var readOnlyArgumentPrefixes: [[String]]

    public init(command: String, policy: CLIApprovalPolicy = .confirm, enabled: Bool = true,
                allowedEnvKeys: [String] = [], readOnlyArgumentPrefixes: [[String]] = []) {
        self.command = command
        self.policy = policy
        self.enabled = enabled
        self.allowedEnvKeys = allowedEnvKeys
        self.readOnlyArgumentPrefixes = readOnlyArgumentPrefixes
    }

    private enum CodingKeys: String, CodingKey {
        case command, policy, enabled, allowedEnvKeys, readOnlyArgumentPrefixes
    }

    // Settings saved before these fields existed must keep decoding.
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        command = try fields.decode(String.self, forKey: .command)
        policy = try fields.decodeIfPresent(CLIApprovalPolicy.self, forKey: .policy) ?? .confirm
        enabled = try fields.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        allowedEnvKeys = try fields.decodeIfPresent([String].self, forKey: .allowedEnvKeys) ?? []
        readOnlyArgumentPrefixes = try fields.decodeIfPresent([[String]].self, forKey: .readOnlyArgumentPrefixes) ?? []
    }
}

/// Zero-latency local check that recognises purely read-only argv shapes so they can run
/// without a confirmation prompt. Anything unknown keeps the configured approval policy.
public enum CLIReadOnlyArguments {
    /// Single-flag invocations that only print help or version information.
    public static let informationalFlags: Set<String> = ["--help", "-h", "--version", "-V", "-v", "version", "help"]

    /// Built-in read-only subcommand prefixes per executable name.
    public static let builtInPrefixes: [String: [[String]]] = [
        "git": [["status"], ["log"], ["diff"], ["show"], ["blame"], ["rev-parse"], ["ls-files"], ["describe"]],
        "gh": [["pr", "view"], ["pr", "list"], ["pr", "status"], ["pr", "diff"], ["pr", "checks"],
               ["issue", "view"], ["issue", "list"], ["issue", "status"],
               ["repo", "view"], ["run", "list"], ["run", "view"], ["auth", "status"]],
        "orca": [["list"], ["status"]],
    ]

    /// Options that can write files, open a browser or execute helpers even under a read-only subcommand.
    static let sideEffectOptions: [String] = [
        "--output", "--ext-diff", "--textconv", "--exec", "--web", "-w", "--edit", "--delete", "--force",
    ]

    public static func isReadOnly(command: String, arguments: [String], extraPrefixes: [[String]] = []) -> Bool {
        let name = (command as NSString).lastPathComponent.lowercased()
        if arguments.count == 1, informationalFlags.contains(arguments[0]) { return true }
        // `<subcommand words> --help` prints help without executing the subcommand.
        if let last = arguments.last, last == "--help" || last == "-h",
           arguments.count <= 4, arguments.dropLast().allSatisfy(isPlainWord) {
            return true
        }
        guard !arguments.isEmpty,
              !arguments.contains(where: hasSideEffectOption) else { return false }
        let prefixes = (builtInPrefixes[name] ?? []) + extraPrefixes.filter { !$0.isEmpty }
        return prefixes.contains { prefix in
            arguments.count >= prefix.count && zip(prefix, arguments).allSatisfy { $0 == $1 }
        }
    }

    private static func isPlainWord(_ argument: String) -> Bool {
        !argument.isEmpty && !argument.hasPrefix("-") && !argument.contains("=")
            && argument.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func hasSideEffectOption(_ argument: String) -> Bool {
        sideEffectOptions.contains { option in
            argument == option || argument.hasPrefix(option + "=")
        }
    }
}

public struct AICapabilitySettings: Codable, Sendable, Hashable {
    public var skillDirectories: [String]
    public var disabledSkills: [String]
    public var clis: [AuthorizedCLI]
    public init(skillDirectories: [String] = [],
                disabledSkills: [String] = [], clis: [AuthorizedCLI] = []) {
        self.skillDirectories = skillDirectories
        self.disabledSkills = disabledSkills
        self.clis = clis
    }
}

/// A `SKILL.md` folder found in one of the configured skill directories.
public struct AISkill: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var summary: String
    public var directory: URL
    public var enabled: Bool
}

/// Lets Asky's AI reuse the skills and command-line tools already on this Mac without
/// dedicated plugins. Only a short catalogue enters the prompt; full skill text is read on demand.
public actor AICapabilityManager {
    public static let settingsKey = "ai.capabilities"
    public static let skillReadToolName = "skill_read"
    public static let cliToolPrefix = "cli_"
    public static let defaultSkillDirectories = ["~/.agents/skills", "~/.codex/skills", "~/.claude/skills"]
    /// Common tools offered as one-click suggestions when installed but not yet authorized.
    public static let suggestedCommands = ["lark-cli", "orca", "gh", "ffmpeg", "yt-dlp", "jq"]
    static let maxCatalogSkills = 80
    static let maxSummaryCharacters = 160
    static let maxSkillBytes = 64 * 1024
    static let maxStdoutBytes = 32 * 1024
    static let maxStderrBytes = 8 * 1024
    static let defaultTimeout = 120
    static let maxTimeout = 600

    private let store: LocalStore

    public init(store: LocalStore) { self.store = store }

    /// Capability tools are offered to Asky's own AI only: never to the launcher or external MCP.
    public static func owns(_ toolName: String) -> Bool {
        toolName == skillReadToolName || toolName.hasPrefix(cliToolPrefix)
    }

    // MARK: settings

    public func settings() -> AICapabilitySettings {
        store.codableSetting(Self.settingsKey, as: AICapabilitySettings.self) ?? .init()
    }

    public func update(_ settings: AICapabilitySettings) {
        store.setCodableSetting(Self.settingsKey, settings)
    }

    /// The app saves the default skill folders on first launch; the core never scans the home folder on its own.
    public nonisolated func seedDefaultsIfNeeded() {
        guard store.codableSetting(Self.settingsKey, as: AICapabilitySettings.self) == nil else { return }
        store.setCodableSetting(Self.settingsKey, AICapabilitySettings(skillDirectories: Self.defaultSkillDirectories))
    }

    public static func isValidCommandName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$"#, options: .regularExpression) != nil
    }

    /// Absolute path of an executable on Asky's search path, or nil when not installed.
    public nonisolated static func resolve(_ command: String) -> URL? {
        guard isValidCommandName(command) else { return nil }
        var seen = Set<String>()
        for directory in LocalAIProcess.searchPath where seen.insert(directory).inserted {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(command)
            if FileManager.default.isExecutableFile(atPath: url.path),
               (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                return url
            }
        }
        return nil
    }

    // MARK: skills

    public func skills() -> [AISkill] {
        Self.scanSkills(settings())
    }

    static func expand(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    static func scanSkills(_ settings: AICapabilitySettings) -> [AISkill] {
        let fm = FileManager.default
        let disabled = Set(settings.disabledSkills)
        var result: [AISkill] = []
        var names = Set<String>()
        for root in settings.skillDirectories.map(expand) {
            guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                            options: [.skipsHiddenFiles]) else { continue }
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let directory = entry.resolvingSymlinksInPath().standardizedFileURL
                guard let file = skillFile("SKILL.md", in: directory),
                      let header = readPrefix(file, bytes: 8 * 1024) else { continue }
                let meta = frontMatter(header)
                let name = (meta["name"] ?? entry.lastPathComponent).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, names.insert(name).inserted else { continue }
                var summary = (meta["description"] ?? "").replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                if summary.count > maxSummaryCharacters { summary = String(summary.prefix(maxSummaryCharacters - 1)) + "…" }
                result.append(AISkill(name: name, summary: summary, directory: directory, enabled: !disabled.contains(name)))
            }
        }
        return result
    }

    static func readPrefix(_ url: URL, bytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: bytes) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Minimal YAML front matter reader: top-level `key: value`, quoted values and folded blocks.
    static func frontMatter(_ text: String) -> [String: String] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var result: [String: String] = [:]
        var key: String?
        var block: [String] = []
        func flush() {
            if let key, !block.isEmpty { result[key] = block.joined(separator: " ") }
            key = nil; block = []
        }
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            if key != nil, line.hasPrefix(" ") || line.hasPrefix("\t") {
                block.append(line.trimmingCharacters(in: .whitespaces))
                continue
            }
            flush()
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" ") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if [">", "|", ">-", "|-", ">+", "|+"].contains(value) { key = name; continue }
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            result[name] = value
        }
        flush()
        return result
    }

    private static func skillFile(_ relative: String, in root: URL) -> URL? {
        let target = root.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
        guard !relative.hasPrefix("/"), target.path.hasPrefix(root.path + "/"),
              (try? target.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return target
    }

    func readSkill(name rawName: String, file: String?) throws -> JSONValue {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let skill = skills().first(where: { $0.enabled && $0.name == name }) else {
            throw ToolError(.targetNotFound, CoreLocalization.format("技能未启用或不存在：%@", name))
        }
        let root = skill.directory.standardizedFileURL
        let relative = (file ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = Self.skillFile(relative.isEmpty ? "SKILL.md" : relative, in: root),
              let content = Self.readPrefix(target, bytes: Self.maxSkillBytes) else {
            throw ToolError(.targetNotFound, CoreLocalization.format("技能文件不存在或路径无效：%@", relative))
        }
        var output: [String: JSONValue] = ["skill": .string(skill.name), "file": .string(relative.isEmpty ? "SKILL.md" : relative),
                                           "content": .string(content)]
        if relative.isEmpty { output["files"] = .array(Self.listFiles(root).map(JSONValue.string)) }
        return .object(output)
    }

    static func listFiles(_ root: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [String] = []
        for case let url as URL in walker {
            guard files.count < 60 else { break }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(root.path + "/") else { continue }
            let relative = String(path.dropFirst(root.path.count + 1))
            if relative != "SKILL.md" { files.append(relative) }
        }
        return files.sorted()
    }

    // MARK: tools

    static func toolName(for command: String) -> String {
        let slug = command.lowercased().map { $0.isLetter && $0.isASCII || $0.isNumber && $0.isASCII ? String($0) : "_" }.joined()
        return cliToolPrefix + String(slug.prefix(48))
    }

    private func enabledCLIs() -> [(tool: String, cli: AuthorizedCLI)] {
        var used = Set<String>()
        return settings().clis.filter(\.enabled).compactMap { cli in
            guard Self.isValidCommandName(cli.command) else { return nil }
            let name = Self.toolName(for: cli.command)
            guard used.insert(name).inserted else { return nil }
            return (name, cli)
        }
    }

    public func definitions() -> [ToolDefinition] {
        var defs = enabledCLIs().map { Self.cliDefinition($0.tool, $0.cli) }
        let names = skills().filter(\.enabled).prefix(Self.maxCatalogSkills).map(\.name)
        if !names.isEmpty { defs.append(Self.skillReadDefinition(names: Array(names))) }
        return defs
    }

    static func skillReadDefinition(names: [String]) -> ToolDefinition {
        ToolDefinition(
            name: skillReadToolName,
            summary: CoreLocalization.text("读取已安装技能的完整说明或其附带文件"),
            inputSchema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "enum": .array(names.map(JSONValue.string))],
                    "file": ["type": "string", "description": "可选，技能目录内的相对路径（如 references/api.md）；省略时读取 SKILL.md"]
                ],
                "required": ["name"],
                "additionalProperties": false
            ],
            source: .plugins, effect: .read, confirmation: .never, externallyExposable: true)
    }

    static func cliDefinition(_ tool: String, _ cli: AuthorizedCLI) -> ToolDefinition {
        let direct = cli.policy == .direct
        return ToolDefinition(
            name: tool,
            summary: CoreLocalization.format("运行本机命令行工具 %@。参数按 argv 数组传入，不经过 shell，不支持管道、重定向或通配符；不确定用法时先运行 --help 或读取对应技能", cli.command),
            inputSchema: [
                "type": "object",
                "properties": [
                    "args": ["type": "array", "items": ["type": "string"], "description": "传给程序的参数，不含程序名本身"],
                    "cwd": ["type": "string", "description": "可选工作目录，绝对路径或以 ~ 开头，默认用户主目录"],
                    "timeoutSeconds": ["type": "integer", "minimum": 1, "maximum": .number(Double(maxTimeout))]
                ],
                "required": ["args"],
                "additionalProperties": false
            ],
            source: .terminal,
            effect: direct ? .read : .write,
            writeKind: direct ? nil : .handoff,
            confirmation: direct ? .never : (cli.policy == .explicitDirect ? .explicitDirectOtherwiseConfirm : .always),
            externallyExposable: true)
    }

    public func adapter(named name: String, origin: CallerOrigin) -> (any ToolAdapter)? {
        switch origin {
        case .agent, .mcp: break
        case .launcher: return nil
        }
        if name == Self.skillReadToolName {
            let names = skills().filter(\.enabled).prefix(Self.maxCatalogSkills).map(\.name)
            guard !names.isEmpty else { return nil }
            return SkillReadAdapter(definition: Self.skillReadDefinition(names: Array(names)), manager: self)
        }
        guard let match = enabledCLIs().first(where: { $0.tool == name }) else { return nil }
        return CLIAdapter(definition: Self.cliDefinition(match.tool, match.cli), command: match.cli.command,
                          allowedEnvKeys: match.cli.allowedEnvKeys,
                          readOnlyPrefixes: match.cli.readOnlyArgumentPrefixes)
    }

    /// Compact catalogue for the system prompt. Full skill text is loaded with `skill_read`.
    public func guidance() -> [String] {
        var blocks: [String] = []
        let skills = skills().filter(\.enabled).prefix(Self.maxCatalogSkills)
        if !skills.isEmpty {
            var lines = ["已安装技能目录（Skill）。这里只列出名称与用途，需要时先调用 \(Self.skillReadToolName) 读取完整说明再按说明操作，同一会话读过的无需重复读取："]
            lines += skills.map { "- \($0.name)：\($0.summary.isEmpty ? "（无描述）" : $0.summary)" }
            blocks.append(lines.joined(separator: "\n"))
        }
        let clis = enabledCLIs()
        if !clis.isEmpty {
            var lines = ["已授权的本机命令行工具。用对应工具直接运行，参数为 argv 数组，不经过 shell；技能里给出的命令写法须拆成数组传入："]
            lines += clis.map { "- \($0.cli.command) → \($0.tool)" }
            blocks.append(lines.joined(separator: "\n"))
        }
        return blocks
    }
}

private struct SkillReadAdapter: ToolAdapter {
    let definition: ToolDefinition
    let manager: AICapabilityManager
    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        AdapterOutput(output: try await manager.readSkill(name: arguments["name"]?.stringValue ?? "",
                                                          file: arguments["file"]?.stringValue))
    }
}

struct CLIAdapter: ToolAdapter {
    let definition: ToolDefinition
    let command: String
    var allowedEnvKeys: [String] = []
    var readOnlyPrefixes: [[String]] = []
    var executionTimeout: Duration? { .seconds(AICapabilityManager.maxTimeout + 10) }
    var deduplicatesArguments: Bool { false }

    /// Read-only argv shapes skip the confirmation prompt; everything else keeps the configured policy.
    func isReadOnlyInvocation(_ arguments: JSONValue) -> Bool {
        guard let raw = arguments["args"]?.arrayValue else { return false }
        let args = raw.compactMap(\.stringValue)
        guard args.count == raw.count else { return false }
        return CLIReadOnlyArguments.isReadOnly(command: command, arguments: args, extraPrefixes: readOnlyPrefixes)
    }

    /// Minimal child environment: a safe allowlist plus user-forwarded keys, never Asky credentials.
    static func environment(executable: URL, allowedEnvKeys: [String],
                            source: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = TerminalRunner.sanitizedEnvironment(from: source, allowedKeys: allowedEnvKeys)
        environment["PATH"] = ([executable.deletingLastPathComponent().path] + LocalAIProcess.searchPath).joined(separator: ":")
        environment["NO_COLOR"] = "1"
        environment["TERM"] = "dumb"
        return environment
    }

    struct Invocation {
        var executable: URL
        var args: [String]
        var cwd: URL
        var timeout: Int
    }

    func invocation(_ arguments: JSONValue) throws -> Invocation {
        guard let raw = arguments["args"]?.arrayValue else {
            throw ToolError(.invalidArguments, CoreLocalization.text("命令参数必须是字符串数组"))
        }
        let args = try raw.map { value -> String in
            guard let text = value.stringValue, !text.contains("\0") else {
                throw ToolError(.invalidArguments, CoreLocalization.text("命令参数必须是字符串数组"))
            }
            return text
        }
        guard args.count <= 256, args.reduce(0, { $0 + $1.utf8.count }) <= 64 * 1024 else {
            throw ToolError(.invalidArguments, CoreLocalization.text("命令参数过长"))
        }
        guard let executable = AICapabilityManager.resolve(command) else {
            throw ToolError(.unavailable, CoreLocalization.format("未找到可执行程序：%@", command))
        }
        var cwd = FileManager.default.homeDirectoryForCurrentUser
        if let path = arguments["cwd"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            let url = AICapabilityManager.expand(path)
            var isDirectory: ObjCBool = false
            guard path.hasPrefix("/") || path.hasPrefix("~"),
                  FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw ToolError(.invalidArguments, CoreLocalization.format("工作目录不存在：%@", path))
            }
            cwd = url
        }
        let timeout = arguments["timeoutSeconds"]?.clampedInt(in: 1...AICapabilityManager.maxTimeout)
            ?? AICapabilityManager.defaultTimeout
        return Invocation(executable: executable, args: args, cwd: cwd,
                          timeout: timeout)
    }

    static func display(_ command: String, _ args: [String]) -> String {
        ([command] + args.map { arg in
            arg.isEmpty || arg.contains(where: { $0.isWhitespace || "\"'$`\\|&;<>()*?".contains($0) })
                ? "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'" : arg
        }).joined(separator: " ")
    }

    func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        let call = try invocation(arguments)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cwd = call.cwd.path.hasPrefix(home) ? "~" + call.cwd.path.dropFirst(home.count) : call.cwd.path
        return ConfirmationPreview(target: Self.display(command, call.args),
                                   changes: [CoreLocalization.format("工作目录：%@", String(cwd))],
                                   title: CoreLocalization.format("运行 %@", command))
    }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        let call = try invocation(arguments)
        let environment = Self.environment(executable: call.executable, allowedEnvKeys: allowedEnvKeys)
        let result = try await PluginProcess.command(call.executable.path, call.args, cwd: call.cwd,
                                                     seconds: Double(call.timeout), environment: environment)
        let stdout = Self.clip(result.stdout, AICapabilityManager.maxStdoutBytes)
        let stderr = Self.clip(result.stderr, AICapabilityManager.maxStderrBytes)
        guard result.exitCode == 0 else {
            let detail = [stderr, stdout].first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
            throw ToolError(.adapterFailure, CoreLocalization.format("命令退出码 %d：%@", Int(result.exitCode), Self.clip(detail, 4 * 1024)))
        }
        return AdapterOutput(output: ["exitCode": 0, "stdout": .string(stdout), "stderr": .string(stderr)])
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        let head = String(decoding: Data(text.utf8.prefix(limit)), as: UTF8.self)
        return head + "\n…[truncated \(text.utf8.count - limit) bytes]"
    }
}
