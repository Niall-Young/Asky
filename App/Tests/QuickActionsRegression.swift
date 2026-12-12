import AppKit
import Contracts
import SwiftUI

@main @MainActor
enum QuickActionsRegression {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        precondition(legacy.quickActions.actions.compactMap(\.preset) == QuickAction.Preset.allCases)
        precondition(legacy.quickActions.actions.allSatisfy { $0.shortcut == nil })
        precondition(legacy.quickActions.actions.filter(\.replacesSelection).map(\.preset) == [.grammar])
        var summary = legacy.quickActions.actions.last!
        summary.replace = true
        precondition(!summary.replacesSelection)
        precondition(!QuickAction(name: "x", prompt: "  ").isValid)

        let app = try AppModel(root: root)
        let item = QuickAction(name: "邮件润色", prompt: "Preserve names.\nUse a friendly tone.", alias: "testmail",
                               shortcut: .init(code: 9, modifiers: 4352, label: "⌃⌘ V"), profileID: "override")
        app.preferences.quickActions.profileID = "shared"
        app.preferences.quickActions.actions.append(item)
        let reopened = try AppModel(root: root)
        let settings = reopened.preferences.quickActions
        precondition(settings.active(item.id) == item)
        precondition(settings.modelID(for: item) == "override")
        precondition(settings.modelID(for: summary) == "shared")
        precondition(reopened.commandCoordinator.quickActionAliasProblem("TESTMAIL", excluding: item.id) == nil)
        precondition(reopened.commandCoordinator.quickActionAliasProblem("TESTMAIL", excluding: summary.id) != nil)
        precondition(reopened.commandCoordinator.quicklinkKeywordProblem("testmail", excludingQuicklinkID: UUID()) != nil)
        precondition(reopened.shortcutCoordinator.conflictMessage(for: .global(.agent), code: 9, modifiers: 4352) != nil)
        precondition(SettingsSidebarGroup.intelligence.tabs.contains(.quickActions))
        reopened.settingsRouter.navigate(legacyTabID: "quickActions")
        precondition(reopened.settingsRouter.selectedTab == .quickActions)
        precondition(SettingsSearchIndex.search(item.name, app: reopened).contains { $0.destination == .tab(.quickActions) })
        let data = try ConfigurationBackupService.exportData(from: reopened, sections: [.agent])
        let backup = try ConfigurationBackupCodec.decodeAndValidate(data)
        precondition(backup.preferences.quickActions == settings)
        let launcher = LauncherModel(app: reopened, searchProviders: [], chromeBookmarkAccessAllowed: false)
        launcher.query = "TESTMAIL"
        precondition(launcher.results.first?.target.identifier == item.id)
        launcher.query = "youjianrunse"
        precondition(launcher.results.contains { $0.target.identifier == item.id })
        reopened.preferences.quickActions.actions.removeLast()
        launcher.query = item.name
        precondition(!launcher.results.contains { $0.target.identifier == item.id })
        reopened.preferences.quickActions.enabled = false
        launcher.query = "快速操作"
        precondition(!launcher.results.contains { $0.target.kind == "quick-action" })
        print("Quick Actions regression passed")
    }
}
