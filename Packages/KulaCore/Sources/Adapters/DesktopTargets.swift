import AppKit
import Contracts
import Foundation
import Search
import ToolService
import os

public struct DesktopFileSettings: Sendable {
    let scopes: [URL]
    let excluded: [String]
    let respectGitignore: Bool
    let allowProtected: Bool
    let index: LocalFileIndex?

    public init(scopes: [URL], excluded: [String], respectGitignore: Bool,
                allowProtected: Bool, index: LocalFileIndex?) {
        self.scopes = scopes
        self.excluded = excluded
        self.respectGitignore = respectGitignore
        self.allowProtected = allowProtected
        self.index = index
    }
}

/// One store per host. A reference is meaningful only to the caller that received it.
/// Caller identity comes from ToolService, never from model arguments.
public final class DesktopTargets: DesktopTargetBridge {
    enum Target: Sendable {
        case operation(OperationRef)
        case file(DesktopFile)
        case app(InstalledApp)
        case instance(DesktopProcess)
        case window(DesktopWindow)
    }

    private struct Entry: Sendable {
        let owner: CallerOrigin
        let deadline: ContinuousClock.Instant
        let target: Target
    }

    private let entries = OSAllocatedUnfairLock(initialState: [String: Entry]())
    let files: @Sendable () -> DesktopFileSettings
    let enabled: @Sendable (String) -> Bool
    let hidden: @Sendable (String) -> Bool
    let previous: @MainActor @Sendable () -> NSRunningApplication?
    let runtime: DesktopRuntime
    let lifetime: Duration

    public convenience init(files: @escaping @Sendable () -> DesktopFileSettings,
                            enabled: @escaping @Sendable (String) -> Bool,
                            hidden: @escaping @Sendable (String) -> Bool,
                            previous: @escaping @MainActor @Sendable () -> NSRunningApplication?) {
        self.init(files: files, enabled: enabled, hidden: hidden, previous: previous, runtime: DesktopRuntime())
    }

    init(files: @escaping @Sendable () -> DesktopFileSettings = {
        .init(scopes: [], excluded: [], respectGitignore: true, allowProtected: false, index: nil)
    }, enabled: @escaping @Sendable (String) -> Bool = { _ in true },
         hidden: @escaping @Sendable (String) -> Bool = { _ in false },
         previous: @escaping @MainActor @Sendable () -> NSRunningApplication? = { nil },
         runtime: DesktopRuntime, lifetime: Duration = .seconds(300)) {
        self.files = files
        self.enabled = enabled
        self.hidden = hidden
        self.previous = previous
        self.runtime = runtime
        self.lifetime = lifetime
    }

    func issue(_ target: Target) throws -> String {
        guard let owner = ToolAccess.origin else { throw staleTarget() }
        if case .agent(let id) = owner, id.isEmpty { throw staleTarget() }
        let ref = UUID().uuidString
        entries.withLock { values in
            if values.count >= 512 {
                values = values.filter { $0.value.deadline > .now }
                if values.count >= 512, let first = values.min(by: { $0.value.deadline < $1.value.deadline }) {
                    values[first.key] = nil
                }
            }
            values[ref] = Entry(owner: owner, deadline: .now + lifetime, target: target)
        }
        return ref
    }

    func target(_ ref: String) throws -> Target {
        guard let entry = entries.withLock({ $0[ref] }), entry.owner == ToolAccess.origin,
              entry.deadline > .now else { throw staleTarget() }
        return entry.target
    }

    public func resolve(targetRef ref: String) async throws -> JSONValue {
        switch try target(ref) {
        case .operation: throw staleTarget() // Resolved only by the owning domain.
        case .file(let file):
            try check(.files)
            return try await validate(file).json(ref)
        case .app(let app):
            try check(.apps)
            try await validate(app)
            return app.json(ref)
        case .instance(let process):
            try check(.apps)
            return try await validate(process).json(ref)
        case .window(let window):
            try check(.windows)
            try await validate(window)
            return window.json(ref, internalCall: ToolAccess.inChat)
        }
    }

    func check(_ domain: DesktopDomain) throws {
        if let denial = ToolAccess.denial(for: domain.source, feature: domain == .windows ? .windowManagement : nil) {
            throw DesktopStop(denial)
        }
        guard enabled(domain.command) else {
            throw DesktopStop(.commandDisabled(domain.command, settingsTab: domain == .windows ? "windows" : "search"))
        }
        if domain == .windows && !runtime.trusted() { throw axDenied() }
    }
}

func staleTarget() -> ToolError {
    ToolError(.conflict, CoreLocalization.text("目标已变更或引用已过期，请重新查询"))
}

