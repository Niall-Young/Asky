import AppKit
import Contracts
import Foundation
import ToolService

struct InstalledApp: Equatable, Sendable {
    let name: String
    let path: String
    let url: URL
    let bundleID: String
    let executable: URL
    let revision: Date
    let inode: ino_t

    init(name: String, path: String) throws {
        let url = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        var info = stat()
        guard url.pathExtension.lowercased() == "app",
              let id = ToolService.readBundleIdentifier(at: url), id != Bundle.main.bundleIdentifier,
              let executable = Bundle(url: url)?.executableURL?.resolvingSymlinksInPath(),
              executable.path.hasPrefix(url.path + "/"), lstat(executable.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o111 != 0 else { throw staleTarget() }
        self.name = name
        self.path = path
        self.url = url
        self.bundleID = id
        self.executable = executable
        self.revision = Date(timeIntervalSince1970: Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9)
        self.inode = info.st_ino
    }

    func json(_ ref: String) -> JSONValue {
        ["name": .string(name), "appRef": .string(ref), "bundleID": .string(bundleID)]
    }
}

struct DesktopProcess: Sendable {
    let name: String
    let bundleID: String
    let pid: pid_t
    let launchTime: Date
    let path: String
    var hidden: Bool
    var active: Bool

    @MainActor static func snapshot(_ app: NSRunningApplication?) -> DesktopProcess? {
        guard let app, app.activationPolicy == .regular, app.processIdentifier != getpid(), !app.isTerminated,
              let id = app.bundleIdentifier, !id.isEmpty, let start = app.launchDate,
              let path = app.bundleURL?.path else { return nil }
        return Self(name: app.localizedName ?? id, bundleID: id, pid: app.processIdentifier, launchTime: start,
                    path: path, hidden: app.isHidden, active: app.isActive)
    }

    func matches(_ other: Self?) -> Bool {
        guard let other else { return false }
        return pid == other.pid && bundleID == other.bundleID && launchTime == other.launchTime && path == other.path
    }

    var label: String { "\(name) (\(bundleID), PID \(pid), \(Args.iso(launchTime)))" }

    func json(_ ref: String) -> JSONValue {
        ["instanceRef": .string(ref), "name": .string(name), "bundleID": .string(bundleID),
         "pid": .number(Double(pid)), "launchTime": .number(launchTime.timeIntervalSince1970),
         "hidden": .bool(hidden), "active": .bool(active)]
    }

    @MainActor func live() throws -> NSRunningApplication {
        guard let app = NSRunningApplication(processIdentifier: pid), matches(Self.snapshot(app)) else { throw staleTarget() }
        return app
    }
}

extension DesktopTargets {
    func validate(_ app: InstalledApp) async throws {
        guard !hidden(app.path), try await desktopIO({ try InstalledApp(name: app.name, path: app.path) }) == app
        else { throw staleTarget() }
    }

    @MainActor func validate(_ process: DesktopProcess) throws -> DesktopProcess {
        guard let current = runtime.running().first(where: process.matches), !hidden(current.path) else { throw staleTarget() }
        return current
    }
}

struct DesktopApps: DesktopAdapter {
    let bridge: DesktopTargets
    let config: AskyBuiltinToolsConfig
    let domain = DesktopDomain.apps
    var properties: [String: JSONValue] {
        ["query": Args.stringProp, "limit": Args.intProp, "context": choices(["current", "previousExternal"]),
         "appRef": Args.stringProp, "instanceRef": Args.stringProp,
         "instanceRefs": ["type": "array", "items": Args.stringProp, "maxItems": 30]]
    }

