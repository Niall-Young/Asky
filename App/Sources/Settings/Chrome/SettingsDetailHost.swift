import SwiftUI
import Theme

/// Only a hidden root may be partially built. Navigation always selects the full page.
enum SettingsPreparation {
    case firstRows, commands, complete, visible
}

extension EnvironmentValues {
    @Entry var settingsPreparation: SettingsPreparation = .visible
}

/// Unified Settings detail router: every top-level tab consistently owns its own `SettingsPageScaffold`
/// (or `SettingsSubpageStack` of scaffolds), eliminating the previous double-switch special cases.
struct SettingsView: View {
    @Bindable var app: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(SettingsSubpageChrome.self) private var chrome: SettingsSubpageChrome?

    @State private var prepared: [SettingsTab: SettingsPreparation] = [:]

    var body: some View {
        let selected = app.settingsRouter.selectedTab
        ZStack {
            if selected != .windows && selected != .permissions {
                page(selected)
            }
            // Mount each expensive root once during idle time. A direct jump never
            // waits for preparation. Release it on departure just like any other tab.
            ForEach([SettingsTab.windows, .permissions], id: \.self) { tab in
                if let stage = selected == tab ? .visible : prepared[tab] {
                    page(tab)
                        .environment(\.settingsPreparation, stage)
                        .opacity(selected == tab ? 1 : 0)
                        .allowsHitTesting(selected == tab)
                        .accessibilityHidden(selected != tab)
                        .disabled(selected != tab)
                }
            }
        }
        .task(priority: .utility) {
            guard chrome != nil else { return }
            // Separate the initial rows, native shortcut editors and lower controls
            // across run-loop turns. Stop preparing a root as soon as it is selected.
            for (tab, stages) in [(SettingsTab.windows, [SettingsPreparation.firstRows, .commands, .complete]),
                                  (.permissions, [.firstRows, .complete])] {
                for stage in stages {
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                    guard app.settingsRouter.selectedTab != tab,
                          stage == .firstRows || prepared[tab] != nil else { break }
                    prepared[tab] = stage
                }
            }
        }
        .onChange(of: selected) { _, tab in prepared[tab] = nil }
    }

    private func page(_ tab: SettingsTab) -> some View {
        Group {
            switch tab {
            case .general, .scriptCommands:
                GeneralSettingsView(app: app)
            case .search, .calculator, .clipboard, .terminal, .extensions, .shortcuts,
                 .windows, .snippets, .notepad, .calendar, .contacts, .chrome, .colorPicker, .screenshot, .systemActions, .systemSettings, .apps, .builtIn, .quicklinks, .shortcutAliases:
                SettingsFeatureStack(app: app, tab: tab)
                    .id(tab)
            case .commands:
                // Retain the raw ID for existing backups, hotkeys and asky://settings/commands.
                SettingsFeatureStack(app: app, tab: .shortcuts)
                    .task(id: app.settingsRouter.pendingCommandEditToken) {
                        let router = app.settingsRouter
                        guard router.selectedTab == .commands else { return }
                        let edit = router.pendingCommandEditID
                        let id = edit ?? router.highlightTargetID.flatMap {
                            $0.hasPrefix("command-") ? String($0.dropFirst("command-".count)) : nil
                        }
                        router.navigate(to: id.flatMap(CommandsAndAliasesExtensionDescriptor.destination)
                            ?? .tab(.shortcuts))
                        if let edit, router.selectedTab != .shortcuts {
                            router.pendingCommandEditID = edit
                            router.pendingCommandEditToken = UUID()
                        }
                    }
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
            case .dataAndMCP:
                DataSourcesSettingsView(app: app)
            case .mcp:
                DataAndMCPSettingsView(app: app)
                    .id(tab)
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
        // Drill-down pages inherit the article of their own stack, even during a tab transition.
        .environment(\.settingsDocumentation, tab.documentation)
        .toggleStyle(.settingsSwitch)
        .tint(SolidWindowPalette.actionFill(scheme))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .settingsTooltipOverlay()
        .environment(app.settingsToast)
    }
}
