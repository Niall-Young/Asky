import Foundation
import ToolService

@MainActor @Observable
final class QuickBUSetup {
    enum Operation { case install, enable }
    private(set) var status = QuickBUStatus()
    private(set) var checking = false
    private(set) var checked = false
    private(set) var operation: Operation?
    private(set) var error: QuickBUError?
    var skillEnabled = false {
        didSet { if skillEnabled && error == .skill { error = nil } }
    }
    var ready: Bool { status.version != nil && status.connected && skillEnabled }

    private let executor: (any QuickBUExecuting)?
    private let manager: AICapabilityManager
    private let writes: CapabilitySettingsWrites
    private let root: URL
    private var revision = 0

    init(app: AppModel, executor: (any QuickBUExecuting)? = nil) {
        self.executor = executor ?? (app.keychain.isIsolated ? nil : QuickBUCLI())
        manager = app.tools.capabilities
        writes = app.capabilitySettingsWrites
        root = app.store.root.appendingPathComponent("Skills", isDirectory: true)
    }

    func refresh() async {
        guard let executor, !checking, operation == nil else { return }
        let request = revision
        checking = true
        defer { if revision == request { checking = false } }
        let result = await executor.status()
        guard request == revision, !Task.isCancelled else { return }
        checked = true
        if status != result { status = result }
        if result.version != nil && error != .skill { error = nil }
    }

    func perform(_ action: Operation) async {
        guard let executor, operation == nil else { return }
        if action == .enable && (status.version == nil || skillEnabled) { return }
        if action == .install && (!checked || status.version != nil) { return }
        revision &+= 1
        checking = false
        operation = action
        error = nil
        defer { operation = nil }
        do {
            if action == .install {
                // A terminal install may have completed between the last poll and the click.
                status = await executor.status()
                if status.version == nil {
                    try await executor.installCLI()
                    status = await executor.status()
                }
                guard status.version != nil else { throw QuickBUError.installation }
            }
            operation = .enable
            await writes.pending?.value
            let existing = await manager.skills().first { $0.name == QuickBUCLI.name }
            if existing == nil { try await executor.installSkill(in: root) }
            if existing?.enabled != true {
                writes.enqueue { [manager, root] in
                    try? await manager.enableQuickBU(adding: existing == nil ? root : nil)
                }
                await writes.pending?.value
            }
            skillEnabled = await manager.skills().contains { $0.name == QuickBUCLI.name && $0.enabled }
            if !skillEnabled { throw QuickBUError.skill }
        } catch {
            self.error = operation == .enable ? .skill : (error as? QuickBUError ?? .installation)
        }
    }
}
