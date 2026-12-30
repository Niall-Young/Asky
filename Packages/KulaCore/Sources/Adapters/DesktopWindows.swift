import AppKit
import Contracts
import Foundation
import ToolService

struct DesktopRuntime: Sendable {
    var trusted: @Sendable () -> Bool = { AXIsProcessTrusted() }
    var running: @MainActor @Sendable () -> [DesktopProcess] = {
        NSWorkspace.shared.runningApplications.compactMap { DesktopProcess.snapshot($0) }
    }
    var fileAction: @MainActor @Sendable (String, URL, String?) throws -> AdapterOutput = DesktopFiles.perform
    var appAction: @MainActor @Sendable (String, InstalledApp) async throws -> AdapterOutput = DesktopApps.perform(_:app:)
    var processAction: @MainActor @Sendable (String, DesktopProcess, InstalledApp?) async throws -> AdapterOutput = DesktopApps.perform(_:process:restart:)
    var windows: @MainActor @Sendable () async throws -> [DesktopWindow] = {
        let snapshot = try await ToolService.launcherWindows()
        return snapshot.entries.compactMap { entry in
            guard let owner = DesktopProcess.snapshot(NSRunningApplication(processIdentifier: entry.processIdentifier)) else { return nil }
            return DesktopWindow(entry: entry, owner: owner, snapshot: snapshot)
        }
    }
    var windowAction: @MainActor @Sendable (String, DesktopWindow, WindowTilingCommandID?, WindowTilingOptions) async throws -> Bool = DesktopWindow.perform
    var capture: @MainActor @Sendable () async throws -> [WindowRoomCapturedWindow] = { try await ToolService.captureWindowRoomCandidates() }
    var restore: @MainActor @Sendable (WindowRoom, WindowTilingOptions) async throws -> WindowRoomRestoreReport = {
        try await ToolService.restoreWindowRoom($0, options: $1)
    }
}

struct DesktopWindow: Sendable {
    let entry: LauncherWindowSnapshot.Entry
    let owner: DesktopProcess
    let snapshot: LauncherWindowSnapshot?

    func json(_ ref: String, internalCall: Bool) -> JSONValue {
        var row: [String: JSONValue] = ["id": .string(ref), "title": .string(entry.title),
            "application": .string(entry.application), "isMinimized": .bool(entry.isMinimized)]
        if internalCall {
            row["windowRef"] = .string(ref)
            row["windowID"] = .string(ref)
        }
        return .object(row)
    }

    @MainActor static func perform(_ action: String, _ window: Self, _ command: WindowTilingCommandID?,
                                   _ options: WindowTilingOptions) async throws -> Bool {
        try Task.checkCancellation()
        guard let snapshot = window.snapshot else { throw staleTarget() }
        _ = try window.owner.live()
        let id = window.entry.id
        switch action {
        case "focus", "minimize":
            if action == "focus" {
                try await ToolService.activateLauncherWindow(id, in: snapshot)
            } else if !(try await snapshot.desktopWindowState(id)).minimized {
                _ = try await ToolService.minimizeLauncherWindow(id, in: snapshot)
            }
            for attempt in 0..<4 {
                if attempt > 0 { try await Task.sleep(for: .milliseconds(80)) }
                let state = try await snapshot.desktopWindowState(id)
                if action == "focus" ? state.focused : state.minimized { return true }
            }
            return false
        case "close":
            try await ToolService.closeLauncherWindow(id, in: snapshot)
            let closed = await ToolService.waitForLauncherWindowClosed(id, in: snapshot)
            guard AXIsProcessTrusted() else { throw axDenied() }
            return closed
        case "tile":
            guard let command else { throw invalidTarget("command") }
            try await ToolService.applyWindowTilingCommand(command, options: options, forWindowID: id, in: snapshot)
        default: throw invalidTarget("action")
        }
        return true
    }
}

extension DesktopTargets {
    @MainActor func validate(_ window: DesktopWindow) async throws {
        try check(.windows)
        guard runtime.running().contains(where: window.owner.matches) else { throw staleTarget() }
        do { try await window.snapshot?.validateDesktopWindow(window.entry.id) }
        catch WindowSearchError.accessibility { throw axDenied() }
        catch { throw staleTarget() }
    }
}

struct DesktopWindows: DesktopAdapter {
    let bridge: DesktopTargets
    let config: AskyBuiltinToolsConfig
    let domain = DesktopDomain.windows

    var properties: [String: JSONValue] {
        ["query": Args.stringProp, "windowRef": Args.stringProp, "windowID": Args.stringProp,
         "appName": Args.stringProp, "command": Args.stringProp, "id": Args.stringProp,
         "name": Args.stringProp, "keyword": Args.stringProp, "roomRef": Args.stringProp]
    }

    private func windows() async throws -> [DesktopWindow] {
        do { return try await bridge.runtime.windows() }
        catch WindowSearchError.accessibility { throw axDenied() }
    }

