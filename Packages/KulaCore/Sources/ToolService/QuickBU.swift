import Foundation
import DirectActions

public struct QuickBUStatus: Sendable, Equatable {
    public var version: String?
    public var connected: Bool

    public init(version: String? = nil, connected: Bool = false) {
        self.version = version
        self.connected = connected
    }

    public static func extensionConnected(_ json: String) -> Bool {
        struct Health: Decodable {
            let ok: Bool?
            let running: Bool?
            let extensionConnected: Bool
        }
        guard let health = try? JSONDecoder().decode(Health.self, from: Data(json.utf8)) else { return false }
        return health.ok != false && health.running != false && health.extensionConnected
    }
}

public protocol QuickBUExecuting: Sendable {
    func status() async -> QuickBUStatus
    func installCLI() async throws
    func installSkill(in root: URL) async throws
}

public enum QuickBUError: Error { case nodeRequired, installation, skill }

public struct QuickBUCLI: QuickBUExecuting {
    public init() {}
    public static let name = "quick-bu"
    public static let installCommand = "curl -fsSL https://raw.githubusercontent.com/Niall-Young/fantuan-browser-use/main/scripts/install.sh | sh"

    private var environment: [String: String] {
        var env = PluginProcess.environment()
        // Same Node and CLI search path as skill_run, including ~/.local/bin and Homebrew.
        env["PATH"] = (["/usr/bin", "/bin"] + LocalAIProcess.searchPath).joined(separator: ":")
        return env
    }

    public func status() async -> QuickBUStatus {
        guard let cli = AICapabilityManager.resolve(Self.name),
              let result = try? await PluginProcess.command(cli.path, ["--version"], seconds: 5, environment: environment),
              result.exitCode == 0 else { return .init() }
        let version = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty, version.count <= 64, !version.contains(where: \.isNewline) else { return .init() }
        let health = try? await PluginProcess.command(cli.path, ["status", "--json"], seconds: 12, environment: environment)
        // A disconnected extension exits with code 2. The CLI itself is still installed.
        return .init(version: version, connected: health?.exitCode == 0 && QuickBUStatus.extensionConnected(health?.stdout ?? ""))
    }

    public func installCLI() async throws {
        var env = environment
        // The default installer replaces links in other agents' folders. Mount only in Asky.
        env["QUICK_BU_SKIP_SKILL"] = "1"
        let result = try await PluginProcess.command("/bin/bash", ["-o", "pipefail", "-c", Self.installCommand],
                                                     seconds: 180, environment: env)
        guard result.exitCode == 0 else {
            if result.stderr.contains("Node.js") || result.stderr.contains("'node'") { throw QuickBUError.nodeRequired }
            throw QuickBUError.installation
        }
    }

    public func installSkill(in root: URL) async throws {
        guard let cli = AICapabilityManager.resolve(Self.name) else { throw QuickBUError.skill }
        // QuickBU replaces its target recursively. Never hand it a user-selected skill directory.
        let target = root.appendingPathComponent(Self.name)
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            guard fm.isReadableFile(atPath: target.appendingPathComponent("SKILL.md").path) else { throw QuickBUError.skill }
            return
        }
        let result = try await PluginProcess.command(cli.path, ["skill", "install", "--target", root.path],
                                                     seconds: 20, environment: environment)
        guard result.exitCode == 0 else { throw QuickBUError.skill }
    }
}

extension AICapabilityManager {
    /// Re-read after installation so simultaneous edits to unrelated skills survive.
    public func enableQuickBU(adding root: URL?) throws {
        var next = settings()
        if let root, !next.skillDirectories.contains(root.path) { next.skillDirectories.append(root.path) }
        next.disabledSkills.removeAll { $0 == QuickBUCLI.name }
        guard Self.scanSkills(next).contains(where: { $0.name == QuickBUCLI.name && $0.enabled }) else {
            throw QuickBUError.skill
        }
        update(next)
    }
}
