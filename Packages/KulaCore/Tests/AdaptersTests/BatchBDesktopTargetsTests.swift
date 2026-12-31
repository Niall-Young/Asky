import Foundation
import Testing
import os
@testable import Adapters
@testable import Contracts
@testable import LocalStore
@testable import ToolService

@Suite(.serialized)
struct BatchBDesktopTargetsTests {
    private static let agent = CallerOrigin.agent(sessionID: "local")
    private static let mcp = CallerOrigin.mcp(instanceID: "remote")

    private final class Fixture: Sendable {
        let root: URL
        let store: LocalStore
        let approvals = OSAllocatedUnfairLock(initialState: [ConfirmationRequest]())
        let effects = OSAllocatedUnfairLock(initialState: [String]())
        let sources = OSAllocatedUnfairLock(initialState: Set(DataSourceID.allCases))
        let trusted = OSAllocatedUnfairLock(initialState: true)
        let disabled = OSAllocatedUnfairLock(initialState: Set<String>())
        let instances: OSAllocatedUnfairLock<[DesktopProcess]>
        let service: ToolService
        let index: LocalFileIndex
        let room: WindowRoom

        init(hideOthers: Bool = false, approve: Bool = false, replaceDuringApproval: Bool = false) throws {
            root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = try LocalStore(inMemoryWithRoot: root)
            index = LocalFileIndex(cacheDirectory: root.appending(path: "cache"))
            let bundle = root.appending(path: "Test.app")
            try FileManager.default.createDirectory(at: bundle.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "test.editor", "CFBundleExecutable": "Test",
                "CFBundlePackageType": "APPL"], format: .xml, options: 0).write(to: bundle.appending(path: "Contents/Info.plist"))
            let binary = bundle.appending(path: "Contents/MacOS/Test")
            try Data("fixture".utf8).write(to: binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            instances = OSAllocatedUnfairLock(initialState: [Self.process(path: bundle.path)])
            room = WindowRoom(name: "Layout", items: (1...3).map {
                WindowRoomItem(bundleIdentifier: "test.app", applicationName: "Demo", windowIndex: $0)
            }, hideOtherWindows: hideOthers)
            let instance = MCPInstance(id: "remote", name: "Test", enabled: true, readOnly: false, sources: Array(DataSourceID.allCases))
            service = ToolService(store: store, policy: { [sources] in
                PolicySnapshot(enabledSources: sources.withLock { $0 }, mcpInstances: ["remote": instance], approvalMode: .fullAccess)
            }, presenter: { [approvals, instances] request in
                approvals.withLock { $0.append(request) }
                if replaceDuringApproval { instances.withLock { $0 = [Self.process(path: bundle.path, start: 999)] } }
                return approve ? .approvedForSession : .rejected
            })
        }