    func read(_ a: JSONValue) async throws -> AdapterOutput {
        let action = try validate(a, keys: ["search": ["query", "limit"], "running": ["query", "limit"], "frontmost": ["context"]])
        let query = a["query"]?.stringValue ?? ""
        let limit = Args.int(a["limit"], default: 10, max: 30)
        if action == "search" {
            guard let search = config.searchApps else { throw staleTarget() }
            let results = await search(query, limit)
            let apps = try await desktopIO {
                results.compactMap { item -> InstalledApp? in
                    guard let path = item["id"]?.stringValue, !bridge.hidden(path),
                          let name = item["title"]?.stringValue else { return nil }
                    return try? InstalledApp(name: name, path: path)
                }
            }
            try bridge.check(domain)
            return desktopResult(action, "completed", ["items": .array(try apps.map { $0.json(try bridge.issue(.app($0))) })])
        }
        if action == "frontmost" {
            let context = a["context"]?.stringValue ?? "current"
            guard ["current", "previousExternal"].contains(context) else { throw invalidTarget("context") }
            let process = await MainActor.run {
                context == "current" ? bridge.runtime.running().first(where: \.active) : DesktopProcess.snapshot(bridge.previous())
            }
            guard let process, !bridge.hidden(process.path) else { return desktopResult(action, "notFound") }
            let checked = try await bridge.validate(process)
            var row = checked.json(try bridge.issue(.instance(checked))).objectValue ?? [:]
            row["context"] = .string(context)
            return desktopResult(action, "completed", row)
        }
        let items = try await bridge.runtime.running().filter {
            !bridge.hidden($0.path) && (query.isEmpty || $0.name.localizedStandardContains(query)
                || $0.bundleID.localizedStandardContains(query) || PinyinMatcher.matches(query, in: $0.name))
        }.prefix(limit).map { $0.json(try bridge.issue(.instance($0))) }
        return desktopResult(action, "completed", ["items": .array(items)])
    }

    func plan(_ a: JSONValue) async throws -> DesktopWrite {
        let action = try validate(a, keys: [
            "launch": ["appRef"], "reveal": ["appRef", "instanceRef"], "copyBundleID": ["appRef", "instanceRef"],
            "activate": ["instanceRef"], "hide": ["instanceRef", "instanceRefs"],
            "quit": ["instanceRef"], "forceQuit": ["instanceRef"], "restart": ["instanceRef"],
        ])
        guard ["appRef", "instanceRef", "instanceRefs"].filter({ a[$0] != nil }).count == 1 else { throw invalidTarget("instanceRef") }
        if let ref = a["appRef"]?.stringValue {
            guard case .app(let app) = try bridge.target(ref) else { throw staleTarget() }
            try await bridge.validate(app)
            return DesktopWrite(definition, .init(target: app.name, changes: [Self.label(action), app.bundleID])) {
                try bridge.check(domain)
                _ = try await bridge.resolve(targetRef: ref)
                return try await bridge.runtime.appAction(action, app)
            }
        }
        let refs = a["instanceRefs"]?.arrayValue ?? [a["instanceRef"] ?? .null]
        guard (1...30).contains(refs.count), Set(refs).count == refs.count else { throw invalidTarget("instanceRefs") }
        let targets = try refs.map { value -> DesktopProcess in
            guard let ref = value.stringValue, case .instance(let process) = try bridge.target(ref) else { throw staleTarget() }
            return process
        }
        guard Set(targets.map(\.pid)).count == targets.count else { throw invalidTarget("instanceRefs") }
        for process in targets { _ = try await bridge.validate(process) }
        let restart: InstalledApp? = action == "restart" ? try await desktopIO {
            let app = try InstalledApp(name: targets[0].name, path: targets[0].path)
            guard app.bundleID == targets[0].bundleID else { throw staleTarget() }
            return app
        } : nil
        let title = Self.label(action)
        return DesktopWrite(definition, .init(target: targets.map(\.label).joined(separator: "\n"), changes: [title], title: title)) {
            try bridge.check(domain)
            for ref in refs { _ = try await bridge.resolve(targetRef: ref.stringValue ?? "") }
            if let restart { try await bridge.validate(restart) }
            var rows: [JSONValue] = []
            for process in targets {
                try Task.checkCancellation()
                _ = try await bridge.validate(process)
                let result = try await bridge.runtime.processAction(action, process, restart)
                if targets.count == 1 { return result }
                rows.append(result.output)
            }
            let ok = rows.allSatisfy { $0["status"] == "completed" }
            return desktopResult(action, ok ? "completed" : "partial", ["perTarget": .array(rows)])
        }
    }

