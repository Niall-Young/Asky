import Foundation
import ToolService
import Observation

/// Single source of truth for Settings navigation: active sidebar tab, subpage stacks,
/// deep links, global search query, and row scroll/highlight targeting.
@MainActor @Observable
final class SettingsRouter {
    // Each sidebar button observes just its own selection. Observing selectedTab
    // in the ForEach invalidates all sidebar labels, icons and geometry readers.
    @MainActor @Observable
    fileprivate final class TabSelection {
        var selected: Bool
        init(_ selected: Bool) { self.selected = selected }
    }

    @ObservationIgnored private let sidebarSelection = Dictionary(
        uniqueKeysWithValues: SettingsTab.allCases.map { ($0, TabSelection($0 == .general)) }
    )

    func isSidebarTabSelected(_ tab: SettingsTab) -> Bool {
        sidebarSelection[tab]?.selected == true && selectedPlugin == nil
    }

    var selectedTab: SettingsTab = .general {
        didSet {
            guard selectedTab != oldValue else { return }
            #if DEBUG
            if oldValue == .shortcuts { shortcutBannerPreview = .off }
            #endif
            sidebarSelection[oldValue]?.selected = false
            sidebarSelection[selectedTab]?.selected = true
        }
    }
    private(set) var selectedPlugin: (id: String, title: String)?
    var extensionPath: [SettingsExtensionRoute] = []
    var dataAndMCPSection: DataAndMCPSection { selectedTab == .mcp ? .mcp : .sources }
    var dataAndMCPPath: [DataAndMCPRoute] = []
    var commandsTab: CommandsAndAliasesTab {
        selectedTab.commandsTab
    }

    var pendingAgentRoute: AgentSettingsDeepLink?
    var pendingCommandEditID: String?
    var pendingCommandEditToken = UUID()
    var pendingQuicklinkEditID: UUID?
    var pendingQuicklinkEditToken = UUID()
    var pendingAppAliasTarget: String?
    var pendingAppAliasToken = UUID()
    var pendingAppHotKeyTarget: String?
    var pendingAppHotKeyToken = UUID()

    var searchQuery = ""
    var focusSearchNonce: UInt64 = 0

    #if DEBUG
    // Keep a simulated success hidden until leaving this page or editing a recommended binding.
    enum ShortcutBannerPreview { case off, active, completed }
    var shortcutBannerPreview: ShortcutBannerPreview = .off

    @ObservationIgnored var didMountHighlight: ((String, UInt64) -> Void)?
    #endif
    var highlightTargetID: String?
    var highlightNonce: UInt64 = 0
    @ObservationIgnored private var highlightClearTask: Task<Void, Never>?

    var onNavigationChange: (() -> Void)?

    func selectTab(_ tab: SettingsTab) {
        navigate(to: .tab(tab))
    }

    private func openFeature(_ routes: [SettingsExtensionRoute], highlightID: String?) {
        // Old search results may still carry the former nested room destination.
        if routes.contains(.windowRooms) {
            selectedTab = .windows
            triggerHighlight(highlightID ?? "windows-rooms")
            return
        }
        guard case .module(let module) = routes.first else {
            selectedTab = .extensions
            return
        }
        selectedTab = module.sidebarTab
        extensionPath = Array(routes.dropFirst())
        triggerHighlight(highlightID)
    }

    func clearSubpageStacks() {
        extensionPath.removeAll()
        dataAndMCPPath.removeAll()
    }

    private func resetNavigation() {
        clearSubpageStacks()
        selectedPlugin = nil
        pendingAgentRoute = nil
        pendingCommandEditID = nil
        pendingQuicklinkEditID = nil
        pendingAppAliasTarget = nil
        pendingAppHotKeyTarget = nil
        triggerHighlight(nil)
    }

