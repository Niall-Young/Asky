import Foundation
import Contracts
import DirectActions
import LocalStore

public struct AICapabilitySettings: Codable, Sendable, Hashable {
    public var skillDirectories: [String]
    public var disabledSkills: [String]
    public init(skillDirectories: [String] = [], disabledSkills: [String] = []) {
        self.skillDirectories = skillDirectories
        self.disabledSkills = disabledSkills
    }
}

/// A `SKILL.md` folder found in one of the configured skill directories.
public struct AISkill: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var summary: String
    public var directory: URL
    public var enabled: Bool
    var folderName: String = ""
}

/// Lets Asky's AI reuse the skills already on this Mac without
/// dedicated plugins. Only a short catalogue enters the prompt; full skill text is read on demand.
public actor AICapabilityManager {
    public static let settingsKey = "ai.capabilities"
    public static let skillReadToolName = "skill_read"
    public static let skillRunToolName = "skill_run"
    public static let defaultSkillDirectories = ["~/.agents/skills", "~/.codex/skills", "~/.claude/skills"]
    static let maxCatalogSkills = 80
    static let maxSummaryCharacters = 160
    static let maxSkillBytes = 64 * 1024
    static let maxStdoutBytes = 32 * 1024
    static let maxStderrBytes = 8 * 1024
    static let defaultTimeout = 120
    static let maxTimeout = 600

    private let store: LocalStore

    public init(store: LocalStore) { self.store = store }

    public static func owns(_ toolName: String) -> Bool {
        toolName == skillReadToolName || toolName == skillRunToolName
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
        _ = LocalAIProcess.loadLoginPath
        guard store.codableSetting(Self.settingsKey, as: AICapabilitySettings.self) == nil else { return }
        store.setCodableSetting(Self.settingsKey, AICapabilitySettings(skillDirectories: Self.defaultSkillDirectories))
    }

    public static func isValidCommandName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$"#, options: .regularExpression) != nil
    }

    /// Absolute path of an executable on Asky's search path, or nil when not installed.
    public nonisolated static func resolve(_ command: String) -> URL? {
        resolve(command, in: LocalAIProcess.searchPath)
    }

    static func resolve(_ command: String, in paths: [String]) -> URL? {
        guard isValidCommandName(command) else { return nil }
        for directory in paths {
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
                result.append(AISkill(name: name, summary: summary, directory: directory, enabled: !disabled.contains(name),
                                      folderName: entry.lastPathComponent))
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

    fileprivate static func skillFile(_ relative: String, in root: URL) -> URL? {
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

    public func definitions() -> [ToolDefinition] {
        let names = skills().filter(\.enabled).prefix(Self.maxCatalogSkills).map(\.name)
        guard !names.isEmpty else { return [] }
        return [Self.skillReadDefinition(names: names), Self.skillRunDefinition(names: names)]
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

    static func skillRunDefinition(names: [String]) -> ToolDefinition {
        ToolDefinition(
            name: skillRunToolName,
            summary: CoreLocalization.text("在已启用的技能目录中运行本机命令，参数按数组传入，不经过 Shell"),
            inputSchema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "enum": .array(names.map(JSONValue.string))],
                    "command": ["type": "string", "description": "PATH 中的程序名或技能内可执行脚本的相对路径，不含参数"],
                    "args": ["type": "array", "items": ["type": "string"], "description": "每个参数单独一项，解释器的首个参数可为脚本相对路径，无参数传 []"],
                    "cwd": ["type": "string", "description": "省略或传 . 表示技能目录，也可指定绝对路径或以 ~/ 开头的路径"],
                    "timeoutSeconds": ["type": "integer", "minimum": 1, "maximum": .number(Double(maxTimeout))]
                ],
                "required": ["name", "command", "args"],
                "additionalProperties": false
            ],
            source: .terminal, effect: .write, writeKind: .handoff,
            confirmation: .always, externallyExposable: false)
    }

    public func adapter(named name: String, origin: CallerOrigin) -> (any ToolAdapter)? {
        if case .launcher = origin { return nil }
        guard let definition = definitions().first(where: { $0.name == name }) else { return nil }
        if name == Self.skillReadToolName { return SkillReadAdapter(definition: definition, manager: self) }
        guard case .agent = origin else { return nil }
        return SkillRunAdapter(definition: definition, manager: self)
    }

    /// Compact catalogue for the system prompt. Full skill text is loaded with `skill_read`.
    public func guidance() -> [String] {
        let skills = skills().filter(\.enabled).prefix(Self.maxCatalogSkills)
        guard !skills.isEmpty else { return [] }
        var lines = [
            "使用以下技能前，先用 \(Self.skillReadToolName) 按名称读取 SKILL.md，同一会话读过的无需重复读取。",
            "按说明运行本机 CLI 或技能脚本时，用同一 name 调用 \(Self.skillRunToolName)。默认在技能目录执行，省略 cwd。不要传整行 Shell 命令。",
            #"例如 CLI 传 command="my-cli", args=["--help"]，脚本传 command="python3", args=["scripts/check.py","--help"]。"#
        ]
        lines += skills.map { "- \($0.name)：\($0.summary.isEmpty ? "（无描述）" : $0.summary)" }
        return [lines.joined(separator: "\n")]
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

private struct SkillRunAdapter: ToolAdapter {
    let definition: ToolDefinition
    let manager: AICapabilityManager
    var executionTimeout: Duration? { .seconds(AICapabilityManager.maxTimeout + 10) }
    var deduplicatesArguments: Bool { false }

    struct Invocation {
        var executable: URL
        var args: [String]
        var cwd: URL
        var timeout: Int
    }

    func invocation(_ arguments: JSONValue) async throws -> Invocation {
        let name = arguments["name"]?.stringValue ?? ""
        guard let skill = await manager.skills().first(where: { $0.enabled && $0.name == name }) else {
            throw ToolError(.targetNotFound, CoreLocalization.format("技能未启用或不存在：%@", name))
        }
        let command = arguments["command"]?.stringValue ?? ""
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
        await LocalAIProcess.loadLoginPath.value
        let executable: URL
        if let program = AICapabilityManager.resolve(command) {
            executable = program
        } else if command.contains("/"), !command.contains("\0"), !command.split(separator: "/").contains(".."),
                  let script = AICapabilityManager.skillFile(command, in: skill.directory),
                  FileManager.default.isExecutableFile(atPath: script.path) {
            executable = script
        } else {
            throw ToolError(.unavailable, CoreLocalization.format("未找到可执行程序：%@", command))
        }
        var cwd = skill.directory
        if let path = arguments["cwd"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty, path != "." {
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
        ([command] + args).map { arg in
            arg.isEmpty || arg.contains(where: { $0.isWhitespace || "\"'$`\\|&;<>()*?".contains($0) })
                ? "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'" : arg
        }.joined(separator: " ")
    }

    func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        let call = try await invocation(arguments)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cwd = call.cwd.path.hasPrefix(home) ? "~" + call.cwd.path.dropFirst(home.count) : call.cwd.path
        return ConfirmationPreview(target: Self.display(call.executable.path, call.args),
                                   changes: [CoreLocalization.format("工作目录：%@", String(cwd))],
                                   title: CoreLocalization.format("运行 %@", call.executable.lastPathComponent))
    }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        let call = try await invocation(arguments)
        var environment = TerminalRunner.sanitizedEnvironment()
        environment["PATH"] = LocalAIProcess.searchPath.joined(separator: ":")
        environment["NO_COLOR"] = "1"
        environment["TERM"] = "dumb"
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