        static func process(path: String, start: TimeInterval = 100, bundle: String = "test.editor") -> DesktopProcess {
            DesktopProcess(name: "Editor", bundleID: bundle, pid: 42, launchTime: Date(timeIntervalSince1970: start),
                           path: path, hidden: false, active: true)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func install(lifetime: Duration = .seconds(300)) async {
            let runtime = DesktopRuntime(
                trusted: { [trusted] in trusted.withLock { $0 } },
                running: { [instances] in instances.withLock { $0 } },
                fileAction: { [effects] action, _, _ in
                    effects.withLock { $0.append(action) }
                    return desktopResult(action, "opened", ["opened": true])
                },
                appAction: { [effects] action, _ in
                    effects.withLock { $0.append(action) }
                    return desktopResult(action, "completed", ["active": true])
                },
                processAction: { [effects] action, _, _ in
                    effects.withLock { $0.append(action) }
                    return desktopResult(action, "completed")
                },
                windows: { [instances] in
                    let owner = instances.withLock { $0[0] }
                    return ["one", "two"].map { name in
                        DesktopWindow(entry: .init(id: name, title: name, application: owner.name, applicationPath: owner.path,
                            processIdentifier: owner.pid), owner: owner, snapshot: nil)
                    }
                },
                windowAction: { [effects] action, window, command, _ in
                    effects.withLock { $0.append((command?.rawValue ?? action) + "/" + window.entry.title) }
                    return action != "close"
                },
                capture: {
                    [false, true].map { full in
                        WindowRoomCapturedWindow(id: UUID().uuidString, bundleIdentifier: "test.editor",
                            applicationName: "Editor", applicationPath: "", windowTitle: "Test", frame: .zero,
                            display: .primary, displayName: "Display", normalizedRect: .full, isFullScreen: full, appRank: 0)
                    }
                },
                restore: { [effects] layout, _ in
                    #expect(!layout.hideOtherWindows)
                    effects.withLock { $0.append("restore") }
                    let outcomes: [WindowRoomItemOutcome] = [.placed(fellBackToPrimary: true), .skippedFullScreen, .skippedUnavailable]
                    let results = zip(layout.items, outcomes).map {
                        WindowRoomItemResult(itemID: $0.id, applicationName: $0.applicationName, bundleIdentifier: $0.bundleIdentifier, outcome: $1)
                    }
                    return WindowRoomRestoreReport(roomID: layout.id, roomName: layout.name, results: results)
                })
            let bridge = DesktopTargets(files: { [root, index] in
                DesktopFileSettings(scopes: [root.appending(path: "files")], excluded: ["excluded"],
                                    respectGitignore: true, allowProtected: true, index: index)
            }, enabled: { [disabled] key in !disabled.withLock { $0.contains(key) } }, runtime: runtime, lifetime: lifetime)
            let config = AskyBuiltinToolsConfig(store: store, windowRooms: { [room] in [room] },
                desktopBridges: DesktopBridges(target: bridge), saveWindowRoom: { [effects] value in
                    effects.withLock { $0.append("capture/\(value.items.count)") }
                }, searchApps: { [root] _, _ in
                    [["id": .string(root.appending(path: "Test.app").path), "title": "Editor"]]
                })
            for adapter in config.adapters() { await service.register(adapter) }
        }

        func call(_ tool: String, _ args: JSONValue, origin: CallerOrigin = agent, user: String = "") async -> ExecutionResult {
            let context = MemoryWriteContext(request: .init(sessionID: "local", text: user))
            return await MemoryWriteContext.$current.withValue(context) {
                await service.submit(.init(tool: tool, arguments: args, origin: origin, intent: .explicitRequest))
            }
        }

        func processRef() async throws -> JSONValue {
            let result = await call("asky_apps", ["action": "running"])
            return try #require(result.output?["items"]?.arrayValue?.first?["instanceRef"])
        }
    }