    static func label(_ action: String) -> String {
        switch action {
        case "quit": CoreLocalization.text("退出应用")
        case "forceQuit": CoreLocalization.text("强制退出应用")
        case "restart": CoreLocalization.text("重新启动应用")
        case "hide": CoreLocalization.text("隐藏应用")
        case "copyBundleID": CoreLocalization.text("复制")
        case "reveal": CoreLocalization.text("在访达中显示")
        default: CoreLocalization.text("打开应用")
        }
    }

    @MainActor static func perform(_ action: String, app: InstalledApp) async throws -> AdapterOutput {
        try Task.checkCancellation()
        if action == "copyBundleID" || action == "reveal" { return try auxiliary(action, app.bundleID, app.url) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = action == "restart"
        let launched = try await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration)
        guard launched.bundleIdentifier == app.bundleID, let url = launched.bundleURL,
              try await desktopIO({ url.resolvingSymlinksInPath() == app.url }) else { throw staleTarget() }
        return try await activation(action, launched)
    }

    @MainActor static func auxiliary(_ action: String, _ id: String, _ url: URL) throws -> AdapterOutput {
        if action == "reveal" { return try DesktopFiles.perform(action, url, nil) }
        let ok = ClipboardAccess.copyText(id)
        return desktopResult(action, ok ? "completed" : "failed", ["copied": .bool(ok), "bundleID": .string(id)])
    }

    @MainActor static func activation(_ action: String, _ app: NSRunningApplication) async throws -> AdapterOutput {
        for _ in 0..<10 where !app.isActive && !app.isTerminated { try await Task.sleep(for: .milliseconds(50)) }
        return desktopResult(action, app.isTerminated ? "failed" : (app.isActive ? "completed" : "pending"),
                             ["active": .bool(app.isActive), "pid": .number(Double(app.processIdentifier)),
                              "bundleID": .string(app.bundleIdentifier ?? "")])
    }

    @MainActor static func perform(_ action: String, process: DesktopProcess, restart: InstalledApp?) async throws -> AdapterOutput {
        try Task.checkCancellation()
        let app = try process.live()
        let submitted: Bool
        switch action {
        case "copyBundleID", "reveal": return try auxiliary(action, process.bundleID, URL(fileURLWithPath: process.path))
        case "activate":
            guard app.isActive || app.activate(options: []) else { return desktopResult(action, "failed") }
            return try await activation(action, app)
        case "hide": submitted = app.isHidden || app.hide()
        case "quit", "restart": submitted = app.terminate()
        case "forceQuit": submitted = app.forceTerminate()
        default: throw invalidTarget("action")
        }
        guard submitted else { return desktopResult(action, "failed", ["pid": .number(Double(process.pid))]) }
        for _ in 0..<(action == "restart" ? 50 : 5) where !(action == "hide" ? app.isHidden : app.isTerminated) {
            try await Task.sleep(for: .milliseconds(100))
        }
        if let restart {
            guard app.isTerminated else { throw ToolError(.unavailable, CoreLocalization.text("应用未完成退出，已取消重启")) }
            guard try await desktopIO({ try InstalledApp(name: process.name, path: process.path) }) == restart else { throw staleTarget() }
            return try await perform(action, app: restart)
        }
        let done = action == "hide" ? app.isHidden : app.isTerminated
        return desktopResult(action, done ? "completed" : "pending", ["pid": .number(Double(process.pid)),
            "hidden": .bool(app.isHidden), "terminated": .bool(app.isTerminated)])
    }
}
