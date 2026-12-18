import AppKit
import Contracts
import LocalStore
import ToolService

@main @MainActor
private enum PluginLauncherRegression {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "PluginLauncher", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func until(line: Int = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NSError(domain: "PluginLauncher", code: 2, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for plugin state at line \(line)"])
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(CommandLine.arguments.contains("--offscreen") ? .prohibited : .accessory)
        // This regression drives the model; discard physical events from concurrent UI regressions.
        let eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .mouseMoved]) { _ in nil }
        defer { if let eventMonitor { NSEvent.removeMonitor(eventMonitor) } }
        Task { @MainActor in
            do {
                try await checkSystemActionSearch()
                if CommandLine.arguments.contains("--system-actions") { exit(0) }
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    NSApp.appearance = NSAppearance(named: appearance)
                    try await check(appearance)
                }
                print("Plugin launcher regression passed in light and dark appearances; no AI configured")
                exit(0)
            } catch {
                fputs("Plugin launcher regression failed: \(error)\n", stderr)
                exit(1)
            }
        }
        NSApp.run()
    }

    private final class PermissionDialogs: AppDialogPresenting {
        var response = NSApplication.ModalResponse.alertFirstButtonReturn
        var buttonCounts: [Int] = []
        func present(_ alert: NSAlert, for owner: NSWindow?) async -> NSApplication.ModalResponse {
            buttonCounts.append(alert.buttons.count)
            return response
        }
        func dismiss(_ alert: NSAlert) {}
    }

    static func checkBluetoothEnabling(_ app: AppModel) async throws {
        let previous = AppDialog.presenter
        let dialogs = PermissionDialogs()
        AppDialog.presenter = dialogs
        defer { AppDialog.presenter = previous }

        var enables = 0
        for id: SystemActionID in [.darkMode, .bluetoothHeadphones] {
            app.setSystemActionVisible(id, false) { enables += 1 }
            try require(!app.preferences.isSystemActionEnabled(id), "Disabling must hide the action")
            for _ in 0..<2 { app.setSystemActionVisible(id, true) { enables += 1 } }
            try require(app.preferences.isSystemActionEnabled(id), "Enabling must show the action")
        }
        try require(enables == 1, "Only an explicit Bluetooth off-to-on transition should request access")

        var requests = 0
        var settingsOpened = 0
        func check(_ state: PermissionState, grant: Bool = false) async -> Bool {
            await BluetoothActionAuthorization.ensureAccess(
                state: state,
                request: { requests += 1; return grant },
                openSettings: { settingsOpened += 1; return true }
            )
        }
        let authorized = await check(.authorized)
        let granted = await check(.notDetermined, grant: true)
        let refused = await check(.notDetermined)
        try require(authorized && granted && !refused && requests == 2 && dialogs.buttonCounts.isEmpty,
                    "A first decision belongs to the system, with no second dialog")
        let denied = await check(.denied)
        dialogs.response = .alertSecondButtonReturn
        let cancelled = await check(.denied)
        let restricted = await check(.restricted)
        try require(!denied && !cancelled && !restricted && requests == 2 && settingsOpened == 1
                    && dialogs.buttonCounts == [2, 2, 1], "Only confirmed recovery can open Bluetooth settings")
        print("Bluetooth visibility, authorization and recovery passed")
    }

    static func checkSystemActionSearch() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-action-search-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = #"{"id":"asky-system-actions","name":"System Actions","version":"1","apiVersion":3,"entry":"rules.json","tools":[]}"#
        let rules = #"{"actions":{"lock-screen":["锁屏","sp","lock","suoping"]},"discovery":["sys"]}"#
        try manifest.write(to: source.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
        try rules.write(to: source.appending(path: "rules.json"), atomically: true, encoding: .utf8)
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        try await app.tools.plugins.install(localDirectory: source.path)
        await app.tools.plugins.setEnabled(SystemPlugin.systemActions.id, true)
        try await until { app.systemPlugins.active(.systemActions) }
        try await checkBluetoothEnabling(app)
        let id = SystemActionID.lockScreen.rawValue
        app.preferences.systemActionAliases[id] = "myLock"
        for query in ["MYLOCK", "mylo", "锁定屏幕", "锁屏", "sp", "sys"] {
            model.inputText = query
            try require(model.results.contains { $0.target.kind == "system-action" && $0.target.identifier == id },
                        "Launcher dropped the only local match for \(query): \(model.results.map(\.title))")
        }
        model.inputText = "MYLOCK"
        try require(model.results.first?.target.identifier == id, "Custom alias must precede generic web searches")
        let reopened = try AppModel(root: root)
        let restored = LauncherModel(app: reopened, searchProviders: [])
        restored.inputText = "myLock"
        try require(restored.results.first?.target.identifier == id, "Action alias must survive restart")
        app.preferences.disabledSystemActions.insert(id)
        model.inputText = "myLock"
        try require(
            model.results.first?.source == .askAI && !model.results.contains(where: { $0.target.kind == "system-action" }),
            "Disabled action must allow AI fallback"
        )

        // Verify v1.0.0 26-action baseline automatically exposes all 50 built-in actions, inline volume, and confirmation overrides.
        let baselinePairs = SystemActionCatalog.v1BaselineIDs.sorted().map { "\"\($0)\":[]" }.joined(separator: ",")
        let baselineRules = "{\"actions\":{\(baselinePairs)},\"discovery\":[\"sys\"]}"
        try baselineRules.write(to: source.appending(path: "rules.json"), atomically: true, encoding: .utf8)
        let v2Manifest = #"{"id":"asky-system-actions","name":"System Actions","version":"1.0.1","apiVersion":3,"entry":"rules.json","tools":[]}"#
        try v2Manifest.write(to: source.appending(path: "asky-plugin.json"), atomically: true, encoding: .utf8)
        _ = try await app.tools.plugins.update(SystemPlugin.systemActions.id)
        try await until { app.systemPlugins.systemActions.count == SystemActionCatalog.all.count }

        model.inputText = "设置音量 45"
        try require(
            model.results.first?.target.identifier == SystemActionID.setVolume.rawValue
                && model.results.first?.subtitle.contains("45%") == true,
            "Inline volume argument must match set-volume with parsed percentage"
        )
        model.inputText = "设置音量"
        if let setVolRow = model.results.first(where: { $0.target.identifier == SystemActionID.setVolume.rawValue }) {
            model.executeSystemAction(setVolRow)
            try require(model.inputText == "设置音量 ", "Executing Set Volume without argument must prefill inline prompt")
        }

        let emptyTrash = SystemActionCatalog.action(for: .emptyTrash)
        let sleepAction = SystemActionCatalog.action(for: .sleep)
        try require(app.preferences.systemActionRequiresConfirmation(emptyTrash) == true, "Empty Trash confirms by default")
        app.preferences.systemActionConfirmationOverrides[SystemActionID.emptyTrash.rawValue] = false
        try require(app.preferences.systemActionRequiresConfirmation(emptyTrash) == false, "Confirmation override can disable confirmation")
        try require(app.preferences.systemActionRequiresConfirmation(sleepAction) == false, "Sleep skips confirmation by default")
        app.preferences.systemActionConfirmationOverrides[SystemActionID.sleep.rawValue] = true
        try require(app.preferences.systemActionRequiresConfirmation(sleepAction) == true, "Confirmation override can enable confirmation")
        print("System action alias, partial match, title, plugin keywords and disabled fallback passed")
    }

    static func check(_ appearance: NSAppearance.Name) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-plugin-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore(root: root)
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "examples/plugins/text-tools")
        let directory = root.appending(path: "plugins/text_tools")
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: directory)
        var manifest = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: directory.appending(path: "asky-plugin.json")))
        var object = manifest.objectValue!
        var tools = object["tools"]!.arrayValue!
        tools.append(["name": "write", "description": "Confirm action",
                      "effect": "write", "confirmation": "always", "inputSchema": ["type": "object", "properties": [:]]])
        var commands = object["commands"]!.arrayValue!
        commands.append(["name": "write", "title": "Confirm Action", "mode": "action", "tool": "write"])
        object["tools"] = .array(tools)
        object["commands"] = .array(commands)
        manifest = .object(object)
        let record: JSONValue = ["manifest": manifest, "repository": "https://github.com/example/text-tools", "commit": "fixture", "enabled": true, "configuration": [:]]
        let plugin = try JSONDecoder().decode(InstalledPlugin.self, from: record.canonicalData())
        store.setCodableSetting("plugins.installed", [plugin])
        // The fixture ships a native v2 worker. Delay only the stale-query case.
        let entry = directory.appending(path: "text-tools")
        try FileManager.default.moveItem(at: entry, to: directory.appending(path: "worker"))
        let wrapper = #"""
        #!/bin/sh
        IFS= read -r request
        case "$request" in *'"slow"'*) sleep 0.8 ;; esac
        printf '%s\n' "$request" | "$(dirname "$0")/worker"
        """#
        try wrapper.write(to: entry, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
        let app = try AppModel(root: root)
        let model = LauncherModel(app: app, searchProviders: [])
        var askedAI = false
        model.onAskAI = { _ in askedAI = true }
        model.prepareForPresentation()
        model.query = "Tools"
        try await until { model.results.contains { $0.target.kind == "plugin-command" } }
        model.selection = model.results.firstIndex { $0.target.identifier == "text_tools/text" }!
        model.submit(.executeSelection)
        try require(model.pluginScope?.id == "text_tools/text", "selection must enter plugin scope")
        model.inputText = "你好 world"
        try await until { !model.isSearching && model.results.count == 2 }
        try require(model.results[0].title == "%E4%BD%A0%E5%A5%BD%20world", "query must execute via worker without a model")
        try require(model.inputText == "你好 world" && model.hasScope, "plugin input must stay in its scope")
        let offscreen = CommandLine.arguments.contains("--offscreen")
        let controller = offscreen ? nil : LauncherController(model: model)
        defer { controller?.hide() }
        var blur: (() -> Void)?
        var copyCount = 0
        model.onHide = { copyCount += 1 }
        if let controller {
            controller.show()
            guard let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel else {
                throw NSError(domain: "PluginLauncher", code: 3)
            }
            blur = panel.onBlur
            panel.onBlur = {}
            var copiedText: String?
            model.onHide = {
                copiedText = NSPasteboard.general.string(forType: .string)
                copyCount += 1
            }
            try await until { !model.isSearching && model.results.count == 2 }
            try await Task.sleep(for: .milliseconds(400))
            let capture = Process()
            capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-l", String(panel.windowNumber), "build/plugin-launcher-\(appearance.rawValue).png"]
            try capture.run()
            capture.waitUntilExit()
            try require(capture.terminationStatus == 0, "native capture must succeed")
            model.selection = 0
            model.submit(.executeSelection)
            try await until { copiedText == "%E4%BD%A0%E5%A5%BD%20world" }
        } else {
            try require(NSApp.windows.allSatisfy { !$0.isVisible }, "Offscreen regression must stay hidden")
            try require(model.results[0].actions.contains(.copy("%E4%BD%A0%E5%A5%BD%20world")), "Copy payload must match")
        }
        model.inputText = "slow"
        try await Task.sleep(for: .milliseconds(220))
        model.inputText = "new"
        try await until { !model.isSearching && model.results.first?.title == "new" }
        try await Task.sleep(for: .milliseconds(900))
        try require(model.results.first?.title == "new", "stale query must not overwrite newer results")
        model.inputText = ""
        try require(model.backspaceOnEmptyInput() && model.pluginScope == nil, "empty backspace must exit scope")
        model.query = "text hello"
        try require(model.pluginScope?.id == "text_tools/text" && model.inputText == "hello", "keyword prefix must enter plugin scope")
        model.leaveCommand()
        model.query = "Generate UUID"
        try require(model.results.first?.target.identifier == "text_tools/uuid", "command titles must be searchable")
        model.submit(.executeSelection)
        try await until { !model.isSearching && model.results.first?.target.kind == "plugin-result" }
        try require(UUID(uuidString: model.results.first?.title ?? "") != nil, "action command must run immediately")
        model.leaveCommand()
        model.query = "Confirm Action"
        if offscreen {
            // ConfirmationCenter activates the process when presenting this dialog.
            try require(model.results.first?.target.identifier == "text_tools/write", "Write command must be searchable")
        } else {
            model.submit(.executeSelection)
            try await until { !app.confirmations.queue.isEmpty }
            try require(model.isConfirmingPluginCommand, "launcher must retain pending confirmation state")
            blur?()
            try require(controller?.isVisible != false && model.pluginScope?.id == "text_tools/write", "confirmation focus change must not hide or cancel launcher")
            app.confirmations.rejectAll()
            try await until { !model.isSearching }
            try require(model.status != nil, "rejected write must report a result")
        }
        model.leaveCommand()
        model.query = "Generate UUID"
        model.submit(.executeSelection)
        try await until { !model.isSearching && model.results.first?.target.kind == "plugin-result" }
        await app.tools.plugins.setEnabled("text_tools", false)
        let before = copyCount
        model.submit(.executeSelection)
        try await Task.sleep(for: .milliseconds(100))
        try require(copyCount == before, "disabled plugin results must not act")
        model.reset()
        try require(model.results.isEmpty && model.pluginScope == nil, "reset must clear plugin state")
        model.prepareForPresentation()
        model.query = "Tools"
        model.rebuildProviders()
        try await until { model.pluginCommands.isEmpty && !model.isSearching }
        try require(!model.results.contains { $0.target.kind == "plugin-command" }, "disabled commands must disappear after refresh")
        try require(!askedAI, "functional plugin must never invoke AI")
    }
}
