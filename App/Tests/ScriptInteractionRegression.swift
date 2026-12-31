import AppKit
import Contracts
import LocalStore
import Router
import SwiftUI
import ToolService

extension ScriptCommandsRegression {
    static func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var found = [T]()
        if let match = view as? T { found.append(match) }
        for child in view.subviews { found += descendants(type, in: child) }
        return found
    }

    static func element(_ id: String, in root: NSView) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func find(_ node: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
            func read(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            if read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String == id,
               node.responds(to: #selector(NSAccessibilityProtocol.accessibilityPerformPress)) { return node }
            let children = read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? []
            for child in children { if let result = find(child) { return result } }
            if let view = node as? NSView {
                for child in view.subviews { if let result = find(child) { return result } }
            }
            return nil
        }
        return find(root)
    }

    static func waitFor<T>(_ name: String, _ lookup: () -> T?) async throws -> T {
        for _ in 0..<100 {
            precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
            if let result = lookup() { return result }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw NSError(domain: "ScriptCommands", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(name)"])
    }

    static func click(_ id: String, in root: NSView) async throws {
        let control = try await waitFor(id) { element(id, in: root) }
        _ = control.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
        try await Task.sleep(for: .milliseconds(90))
    }

    static func type(_ value: String, into field: NSTextField) throws -> NSTextView {
        guard field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() as? NSTextView else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        return editor
    }

    static func retirementChecks(_ app: AppModel) async throws {
        let folder = app.store.root.appending(path: "Scripts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "archive.sh")
        let data = Data("#!/bin/sh\n# @raycast.title ArchivedFixture\nexit 1\n".utf8)
        try data.write(to: file)
        let script = try ScriptCommand.importing(file)
        let id = script.id.uuidString
        try app.scriptStore.upsert(script)
        app.reloadScriptCommands()
        let saved = try app.scriptStore.all()
        let run = ScriptRunRecord(command: script, argument: nil, exitCode: 0, errorMessage: nil,
                                  durationMs: 1, startedAt: Date(), output: "private")
        try await app.store.scriptRunHistory.append(run)
        let page = SettingsTab.scriptCommands
        let key = LauncherActionShortcut(code: 8, modifiers: 6656, label: "⌃⌥⇧ C")
        let commands = ["script-search", "script-create", "script-history"]
        app.preferences.scriptAliases[id] = "archivedalias"
        app.preferences.scriptHotKeys[id] = key
        app.preferences.settingsPageAliases[page.rawValue] = "archivedpage"
        app.preferences.settingsPageHotKeys[page.rawValue] = key
        app.preferences.searchCommandHotKeys = Dictionary(uniqueKeysWithValues: commands.map { ($0, key) })
        app.preferences.commandKeywords["script-create"] = "archivedcreate"
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false, clipboardTextProvider: { "" })
        model.isPresented = true
        model.onHide = { preconditionFailure("Stale scripts must not dismiss the Launcher") }
        precondition(!SettingsTab.allCases.contains(page) && !SettingsPageCommands.allTabs.contains(page))
        precondition(SettingsSearchIndex.buildItems(app: app).allSatisfy {
            if case .tab(.scriptCommands, _) = $0.destination { return false }
            return !$0.id.hasPrefix("script-") && !$0.id.hasPrefix("cmd-search-script-")
        })
        for query in ["scr", "scrc", "scrh", script.title, "archivedalias", "archivedpage", "archivedcreate", "快捷脚本", "Script Commands"] {
            model.inputText = query
            precondition(!model.results.contains { ["script", "script-run"].contains($0.target.kind) ||
                commands.contains($0.target.identifier) || $0.target.identifier == page.rawValue })
            model.inputText = query + " "
            precondition(model.filter == .all && model.activeForm == nil)
        }
        for command in commands {
            precondition(!app.isSearchCommandEnabled(command) && LauncherFilter(commandID: command) == nil)
            precondition(!AppModel.searchCommands.contains { $0.0 == command })
            precondition(!ShortcutsSettingsView.panels.contains { $0.id == command })
            precondition(app.searchCommandDestination(command) == .tab(.general))
        }
        for (kind, identifier) in [("script", id), ("script-run", run.id.uuidString), ("search-command", "script-create"),
                                   (SettingsPageCommands.resultKind, page.rawValue)] {
            let row = SearchResult(source: .keyword, target: TargetRef(kind: kind, identifier: identifier),
                                   title: "Old", actions: [.open])
            precondition(!model.isPermitted(row) && model.commandLinkURL(for: row) == nil)
            model.execute(row, action: .open)
        }
        let active = app.shortcutCoordinator.activePreferences
        precondition(!HotKeyManager.bindings(in: active).values.contains(key))
        precondition(!PanelCommand.bindings(in: app.preferences).contains { commands.contains($0.id) || $0.id == id })
        precondition(ShortcutCoordinator.conflictingTitle(in: app.preferences, for: .menuSearch,
                                                          code: key.code, modifiers: key.modifiers) == nil)
        let router = app.settingsRouter
        router.selectTab(.apps)
        router.navigate(legacyTabID: page.rawValue)
        precondition(router.selectedTab == .general && router.isSidebarTabSelected(.general))
        router.navigate(to: .tab(page, highlightID: "script-import"))
        precondition(router.selectedTab == .general && router.highlightTargetID == nil)
        precondition(AskyURLRoute.parse("asky://settings/scriptCommands") == .success(.settings(tab: .general)))
        app.preferences.disabledRecords.insert(.script(script.id))
        let backup = ConfigurationBackupService.makeBackup(from: app)
        let encoded = try ConfigurationBackupCodec.encode(backup, sections: [.scriptCommands, .commands])
        let decoded = try ConfigurationBackupCodec.decodeAndValidate(encoded)
        precondition(decoded.scriptCommands?.first?.script == script.script)
        precondition(decoded.preferences.scriptAliases[id] == "archivedalias" && decoded.preferences.scriptHotKeys[id] == key)
        precondition(decoded.preferences.settingsPageHotKeys[page.rawValue] == key)
        precondition(decoded.preferences.searchCommandHotKeys == app.preferences.searchCommandHotKeys)
        precondition(decoded.preferences.disabledRecords.contains(.script(script.id)))
        let reopened = try LocalStore(root: app.store.root)
        let persisted = reopened.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)
        precondition(persisted?.scriptAliases[id] == "archivedalias" && persisted?.scriptHotKeys[id] == key)
        precondition(persisted?.settingsPageAliases[page.rawValue] == "archivedpage")
        precondition(persisted?.commandKeywords["script-create"] == "archivedcreate")
        precondition(persisted?.searchCommandHotKeys == app.preferences.searchCommandHotKeys)
        let scripts = try ScriptCommandStore(reopened).all()
        let history = try await reopened.scriptRunHistory.records()
        let bytes = try Data(contentsOf: file)
        precondition(scripts == saved && history.map(\.id) == [run.id] && bytes == data)
    }
}