    func read(_ a: JSONValue) async throws -> AdapterOutput {
        let action = try validate(a, keys: ["list": ["query"], "rooms": ["query"]])
        let query = a["query"]?.stringValue ?? ""
        let rooms = config.windowRooms().filter { room in
            query.isEmpty || room.name.localizedStandardContains(query) || PinyinMatcher.matches(query, in: room.name)
        }
        var data: [String: JSONValue] = ["rooms": .array(rooms.map { room in
            var row: [String: JSONValue] = ["id": .string(room.id.uuidString), "name": .string(room.name),
                "windowCount": .number(Double(room.items.count)), "apps": .array(room.uniqueApplicationNames.map(JSONValue.string))]
            if ToolAccess.inChat { row["roomRef"] = .string(room.id.uuidString) }
            return .object(row)
        })]
        if action == "list" {
            let matches = try await windows().filter {
                query.isEmpty || $0.entry.title.localizedStandardContains(query) || $0.entry.application.localizedStandardContains(query)
                    || PinyinMatcher.matches(query, in: $0.entry.title) || PinyinMatcher.matches(query, in: $0.entry.application)
            }
            data["windows"] = .array(try await rows(Array(matches.prefix(40))))
            data["accessibilityAuthorized"] = true
            data["tilingCommands"] = .array(WindowTilingCommandID.allCases.filter { bridge.enabled($0.rawValue) }.map {
                ["id": .string($0.rawValue), "title": .string(CoreLocalization.text(WindowTilingCatalog.command($0).titleKey))]
            })
        }
        return desktopResult(action, "completed", data)
    }

    private func rows(_ windows: [DesktopWindow]) async throws -> [JSONValue] {
        let issued = try windows.map { ($0, try bridge.issue(.window($0))) }
        if ToolAccess.inChat, let capture = config.desktopBridges.capture as? DesktopCaptureBridge {
            await capture.bindWindowReferences(issued)
        }
        return issued.map { $0.json($1, internalCall: ToolAccess.inChat) }
    }

    private func select(_ a: JSONValue, action: String) async throws -> DesktopWindow {
        let keys = ["windowRef", "windowID", "appName"].filter { a[$0] != nil }
        guard keys.count <= 1, action == "tile" || !keys.isEmpty else { throw invalidTarget("windowRef") }
        if let ref = (a["windowRef"] ?? a["windowID"])?.stringValue {
            guard case .window(let window) = try bridge.target(ref) else { throw staleTarget() }
            return window
        }
        let candidates = try await windows()
        if let name = a["appName"]?.stringValue {
            let exact = candidates.filter { $0.entry.application.caseInsensitiveCompare(name) == .orderedSame }
            let matches = exact.isEmpty ? candidates.filter {
                $0.entry.application.localizedStandardContains(name) || PinyinMatcher.matches(name, in: $0.entry.application)
            } : exact
            guard let only = matches.first else {
                throw ToolError(.targetNotFound, CoreLocalization.format("未找到匹配的应用窗口：%@", name))
            }
            if matches.count > 1 {
                throw DesktopStop(.failed("ambiguousTarget"), output: ["status": "ambiguousTarget",
                    "candidates": .array(try await rows(Array(matches.prefix(40))))])
            }
            return only
        }
        guard let front = candidates.first(where: { $0.owner.active && !$0.entry.isMinimized }) else { throw staleTarget() }
        return front
    }

    func plan(_ a: JSONValue) async throws -> DesktopWrite {
        let keys: Set<String> = ["windowRef", "windowID", "appName"]
        let action = try validate(a, keys: ["focus": keys, "minimize": keys, "close": keys, "tile": keys.union(["command"]),
            "captureRoom": ["name", "keyword"], "restoreRoom": ["roomRef", "name", "id"]])
        if action == "captureRoom" { return try capturePlan(a) }
        if action == "restoreRoom" { return try await restorePlan(a) }
        let command = action == "tile" ? try resolveCommand(Args.requiredString(a, "command")) : nil
        let window = try await select(a, action: action)
        try await bridge.validate(window)
        let label: String = switch action {
        case "close": CoreLocalization.text("关闭窗口")
        case "minimize": CoreLocalization.text("最小化窗口")
        case "focus": CoreLocalization.text("切换窗口")
        default: CoreLocalization.text(command?.titleKey ?? "")
        }
        let preview = ConfirmationPreview(target: window.owner.label, changes: [label, window.entry.title], title: label)
        return DesktopWrite(definition, preview) {
            if let ref = (a["windowRef"] ?? a["windowID"])?.stringValue { _ = try bridge.target(ref) }
            try await bridge.validate(window)
            if let command { _ = try resolveCommand(command.id.rawValue) }
            do {
                let done = try await bridge.runtime.windowAction(action, window, command?.id, config.windowTilingOptions())
                var result: [String: JSONValue] = ["application": .string(window.entry.application),
                                                   "windowTitle": .string(window.entry.title)]
                result["windowID"] = a["windowRef"] ?? a["windowID"]
                if let command { result["command"] = .string(command.id.rawValue); result["title"] = .string(label) }
                return desktopResult(action, done ? "completed" : "pending", result)
            } catch WindowSearchError.accessibility { throw axDenied() }
        }
    }

    func resolveCommand(_ raw: String) throws -> WindowTilingCommand {
        guard let cmd = WindowTilingCatalog.command(rawValue: raw.lowercased()) ??
                WindowTilingCommandID.allCases.map(WindowTilingCatalog.command).first(where: {
                    CoreLocalization.text($0.titleKey).caseInsensitiveCompare(raw) == .orderedSame ||
                        $0.englishTitle.caseInsensitiveCompare(raw) == .orderedSame
                }) else { throw ToolError(.invalidArguments, CoreLocalization.format("未知的窗口分屏命令：%@", raw)) }
        guard bridge.enabled(cmd.id.rawValue) else { throw DesktopStop(.commandDisabled(cmd.id.rawValue, settingsTab: "windows")) }
        return cmd
    }
}

// Preserve the four existing schemas. A legacy caller cannot select a different action.
func legacyWindowArguments(_ arguments: JSONValue, action: String) throws -> JSONValue {
    guard var obj = arguments.objectValue, obj["action"] == nil, obj["roomRef"] == nil,
          obj["windowRef"] == nil || ToolAccess.inChat else { throw invalidTarget("action") }
    obj["action"] = .string(action)
    return .object(obj)
}
