import Foundation
import ToolService

@MainActor @Observable
final class QuickBUSetup {
    private(set) var cliInstalled: Bool?
    private(set) var skillName: String?
    private(set) var skillEnabled = false
    private(set) var installing = false
    private(set) var connected: Bool?
    private var lastCheck: ContinuousClock.Instant?
    private var lastStart: ContinuousClock.Instant?
    private var revision = 0
    private var detection = 0

    var installed: Bool { cliInstalled == true && skillName != nil }
    var enabled: Bool { installed && skillEnabled }
    var showBanner: Bool {
        #if DEBUG
        if previewBanner { return true }
        #endif
        return !enabled || connected != true
    }
    #if DEBUG
    var previewBanner = false
    #endif

    private let executor: (any QuickBUExecuting)?
    private let manager: AICapabilityManager
    private let writes: CapabilitySettingsWrites
    private let root: URL

    init(app: AppModel, executor: (any QuickBUExecuting)? = nil) {
        self.executor = executor ?? (app.keychain.isIsolated ? nil : QuickBUCLI())
        manager = app.tools.capabilities
        writes = app.capabilitySettingsWrites
        root = app.store.root.appendingPathComponent("Skills", isDirectory: true)
    }

    // Reuse the page's catalog rather than scanning any private or hard-coded directory.
    func sync(_ skills: [AISkill]) {
        let match = skills.first { $0.isQuickBU && $0.enabled } ?? skills.first(where: \.isQuickBU)
        skillName = match?.name
        setEnabled(match?.enabled == true)
    }

    func setEnabled(_ value: Bool) {
        skillEnabled = value
        if !value { clearHealth() }
    }

    private func clearHealth() {
        revision &+= 1
        connected = nil
        lastCheck = nil
        lastStart = nil
    }

    func detectCLI() async {
        guard let executor, !installing else { return }
        detection &+= 1
        let request = detection
        let found = await executor.installed()
        guard !Task.isCancelled, request == detection, !installing else { return }
        cliInstalled = found
        if !found { clearHealth() }
    }

    func invalidateHealthRequest() { revision &+= 1 }

    func pollHealth(active: Bool, interval: Duration = .seconds(4)) async {
        guard active else { return }
        while enabled && !installing && !Task.isCancelled {
            await checkHealth()
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }

    func checkHealth() async {
        guard let executor, enabled, !installing, !Task.isCancelled else { return }
        let now = ContinuousClock.now
        if let lastCheck, now - lastCheck < .seconds(3) { return }
        let allowStart = lastStart.map { now - $0 >= .seconds(60) } ?? true
        // A cancelled probe may already have started the CLI.
        if allowStart { lastStart = now }
        revision &+= 1
        let request = revision
        let result = await executor.connected(allowStart: allowStart)
        guard request == revision, enabled, !Task.isCancelled else { return }
        lastCheck = .now
        connected = result
    }

    func install() async throws {
        guard let executor, !installing, !installed else { return }
        detection &+= 1
        installing = true
        defer { installing = false }
        clearHealth()
        if !(await executor.installed()) {
            try await executor.installCLI()
            guard await executor.installed() else { throw QuickBUError.installation }
        }
        cliInstalled = true
        await writes.pending?.value
        let existing = await manager.skills().first(where: \.isQuickBU)
        if existing == nil { try await executor.installSkill(in: root) }
        if existing?.enabled != true {
            writes.enqueue { [manager, root] in
                try? await manager.enableQuickBU(adding: existing == nil ? root : nil)
            }
            await writes.pending?.value
        }
        sync(await manager.skills())
        guard enabled else { throw QuickBUError.skill }
    }
}