    @Test func fileBoundaryPreviewExpiryAndReplacement() async throws {
        let f = try Fixture()
        let dir = f.root.appending(path: "files")
        try FileManager.default.createDirectory(at: dir.appending(path: "excluded"), withIntermediateDirectories: true)
        for name in ["safe.txt", "quote.pdf", ".hidden.txt", "ignored.txt", "excluded/no.txt", "bad.command", "bad.webloc",
                     "bad.workflow", "bad.app", "trick.txt", "mode.txt", "fake.pdf"] {
            try Data("hello".utf8).write(to: dir.appending(path: name))
        }
        // Launcher evaluates .gitignore only inside a Git worktree.
        try FileManager.default.createDirectory(at: dir.appending(path: ".git"), withIntermediateDirectories: true)
        try Data("ignored.txt\n".utf8).write(to: dir.appending(path: ".gitignore"))
        try Data("#!/bin/sh\n".utf8).write(to: dir.appending(path: "trick.txt"))
        try Data([0xcf, 0xfa, 0xed, 0xfe]).write(to: dir.appending(path: "fake.pdf"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appending(path: "mode.txt").path)
        let outside = f.root.appending(path: "outside.txt")
        try Data("private".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: dir.appending(path: "link.txt"), withDestinationURL: outside)
        await f.install()
        let children = await f.call("asky_files", ["action": "children", "path": .string(dir.path)], user: dir.path)
        let rows = try #require(children.output?["items"]?.arrayValue)
        let names = Set(rows.compactMap { $0["name"]?.stringValue })
        #expect(names.isDisjoint(with: ["link.txt", "ignored.txt", ".hidden.txt", "excluded", "bad.app"]))
        let ref = try #require(rows.first { $0["name"] == "safe.txt" }?["fileRef"])
        let safe = dir.appending(path: "safe.txt")
        let preview = await f.call("asky_files", ["action": "preview", "fileRef": ref])
        #expect(preview.output?["excerpt"] == "hello")
        #expect(preview.output?["size"] == 5 && preview.output?["mtime"] != nil && preview.output?["uti"] != nil)
        #expect(await f.call("asky_files", ["action": "open", "path": .string(safe.path)]).status == .failed)
        #expect(await f.call("asky_files", ["action": "open", "fileRef": ref], origin: .agent(sessionID: "other")).status == .failed)
        for name in ["link.txt", "trick.txt", "mode.txt", "fake.pdf", "bad.app", "bad.command", "bad.workflow", "bad.webloc", "excluded/no.txt"] {
            let path = dir.appending(path: name).path
            #expect(await f.call("asky_files", ["action": "open", "path": .string(path)], user: path).status == .failed)
        }
        #expect(f.effects.withLock { $0.isEmpty })
        #expect(await f.call("asky_files", ["action": "open", "fileRef": ref]).output?["opened"] == true)
        for mode in ["name", "path", "file"] {
            let copied = await f.call("asky_files", ["action": "copy", "copyAs": .string(mode), "fileRef": ref])
            #expect(copied.status == .completed)
        }
        #expect(await f.call("asky_files", ["action": "reveal", "fileRef": ref]).status == .completed)
        try Data("new".utf8).write(to: safe, options: .atomic)
        #expect(await f.call("asky_files", ["action": "open", "fileRef": ref]).error?.code == .conflict)
        await f.install(lifetime: .zero)
        let stat = await f.call("asky_files", ["action": "stat", "path": .string(safe.path)], user: safe.path)
        let expired = try #require(stat.output?["fileRef"])
        #expect(await f.call("asky_files", ["action": "open", "fileRef": expired]).error?.code == .conflict)
        #expect(f.effects.withLock { $0 } == ["open", "copy", "copy", "copy", "reveal"])
    }

    @Test func indexFiltersAndColdPath() async throws {
        let f = try Fixture()
        let dir = f.root.appending(path: "files")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["quote.pdf", "quote.txt"] { try Data().write(to: dir.appending(path: name)) }
        await f.install()
        let path = dir.appending(path: "quote.pdf").path
        let cold = await f.call("asky_files", ["action": "search", "query": .string(path)], user: path)
        #expect(cold.output?["indexStatus"] == "idle")
        #expect(cold.output?["items"]?.arrayValue?.count == 1)
        f.index.configure(scopes: [dir], excluded: ["excluded"], allowProtectedFolders: true)
        for _ in 0..<100 where !f.index.hasReadySnapshot { try await Task.sleep(for: .milliseconds(25)) }
        let result = await f.call("asky_files", ["action": "search", "query": "quote", "type": "pdf"])
        #expect(result.output?["indexStatus"] == "ready")
        #expect(result.output?["items"]?.arrayValue?.count == 1)
        #expect(result.output?["items"]?.arrayValue?.first?["name"] == "quote.pdf")
    }

    @Test func freshApprovalSurvivesFullAccessAndRejection() async throws {
        let f = try Fixture()
        await f.install()
        let ref = try await f.processRef()
        for action in ["quit", "forceQuit", "restart", "quit"] {
            let result = await f.call("asky_apps", ["action": .string(action), "instanceRef": ref])
            #expect(result.error?.code == .userRejected)
        }
        #expect(await f.call("asky_apps", ["action": "hide", "instanceRefs": .array([ref])]).error?.code == .userRejected)
        let listed = await f.call("asky_windows", ["action": "list"])
        let window = try #require(listed.output?["windows"]?.arrayValue?.last?["windowRef"])
        for _ in 0..<2 {
            #expect(await f.call("asky_windows", ["action": "close", "windowRef": window]).error?.code == .userRejected)
        }
        let requests = f.approvals.withLock { $0 }
        #expect(requests.count == 7)
        #expect(requests.allSatisfy { $0.requiresFreshApproval && $0.target.contains("PID 42") })
        #expect(f.effects.withLock { $0.isEmpty })
    }

    @Test func reuseDuringApprovalAndKnownAppReadback() async throws {
        let f = try Fixture(approve: true, replaceDuringApproval: true)
        await f.install()
        let prior = try await f.processRef()
        let searched = await f.call("asky_apps", ["action": "search", "query": "Editor"])
        let app = try #require(searched.output?["items"]?.arrayValue?.first?["appRef"])
        #expect(await f.call("asky_apps", ["action": "launch", "appRef": app]).output?["active"] == true)
        #expect(await f.call("asky_apps", ["action": "activate", "instanceRef": prior]).status == .completed)
        #expect(f.approvals.withLock { $0.isEmpty })
        #expect(await f.call("asky_apps", ["action": "quit", "instanceRef": prior]).error?.code == .conflict)
        f.instances.withLock { $0 = [Fixture.process(path: $0[0].path, bundle: "different")] }
        #expect(await f.call("asky_apps", ["action": "forceQuit", "instanceRef": prior]).error?.code == .conflict)
        #expect(f.effects.withLock { $0 } == ["launch", "activate"])
        #expect(f.approvals.withLock { $0.count } == 1)
    }

    @Test func allTilingCommandsAndLegacyDisambiguation() async throws {
        let f = try Fixture(approve: true)
        await f.install()
        let list = await f.call("window_list", [:])
        let id = try #require(list.output?["windows"]?.arrayValue?.last?["id"])
        let commands = try #require(list.output?["tilingCommands"]?.arrayValue)
        #expect(commands.map { $0["id"]?.stringValue } == WindowTilingCommandID.allCases.map(\.rawValue))
        for cmd in WindowTilingCommandID.allCases {
            let r = await f.call("asky_windows", ["action": "tile", "command": .string(cmd.rawValue), "windowRef": id])
            #expect(r.status == .completed)
        }
        #expect(f.effects.withLock { $0 } == WindowTilingCommandID.allCases.map { $0.rawValue + "/two" })
        #expect(await f.call("window_tile", ["command": "center", "appName": "Editor", "windowID": id]).error?.code == .invalidArguments)
        #expect(await f.call("window_tile", ["command": "center", "appName": "Editor"]).output?["candidates"]?.arrayValue?.count == 2)
        #expect(await f.call("window_tile", ["command": "center", "windowID": id]).status == .completed)
        #expect(await f.call("asky_windows", ["action": "close", "windowRef": id]).status == .pendingVerification)
        f.disabled.withLock { _ = $0.insert("center") }
        #expect(await f.call("window_tile", ["command": "center", "windowID": id]).output?["status"] == "commandDisabled")
    }

    @Test func partialRoomReportAndBoundBatchHide() async throws {
        let f = try Fixture(hideOthers: true, approve: true)
        await f.install()
        for tool in ["asky_windows", "window_restore_room"] {
            let args: JSONValue = tool == "asky_windows" ? ["action": "restoreRoom", "name": "Layout"] : ["name": "Layout"]
            let result = await f.call(tool, args)
            #expect(result.output?["status"] == "partial")
            #expect(result.output?["perTarget"]?.arrayValue?.count == 3)
            for key in ["restored", "skipped", "failed"] { #expect(result.output?[key]?.arrayValue?.count == 1) }
            #expect(result.output?["restored"]?.arrayValue?.first?["fellBackToPrimary"] == true)
            #expect(result.output?["hiddenOtherAppCount"] == 1)
        }
        #expect(f.approvals.withLock { $0.count == 2 && $0.allSatisfy(\.requiresFreshApproval) })
    }

    @Test func scopedSingleActionsAndRoomCapture() async throws {
        let f = try Fixture()
        await f.install()
        let process = await f.call("asky_apps", ["action": "frontmost", "context": "current"])
        let ref = try #require(process.output?["instanceRef"])
        #expect(process.output?["pid"] == 42 && process.output?["launchTime"] == 100)
        let missing = await f.call("asky_apps", ["action": "frontmost", "context": "previousExternal"])
        #expect(missing.output?["status"] == "notFound")
        for action in ["hide", "copyBundleID", "reveal"] {
            #expect(await f.call("asky_apps", ["action": .string(action), "instanceRef": ref]).status == .completed)
        }
        let list = await f.call("asky_windows", ["action": "list"])
        let id = try #require(list.output?["windows"]?.arrayValue?.first?["windowRef"])
        for action in ["focus", "minimize"] {
            #expect(await f.call("asky_windows", ["action": .string(action), "windowRef": id]).status == .completed)
        }
        let captured = await f.call("asky_windows", ["action": "captureRoom", "name": "Desk"])
        #expect(captured.output?["windowCount"] == 1)
        #expect(f.effects.withLock { $0 } == ["hide", "copyBundleID", "reveal", "focus/one", "minimize/one", "capture/1"])
        #expect(f.approvals.withLock { $0.isEmpty })
    }

    @Test func missingAccessibilityBeforeApproval() async throws {
        let f = try Fixture()
        f.trusted.withLock { $0 = false }
        await f.install()
        for action in DesktopDomain.windows.actions {
            let r = await f.call("asky_windows", ["action": .string(action)])
            #expect(r.status == .rejected)
            #expect(r.output?["status"] == "permissionDenied" && r.output?["permission"] == "accessibility")
            #expect(r.output?["settingsURL"] == "asky://settings/permissions")
        }
        #expect(f.approvals.withLock { $0.isEmpty })
        #expect(f.effects.withLock { $0.isEmpty })
    }

    @Test func discoveryAndMCPIsolation() async throws {
        let f = try Fixture()
        await f.install()
        let internalNames = Set(await f.service.definitions(for: Self.agent).map(\.name))
        let externalNames = Set(await f.service.definitions(for: Self.mcp).map(\.name))
        for domain in DesktopDomain.allCases {
            #expect(internalNames.contains(domain.name))
            #expect(!externalNames.contains(domain.name))
            #expect(await f.call(domain.name, ["action": "list"], origin: Self.mcp).error?.code == .notExposed)
            let found = await f.call("asky_search", ["scopes": ["capabilities"], "query": .string(domain.name)])
            #expect(found.output?["results"]?.arrayValue?.first?["domain"] == .string(domain.rawValue))
        }
        for tool in ["window_list", "window_tile", "window_capture_room", "window_restore_room"] {
            #expect(!internalNames.contains(tool) && externalNames.contains(tool))
        }
        let listed = await f.call("window_list", [:], origin: Self.mcp)
        let row = try #require(listed.output?["windows"]?.arrayValue?.first)
        #expect(row["windowRef"] == nil)
        let id = try #require(row["id"])
        #expect(await f.call("window_tile", ["windowID": id, "command": "center"]).error?.code == .conflict)
        #expect(await f.call("window_tile", ["action": "close", "windowID": id], origin: Self.mcp).error?.code == .invalidArguments)
        f.disabled.withLock { _ = $0.insert("files") }
        let found = await f.call("asky_search", ["scopes": ["capabilities"], "query": "asky_files"])
        #expect(found.output?["results"]?.arrayValue?.isEmpty == true)
        f.sources.withLock { _ = $0.remove(.windowManagement) }
        #expect(await f.call("asky_windows", ["action": "list"]).error?.code == .sourceDisabled)
    }
}