func invalidTarget(_ key: String) -> ToolError {
    ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 类型无效", key))
}

func axDenied() -> DesktopStop {
    DesktopStop(.missingPermission(.accessibility), output: DesktopPermissionReceipt.denied(.accessibility))
}

func desktopIO<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try Task.checkCancellation()
    let value: T = try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .utility).async { continuation.resume(with: Result { try work() }) }
    }
    try Task.checkCancellation()
    return value
}

func desktopResult(_ action: String, _ status: String, _ values: [String: JSONValue] = [:]) -> AdapterOutput {
    var out = AdapterOutput(output: .object(values.merging(["action": .string(action), "status": .string(status)]) { _, v in v }))
    switch status {
    case "pending": out.routeOutcome = .pending
    case "failed", "partial": out.routeOutcome = .failed(status)
    case "notFound": out.routeOutcome = .notFound
    default: break
    }
    return out
}

enum DesktopDomain: String, CaseIterable {
    case files, apps, windows

    var command: String {
        switch self {
        case .files: "files"
        case .apps: "applications"
        case .windows: "windowManagement"
        }
    }

    var source: DataSourceID { self == .windows ? .windowManagement : .launcher }
    var name: String { "asky_" + rawValue }
    var summary: String {
        switch self {
        case .files: CoreLocalization.text("在启动器搜索范围内查找、预览和打开文件")
        case .apps: CoreLocalization.text("查找应用并控制指定的运行实例")
        case .windows: CoreLocalization.text("查找和管理窗口、分屏与多窗口场景")
        }
    }

    var actions: [String] {
        switch self {
        case .files: ["search", "recent", "children", "stat", "preview", "open", "reveal", "copy"]
        case .apps: ["search", "running", "frontmost", "launch", "activate", "hide", "quit", "forceQuit", "restart", "reveal", "copyBundleID"]
        case .windows: ["list", "focus", "minimize", "close", "tile", "rooms", "captureRoom", "restoreRoom"]
        }
    }
}

protocol DesktopAdapter: DesktopWritePlanning {
    var domain: DesktopDomain { get }
    var bridge: DesktopTargets { get }
    var properties: [String: JSONValue] { get }
    func read(_ arguments: JSONValue) async throws -> AdapterOutput
}

extension DesktopAdapter {
    var definition: ToolDefinition {
        var schema = properties
        schema["action"] = choices(domain.actions)
        return ToolDefinition(name: domain.name, summary: domain.summary,
                              inputSchema: Args.schema(schema, required: ["action"]),
                              source: domain.source, effect: .write, writeKind: .modify,
                              confirmation: .explicitDirectOtherwiseConfirm, externallyExposable: false)
    }

    func definition(for origin: CallerOrigin) -> ToolDefinition {
        var def = definition
        def.agentExposable = bridge.enabled(domain.command)
        return def
    }

    func resolvedDefinition(_ arguments: JSONValue, origin: CallerOrigin) -> ToolDefinition {
        var def = definition(for: origin)
        if let action = arguments["action"]?.stringValue, domain.actions.contains(action),
           ["search", "recent", "children", "stat", "preview", "running", "frontmost", "list", "rooms"].contains(action) {
            def.effect = .read
            def.writeKind = nil
            def.confirmation = .never
        }
        return def
    }

    func requiresFreshApproval(_ arguments: JSONValue) async throws -> Bool {
        DesktopActionPolicy.requiresFreshApproval(tool: domain.name, action: arguments["action"]?.stringValue ?? "",
                                                  batch: arguments["instanceRefs"] != nil)
    }

    func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        try await plan(arguments).confirmationPreview
    }

    func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        try await read(arguments)
    }

    func validate(_ a: JSONValue, keys: [String: Set<String>]) throws -> String {
        let action = try Args.requiredString(a, "action")
        guard let allowed = keys[action], a["action"]?.stringValue == action else { throw invalidTarget("action") }
        for (key, value) in a.objectValue ?? [:] where key != "action" {
            guard allowed.contains(key) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 不适用于动作 %@", key, action))
            }
            if key == "limit" {
                guard let n = value.numberValue, (1...30).contains(n), n.rounded() == n else { throw invalidTarget(key) }
            } else if key != "instanceRefs" {
                guard let text = value.stringValue, !text.isEmpty, !text.contains("\0") else { throw invalidTarget(key) }
            }
        }
        try bridge.check(domain)
        return action
    }
}

func choices(_ values: [String]) -> JSONValue {
    ["type": "string", "enum": .array(values.map(JSONValue.string))]
}
