import Foundation
import ToolService
import Observation

/// Single source of truth for Settings navigation: active sidebar tab, subpage stacks,
/// deep links, global search query, and row scroll/highlight targeting.
@MainActor @Observable
final class SettingsRouter {
    var selectedTab: SettingsTab = .general
    var extensionPath: [SettingsExtensionRoute] = []
    var dataAndMCPSection: DataAndMCPSection { selectedTab == .mcp ? .mcp : .sources }
    var dataAndMCPPath: [DataAndMCPRoute] = []
    var pluginCategory: PluginSettingsCategory = .ai
    var shortcutScope: ShortcutScope = .global
    @ObservationIgnored var isInstalled: (SystemPlugin) -> Bool = { _ in false }
    var commandsTab: CommandsAndAliasesTab {
        CommandsAndAliasesTab.allCases.first { $0.sidebarTab == selectedTab } ?? .search
    }

    private struct Location: Equatable {
        let tab: SettingsTab
        let path: [SettingsExtensionRoute]
        let dataPath: [DataAndMCPRoute]
        let category: PluginSettingsCategory
        let scope: ShortcutScope
    }

    private var location: Location {
        Location(tab: selectedTab, path: extensionPath, dataPath: dataAndMCPPath,
                 category: pluginCategory, scope: shortcutScope)
    }

    private var previous: [Location] = []
    private var following: [Location] = []
    var canGoBack: Bool { !previous.isEmpty }
    var canGoForward: Bool { !following.isEmpty }

    func goBack() {
        guard let destination = previous.popLast() else { return }
        following.append(location)
        restore(destination)
    }

    func goForward() {
        guard let destination = following.popLast() else { return }
        previous.append(location)
        restore(destination)
    }

    private func restore(_ target: Location) {
        searchQuery = ""
        resetNavigation()
        pluginCategory = target.category
        shortcutScope = target.scope
        if selectAvailableTab(target.tab) {
            extensionPath = target.path.filter { $0 != .windowTilingCommands || isInstalled(.windows) }
            dataAndMCPPath = target.dataPath
        }
        onNavigationChange?()
    }

    @discardableResult
    private func selectAvailableTab(_ tab: SettingsTab) -> Bool {
        if let plugin = tab.plugin, !isInstalled(plugin) {
            selectedTab = .extensions
            pluginCategory = .function
            triggerHighlight("catalog-" + plugin.id)
            return false
        }
        selectedTab = tab
        return true
    }

    var pendingAgentRoute: AgentSettingsDeepLink?
    var pendingCommandEditID: String?
    var pendingCommandEditToken = UUID()
    var pendingQuicklinkEditID: UUID?
    var pendingQuicklinkEditToken = UUID()

    var searchQuery = ""
    var focusSearchNonce: UInt64 = 0

    var highlightTargetID: String?
    var highlightNonce: UInt64 = 0
    @ObservationIgnored private var highlightClearTask: Task<Void, Never>?

    var onNavigationChange: (() -> Void)?

    func selectTab(_ tab: SettingsTab) {
        navigate(to: .tab(tab))
    }

    private func openFeature(_ routes: [SettingsExtensionRoute], highlightID: String?) {
        guard case .module(let module) = routes.first else {
            selectedTab = .extensions
            return
        }
        guard selectAvailableTab(module.sidebarTab) else { return }
        extensionPath = Array(routes.dropFirst())
        triggerHighlight(highlightID)
    }

    func clearSubpageStacks() {
        extensionPath.removeAll()
        dataAndMCPPath.removeAll()
    }

    private func resetNavigation() {
        clearSubpageStacks()
        pendingAgentRoute = nil
        pendingCommandEditID = nil
        pendingQuicklinkEditID = nil
        triggerHighlight(nil)
    }

    func navigate(to destination: SettingsDestination) {
        let origin = location
        resetNavigation()
        switch destination {
        case .tab(let tab, let highlightID):
            guard selectAvailableTab(tab) else { break }
            if tab == .shortcuts, let highlightID {
                shortcutScope = highlightID.hasPrefix("hotkey-local-") ? .local : .global
            }
            triggerHighlight(highlightID)

        case .extensionModule(let module, let highlightID):
            openFeature([.module(module)], highlightID: highlightID)

        case .extensionPath(let routes, let highlightID):
            openFeature(routes, highlightID: highlightID)

        case .commands(let tab, let editCommandID, let editQuicklinkID, let highlightID):
            selectedTab = tab.sidebarTab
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

        case .plugin(let category, let id):
            selectedTab = .extensions
            pluginCategory = category
            triggerHighlight("plugin-" + id)

        case .agent(let deepLink):
            selectedTab = .agent
            pendingAgentRoute = deepLink
        }
        if location != origin {
            previous.append(origin)
            if previous.count > 64 { previous.removeFirst() }
            following.removeAll()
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
        case .search, .clipboard, .terminal, .windows, .snippets, .systemActions, .calculator, .backup, .mcp:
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
        switch selectedTab {
        case .extensions, .search, .clipboard, .shortcuts, .windows, .snippets:
            if let last = extensionPath.last,
               let title = SettingsExtensionRegistry.routeTitle(for: last) {
                return title
            }
            return selectedTab.title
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
