import DirectActions
import Router
import SwiftUI
import Theme
import ToolService

struct TerminalExtensionSettingsView: View {
    @Bindable var app: AppModel
    @FocusState private var focus: String?
    @State private var terminals: [LauncherTerminalApplication] = []
    @State private var workingDirectoryDraft = ""
    @State private var workingDirectorySaveTask: Task<Void, Never>?

    var body: some View {
        SettingsPageScaffold(tab: .terminal) {
            SettingsForm {
                SettingsSection(NSLocalizedString("终端指令", comment: "")) {
                    let shortcut = CommandShortcut(app: app, panel: .terminal)
                    SettingsCommandRow(title: L10n.text("终端指令")) {
                        CommandIcon(terminalIcon: ToolService.launcherTerminalIcon(selectedTerminal))
                            .settingsListIcon()
                        Text(NSLocalizedString("触发指令", comment: "")).settingsRowTitle()
                    } controls: {
                        SettingsAliasField(
                            placeholder: LauncherInputState.defaultTerminalKeyword, accessibilityLabel: L10n.text("触发指令"),
                            identifier: "terminal-keyword", initialValue: app.settings.terminalCommandKeyword,
                            width: SettingsMetrics.aliasInputWidth,
                            focus: $focus, focusValue: "terminal"
                        ) { raw in
                            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let problem = app.commandCoordinator.terminalKeywordProblem(value) {
                                return .failure(.invalid(problem))
                            }
                            app.settings.terminalKeyword = value
                            return .success(value)
                        }
                        shortcut.recorder(app)
                    }
                    .settingsHighlightTarget("terminal-keyword", router: app.settingsRouter)
                }
                SettingsSection(NSLocalizedString("终端", comment: "")) {
                    LabeledContent(NSLocalizedString("执行命令的终端", comment: "")) {
                        SettingsChoice(selection: Binding(
                            get: { app.settings.terminalApplicationID ?? LauncherTerminalApplication.system.rawValue },
                            set: { app.settings.terminalApplicationID = $0 }),
                            options: terminalChoices.map { terminal in
                                (terminal.rawValue, terminal.name + (terminals.contains(terminal) ? "" : NSLocalizedString("（未安装）", comment: "")))
                            },
                            images: Dictionary(uniqueKeysWithValues: terminalChoices.compactMap { terminal in
                                ToolService.launcherTerminalIcon(terminal).map { (terminal.rawValue, $0) }
                            }))
                    }
                    .settingsHighlightTarget("terminal-settings", router: app.settingsRouter)
                    LabeledContent(L10n.text("工作目录")) {
                        PathInput(title: L10n.text("工作目录"), text: $workingDirectoryDraft,
                                  mode: .workingDirectory, focus: $focus, index: "workingDirectory")
                            .frame(width: SettingsMetrics.standardInputWidth)
                            .onSubmit { commitWorkingDirectory() }
                    }
                    .settingsHighlightTarget("terminal-directory", router: app.settingsRouter)
                }
            }
        }
        .onAppear {
            terminals = ToolService.installedLauncherTerminals()
            workingDirectoryDraft = app.settings.terminalWorkingDirectory
        }
        .onDisappear { commitWorkingDirectory() }
        .onChange(of: workingDirectoryDraft) { _, newValue in
            guard newValue != app.settings.terminalWorkingDirectory else {
                workingDirectorySaveTask?.cancel()
                workingDirectorySaveTask = nil
                return
            }
            workingDirectorySaveTask?.cancel()
            workingDirectorySaveTask = Task {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                commitWorkingDirectory()
            }
        }
        .onChange(of: focus) { oldFocus, newFocus in
            if oldFocus == "workingDirectory", newFocus != "workingDirectory" {
                commitWorkingDirectory()
            }
        }
        .onChange(of: app.settings.terminalWorkingDirectory) { _, externalValue in
            if focus != "workingDirectory", workingDirectoryDraft != externalValue {
                workingDirectoryDraft = externalValue
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            terminals = ToolService.installedLauncherTerminals()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            terminals = ToolService.installedLauncherTerminals()
        }
    }

    private func commitWorkingDirectory() {
        workingDirectorySaveTask?.cancel()
        workingDirectorySaveTask = nil
        if app.settings.terminalWorkingDirectory != workingDirectoryDraft {
            app.settings.terminalWorkingDirectory = workingDirectoryDraft
        }
    }

    private var selectedTerminal: LauncherTerminalApplication {
        app.settings.terminalApplicationID.flatMap(LauncherTerminalApplication.init(rawValue:)) ?? .system
    }

    private var terminalChoices: [LauncherTerminalApplication] {
        terminals.contains(selectedTerminal) ? terminals : terminals + [selectedTerminal]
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