    func navigate(to destination: SettingsDestination) {
        resetNavigation()
        switch destination {
        case .applicationHotKey(let path):
            selectedTab = .apps
            pendingAppHotKeyTarget = path
            pendingAppHotKeyToken = UUID()

        case .pluginSettings(let id, let title, let highlightID):
            selectedTab = .extensions
            selectedPlugin = (id, title)
            triggerHighlight(highlightID)

        case .tab(let tab, let highlightID):
            if tab == .scriptCommands {
                selectedTab = .general
                break
            }
            if tab == .builtIn {
                openFeature([.module(.chrome), .builtInWebSearch], highlightID: highlightID)
                break
            }
            selectedTab = tab
            triggerHighlight(highlightID)

        case .extensionModule(let module, let highlightID):
            openFeature([.module(module)], highlightID: highlightID)

        case .extensionPath(let routes, let highlightID):
            openFeature(routes, highlightID: highlightID)

        case .commands(let tab, let editCommandID, let editQuicklinkID, let highlightID):
            selectedTab = tab.sidebarTab
            if tab == .builtIn { extensionPath = [.builtInWebSearch] }
            triggerHighlight(highlightID)
            if let editCommandID {
                pendingCommandEditID = editCommandID
                pendingCommandEditToken = UUID()
                triggerHighlight("command-\(editCommandID)")
            }
            if let editQuicklinkID {
                pendingQuicklinkEditID = editQuicklinkID
                pendingQuicklinkEditToken = UUID()
                triggerHighlight("quicklink-\(editQuicklinkID.uuidString)")
            }

        case .dataAndMCP(let section, let route, let highlightID):
            selectedTab = section == .mcp ? .mcp : .dataAndMCP
            dataAndMCPPath = route.map { [$0] } ?? []
            triggerHighlight(highlightID)

        case .agent(let deepLink):
            selectedTab = .agent
            pendingAgentRoute = deepLink
        }
        onNavigationChange?()
    }

    func navigate(legacyTabID: String) {
        if let tab = SettingsTab(rawValue: legacyTabID) {
            navigate(to: .tab(tab))
            return
        }
        let page = SettingsPage.resolve(legacyTabID)
        navigate(to: page.destination)
    }

    /// Maps the live router state back to a legacy tab identifier for compatibility APIs & tests.
    var activeLegacyTabID: String {
        switch selectedTab {
        case .general:
            return SettingsPage.general.rawValue
        case .commands, .quicklinks, .apps, .builtIn, .shortcutAliases:
            return SettingsExtensionID.commands.descriptor.legacyTabID(router: self)
        case .search, .clipboard, .screenshot, .terminal, .windows, .snippets, .notepad, .calendar, .contacts, .chrome, .colorPicker, .systemActions, .systemSettings, .calculator, .backup, .mcp, .quickActions, .aiCapabilities:
            return selectedTab.rawValue
        case .scriptCommands, .settingsPages, .usage, .iCloudSync, .voiceInput:
            return selectedTab.rawValue
        case .extensions:
            return SettingsExtensionRegistry.legacyTabID(for: extensionPath.first, router: self)
        case .shortcuts:
            return SettingsPage.hotkey.rawValue
        case .model:
            return SettingsPage.model.rawValue
        case .agent:
            return SettingsPage.data.rawValue
        case .dataAndMCP:
            return SettingsPage.sources.rawValue
        case .permissions:
            return SettingsPage.permissions.rawValue
        case .about:
            return SettingsPage.about.rawValue
        }
    }

    /// Window display title reflecting the active tab or deepest extension/subpage route.
    var activePageTitle: String {
        if let selectedPlugin { return selectedPlugin.title }
        switch selectedTab {
        case .extensions, .search, .clipboard, .shortcuts, .chrome, .windows, .snippets, .notepad:
            if let last = extensionPath.last,
               let title = SettingsExtensionRegistry.routeTitle(for: last) {
                return title
            }
            return selectedTab.title
        case .mcp:
            switch dataAndMCPPath.last {
            case .askyMCP: return L10n.text("Asky MCP")
            case .addExternalMCP: return L10n.text("添加 MCP 服务")
            case .editExternalMCP: return L10n.text("编辑 MCP 服务")
            default: return selectedTab.title
            }
        case .dataAndMCP:
            if dataAndMCPPath.last == .notesFolders {
                return NSLocalizedString("授权的备忘录文件夹", comment: "")
            }
            return selectedTab.title
        default:
            return selectedTab.title
        }
    }

    func focusGlobalSearch() {
        focusSearchNonce &+= 1
    }

    func triggerHighlight(_ id: String?) {
        highlightClearTask?.cancel()
        highlightClearTask = nil
        highlightTargetID = id
        guard let id else { return }
        highlightNonce &+= 1
        highlightClearTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
            guard let self, self.highlightTargetID == id else { return }
            self.highlightTargetID = nil
        }
    }
}
