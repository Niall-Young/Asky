import Foundation
import DirectActions

public protocol QuickBUExecuting: Sendable {
    func installed() async -> Bool
    func connected(allowStart: Bool) async -> Bool
    func installCLI() async throws
    func installSkill(in root: URL) async throws
}

public enum QuickBUError: Error { case nodeRequired, installation, skill }

private final class QuickBULocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct QuickBUCLI: QuickBUExecuting {
    public static let name = "quick-bu"
    public static let installCommand = "curl -fsSL https://raw.githubusercontent.com/Niall-Young/fantuan-browser-use/main/scripts/install.sh | sh"
    private let health: @Sendable () async -> Bool?
    private let home: String
    private let paths: @Sendable () -> [String]
    private let run: @Sendable (String, [String], Double, [String: String]) async throws -> PluginCommandResult

    public init() {
        health = { await Self.readHealth() }
        home = FileManager.default.homeDirectoryForCurrentUser.path
        paths = { LocalAIProcess.searchPath }
        run = { try await PluginProcess.command($0, $1, seconds: $2, environment: $3) }
    }

    #if DEBUG
    public init(testHome: String, inherited: [String],
                command: @escaping @Sendable (String, [String], [String: String]) -> (String, String, Int32)) {
        health = { nil }
        home = testHome
        paths = { TerminalRunner.buildSearchPath(home: testHome, inherited: inherited, loginDirectories: []) }
        run = { cli, args, _, env in
            let (stdout, stderr, code) = command(cli, args, env)
            return PluginCommandResult(stdout: stdout, stderr: stderr, exitCode: code)
        }
    }
    #endif

    private var executable: URL? {
        // Avoid enumerating version managers on the normal Settings entry path.
        let common = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        return AICapabilityManager.resolve(Self.name, in: common)
            ?? AICapabilityManager.resolve(Self.name, in: paths())
    }

    private var environment: [String: String] {
        var env = PluginProcess.environment()
        // LocalAIProcess includes the login PATH, version managers and Homebrew.
        env["HOME"] = home
        env["PATH"] = (["/usr/bin", "/bin"] + paths()).joined(separator: ":")
        return env
    }

    public func installed() async -> Bool { executable != nil }

    // Passive checks must never start the daemon or wait for its Chrome handshake.
    private static func readHealth() async -> Bool? {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 0.4
        let session = URLSession(configuration: config, delegate: QuickBULocalOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "http://127.0.0.1:19222/health")!
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 64 * 1024 else { return false }
                data.append(byte)
            }
            return extensionConnected(String(decoding: data, as: UTF8.self))
        } catch { return nil }
    }

    public static func extensionConnected(_ json: String) -> Bool {
        struct Health: Decodable {
            let ok: Bool
            let extensionConnected: Bool
        }
        guard let health = try? JSONDecoder().decode(Health.self, from: Data(json.utf8)) else { return false }
        return health.ok && health.extensionConnected
    }

    public func connected(allowStart: Bool) async -> Bool {
        if let connected = await health() { return connected }
        // Only an enabled integration may start the daemon. Bound the cold Node
        // handshake and let subsequent local health probes detect a late connection.
        guard allowStart, !Task.isCancelled, let cli = executable else { return false }
        let result = try? await run(cli.path, ["status", "--json"], 2, environment)
        if let result { return Self.extensionConnected(result.stdout) }
        return await health() ?? false
    }

    public func installCLI() async throws {
        var env = environment
        // The default installer replaces links in other agents' folders. Mount only in Asky.
        env["QUICK_BU_SKIP_SKILL"] = "1"
        let result = try await run("/bin/bash", ["-o", "pipefail", "-c", Self.installCommand], 180, env)
        try checkInstallation(result, failure: .installation)
    }

    private func checkInstallation(_ result: PluginCommandResult, failure: QuickBUError) throws {
        guard result.exitCode != 0 else { return }
        let error = result.stderr
        if error.contains("Node.js") || error.contains("'node'") || error.contains("env: node:") {
            throw QuickBUError.nodeRequired
        }
        throw failure
    }

    public func installSkill(in root: URL) async throws {
        guard let cli = executable else { throw QuickBUError.skill }
        // QuickBU replaces its target recursively. Never hand it a user-selected skill directory.
        let target = root.appendingPathComponent(Self.name)
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            guard fm.isReadableFile(atPath: target.appendingPathComponent("SKILL.md").path) else { throw QuickBUError.skill }
            return
        }
        let result = try await run(cli.path, ["skill", "install", "--target", root.path], 20, environment)
        try checkInstallation(result, failure: .skill)
    }
}

extension AISkill {
    public var isQuickBU: Bool {
        name == QuickBUCLI.name || folderName == QuickBUCLI.name || directory.lastPathComponent == QuickBUCLI.name
    }
}

extension AICapabilityManager {
    /// Re-read after installation so simultaneous edits to unrelated skills survive.
    public func enableQuickBU(adding root: URL?) throws {
        var next = settings()
        if let root, !next.skillDirectories.contains(root.path) { next.skillDirectories.append(root.path) }
        guard let skill = Self.scanSkills(next).first(where: \.isQuickBU) else { throw QuickBUError.skill }
        next.disabledSkills.removeAll { $0 == skill.name }
        update(next)
    }
}
