import DirectActions
import Router
import SwiftUI
import Theme
import ToolService

struct TerminalExtensionSettingsView: View {
    @Bindable var app: AppModel
    @State private var terminals: [LauncherTerminalApplication] = []

    var body: some View {
        SettingsPageScaffold {
            SettingsPageHeader(title: SettingsExtensionID.terminal.title)
        } content: {
            SettingsForm {
                Section(NSLocalizedString("终端指令", comment: "")) {
                    let shortcut = CommandShortcut(app: app, panel: .terminal)
                    SettingsCommandRow(title: L10n.text("终端指令"), actions: [
                        .action(L10n.text("恢复默认指令"), icon: "arrow.counterclockwise") {
                            let changed = app.settings.terminalKeyword != nil
                            app.settings.terminalKeyword = nil
                            if changed { app.settingsToast.showSuccess(L10n.text("已恢复默认")) }
                        },
                        shortcut.menuItem
                    ]) {
                        CommandIcon(terminalIcon: ToolService.launcherTerminalIcon(selectedTerminal))
                            .accessibilityHidden(true)
                        Text(NSLocalizedString("触发指令", comment: ""))
                    } controls: {
                        SettingsInputField(NSLocalizedString("触发指令", comment: ""), text: keyword,
                                           prompt: Text(LauncherInputState.defaultTerminalKeyword))
                            .font(.system(size: 13.5, design: .monospaced))
                            .frame(width: SettingsMetrics.keywordInputWidth)
                        shortcut.recorder(app)
                    }
                    .compactCommandRow()
                    shortcut.errorMessage
                    if let keywordProblem {
                        Text(keywordProblem)
                            .font(.system(size: SettingsMetrics.errorTextSize))
                            .foregroundStyle(ThemeColor.kTextNegative)
                    }
                }
                Section(NSLocalizedString("终端", comment: "")) {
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
                    SettingsTextField(NSLocalizedString("工作目录", comment: ""), text: $app.settings.terminalWorkingDirectory)
                }
            }
        }
        .onAppear { terminals = ToolService.installedLauncherTerminals() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            terminals = ToolService.installedLauncherTerminals()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            terminals = ToolService.installedLauncherTerminals()
        }
    }

    private var keyword: Binding<String> {
        Binding(get: { app.settings.terminalKeyword ?? LauncherInputState.defaultTerminalKeyword },
                set: { app.settings.terminalKeyword = $0.trimmingCharacters(in: .whitespaces) })
    }

    private var keywordProblem: String? {
        let value = app.settings.terminalKeyword ?? LauncherInputState.defaultTerminalKeyword
        return app.commandCoordinator.terminalKeywordProblem(value)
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
                keywords: ["终端", "工作目录", "触发指令", "terminal", "shell", app.settings.terminalCommandKeyword, app.preferences.terminalHotKey?.label ?? "", "快捷键"],
                destination: .extensionModule(.terminal)
            ),
        ]
    }

}
