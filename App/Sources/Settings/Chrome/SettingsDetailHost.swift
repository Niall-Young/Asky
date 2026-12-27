import SwiftUI
import Theme

/// Unified Settings detail router: every top-level tab consistently owns its own `SettingsPageScaffold`
/// (or `SettingsSubpageStack` of scaffolds), eliminating the previous double-switch special cases.
struct SettingsView: View {
    @Bindable var app: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(SettingsSubpageChrome.self) private var chrome: SettingsSubpageChrome?

    var body: some View {
        Group {
            switch app.settingsRouter.selectedTab {
            case .general:
                GeneralSettingsView(app: app)
            case .search, .calculator, .clipboard, .terminal, .extensions, .shortcuts,
                 .windows, .snippets, .notepad, .calendar, .contacts, .chrome, .colorPicker, .screenshot, .systemActions, .systemSettings, .commands, .apps, .builtIn, .quicklinks, .scriptCommands, .shortcutAliases:
                SettingsFeatureStack(app: app, tab: app.settingsRouter.selectedTab)
                    .id(app.settingsRouter.selectedTab)
            case .quickActions:
                QuickActionsSettingsView(app: app)
            case .settingsPages:
                SettingsPageCommandsView(app: app)
            case .model:
                ModelSettingsView(app: app)
            case .voiceInput:
                VoiceInputSettingsView(app: app)
            case .agent:
                AgentSettingsView(app: app)
            case .aiCapabilities:
                AICapabilitiesSettingsView(app: app)
            case .dataAndMCP, .mcp:
                DataAndMCPSettingsView(app: app)
                    .id(app.settingsRouter.selectedTab)
            case .usage:
                UsageSettingsView(store: app.store)
            case .backup:
                BackupSettingsView(app: app)
            case .permissions:
                PermissionSettingsView(app: app)
            case .iCloudSync:
                iCloudSyncSettingsPage(app: app)
            case .about:
                AboutSettingsView(app: app)
            }
        }
        .toggleStyle(.settingsSwitch)
        .tint(SolidWindowPalette.actionFill(scheme))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .settingsTooltipOverlay()
        .overlay(alignment: .topTrailing) {
            if let chrome, chrome.onClose != nil {
                SettingsWindowCloseButton {
                    chrome.closeWindow()
                }
                .padding(.top, 10)
                .padding(.trailing, 12)
            }
        }
        .environment(app.settingsToast)
    }
}
