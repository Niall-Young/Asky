import DirectActions
import Router
import SwiftUI
import ToolService

struct TerminalExtensionSettingsView: View {
    @Bindable var app: AppModel
    @State private var terminals: [LauncherTerminalApplication] = []
    @State private var icons: [String: NSImage] = [:]

    var body: some View {
        let shortcut = CommandShortcut(app: app, panel: .terminal)
        LauncherCatalogPage(tab: .terminal, router: app.settingsRouter, chords: [shortcut.label]) {
            DSFormCardBlock {
                FeatureSwitchRow(title: L10n.text("启用终端"), isOn: $app.preferences.terminalEnabled)
                    .settingsHighlightTarget("terminal-enabled", router: app.settingsRouter)
            }
            DSCommandTableBlock.Module(title: L10n.text("终端指令")) {
                TerminalCommandRow(app: app, icon: icons[selectedTerminal.rawValue])
            }
            .disabled(!app.preferences.terminalEnabled)
            DSFormCardBlock(heading: L10n.text("终端")) {
                DSCell(title: L10n.text("执行命令的终端")) {
                    FeatureChoice(selection: Binding(
                        get: { app.settings.terminalApplicationID ?? LauncherTerminalApplication.system.rawValue },
                        set: { app.settings.terminalApplicationID = $0 }),
                        options: terminalChoices.map { terminal in
                            let suffix = terminals.contains(terminal) ? "" : L10n.text("（未安装）")
                            return (terminal.rawValue, terminal.name + suffix)
                        }, images: icons)
                }
                .settingsHighlightTarget("terminal-settings", router: app.settingsRouter)
                DSCell(title: L10n.text("工作目录")) {
                    FeatureDirectoryField(title: L10n.text("工作目录"), value: app.settings.terminalWorkingDirectory,
                                          mode: .workingDirectory) { app.settings.terminalWorkingDirectory = $0 }
                }
                .settingsHighlightTarget("terminal-directory", router: app.settingsRouter)
            }
        }
        .onAppear(perform: refreshTerminals)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshTerminals()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshTerminals()
        }
    }

    private func refreshTerminals() {
        terminals = ToolService.installedLauncherTerminals()
        icons = Dictionary(uniqueKeysWithValues: terminals.compactMap { terminal in
            ToolService.launcherTerminalIcon(terminal).map { (terminal.rawValue, $0) }
        })
    }

    private var selectedTerminal: LauncherTerminalApplication {
        app.settings.terminalApplicationID.flatMap(LauncherTerminalApplication.init(rawValue:)) ?? .system
    }

    private var terminalChoices: [LauncherTerminalApplication] {
        terminals.contains(selectedTerminal) ? terminals : terminals + [selectedTerminal]
    }
}

struct TerminalCommandRow: View {
    let app: AppModel
    var icon: NSImage?

    var body: some View {
        LauncherCatalogRow(app: app, title: L10n.text("触发指令"),
            icon: .settingsPage(SettingsTab.terminal.rawValue),
            aliasLabel: LauncherInputState.defaultTerminalKeyword,
            aliasID: "terminal-keyword", alias: app.settings.terminalCommandKeyword,
            save: { raw in
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if let problem = app.commandCoordinator.terminalKeywordProblem(value) {
                    return .failure(.invalid(problem))
                }
                app.settings.terminalKeyword = value
                return .success(app.settings.terminalCommandKeyword)
            }, shortcut: .command(CommandShortcut(app: app, panel: .terminal)),
            visibility: Binding(get: { !app.preferences.disabledSearchCommands.contains("terminal") }, set: { on in
                if on { app.preferences.disabledSearchCommands.remove("terminal") }
                else { app.preferences.disabledSearchCommands.insert("terminal") }
            }), checkID: "search-command-enabled-terminal", editable: app.isSearchCommandEnabled("terminal")) {
                if let icon { CommandIcon(terminalIcon: icon) }
                else { SettingsSidebarIcon(tab: .terminal, size: DSSizing.cellIconSize) }
            }
            .settingsHighlightTarget("terminal-keyword", router: app.settingsRouter)
    }
}

struct TerminalExtensionDescriptor: SettingsExtensionDescriptor {
    let id = SettingsExtensionID.terminal
    let titleKey = "终端"
    let subtitleKey = "终端触发指令、执行终端与默认工作目录"
    let iconAsset = "Settings-terminal"

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        [
            SettingsSearchItem(
                id: "terminal-enabled", title: L10n.text("启用终端"),
                breadcrumb: moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb), iconAsset: iconAsset,
                keywords: ["terminal"], destination: .extensionModule(.terminal, highlightID: "terminal-enabled")
            ),
            SettingsSearchItem(
                id: "terminal-settings",
                title: L10n.text("执行命令的终端"),
                breadcrumb: moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb),
                iconAsset: iconAsset,
                keywords: ["终端", "terminal", "shell", "cli", "命令行"],
                destination: .extensionModule(.terminal, highlightID: "terminal-settings")
            ),
            SettingsSearchItem(
                id: "terminal-keyword", title: L10n.text("触发指令"),
                breadcrumb: moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb), iconAsset: iconAsset,
                keywords: [app.settings.terminalCommandKeyword, app.preferences.terminalHotKey?.label ?? "", "快捷键"],
                destination: .extensionModule(.terminal, highlightID: "terminal-keyword")
            ),
            SettingsSearchItem(
                id: "terminal-directory", title: L10n.text("工作目录"),
                breadcrumb: moduleBreadcrumb(hubBreadcrumb: hubBreadcrumb), iconAsset: iconAsset,
                keywords: ["working directory", "cwd"],
                destination: .extensionModule(.terminal, highlightID: "terminal-directory")
            ),
        ]
    }

}
