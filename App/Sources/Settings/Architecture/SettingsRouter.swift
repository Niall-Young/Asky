import Foundation
import Observation

/// Single source of truth for Settings navigation: active sidebar tab, subpage stacks,
/// deep links, global search query, and row scroll/highlight targeting.
@MainActor @Observable
final class SettingsRouter {
    var selectedTab: SettingsTab = .general
    var extensionPath: [SettingsExtensionRoute] = []
    var dataAndMCPSection: DataAndMCPSection = .sources
    var dataAndMCPPath: [DataAndMCPRoute] = []
    var commandsTab: CommandsAndAliasesTab = .search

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
        if selectedTab == tab {
            popActiveTabToRoot()
        } else {
            selectedTab = tab
            clearSubpageStacks()
            pendingAgentRoute = nil
        }
        onNavigationChange?()
    }

    func popActiveTabToRoot() {
        switch selectedTab {
        case .extensions:
            extensionPath.removeAll()
        case .dataAndMCP:
            dataAndMCPPath.removeAll()
        case .agent:
            pendingAgentRoute = nil
        default:
            break
        }
        onNavigationChange?()
    }

    func clearSubpageStacks() {
        extensionPath.removeAll()
        dataAndMCPPath.removeAll()
    }

    func navigate(to destination: SettingsDestination) {
        switch destination {
        case .tab(let tab, let highlightID):
            selectedTab = tab
            clearSubpageStacks()
            pendingAgentRoute = nil
            triggerHighlight(highlightID)

        case .extensionModule(let module, let highlightID):
            selectedTab = .extensions
            dataAndMCPPath.removeAll()
            pendingAgentRoute = nil
            extensionPath = [.module(module)]
            triggerHighlight(highlightID)

        case .extensionPath(let routes, let highlightID):
            selectedTab = .extensions
            dataAndMCPPath.removeAll()
            pendingAgentRoute = nil
            extensionPath = routes
            triggerHighlight(highlightID)

        case .commands(let tab, let editCommandID, let editQuicklinkID):
            selectedTab = .extensions
            dataAndMCPPath.removeAll()
            pendingAgentRoute = nil
            commandsTab = tab
            extensionPath = [.module(.commands)]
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
            selectedTab = .dataAndMCP
            extensionPath.removeAll()
            pendingAgentRoute = nil
            dataAndMCPSection = section
            dataAndMCPPath = route.map { [$0] } ?? []
            triggerHighlight(highlightID)

        case .agent(let deepLink):
            selectedTab = .agent
            clearSubpageStacks()
            pendingAgentRoute = deepLink
        }
        onNavigationChange?()
    }

    func navigate(legacyTabID: String) {
        if legacyTabID == "extensions" {
            navigate(to: .tab(.extensions))
            return
        }
        if legacyTabID == "dataAndMCP" {
            navigate(to: .tab(.dataAndMCP))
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
        case .extensions:
            switch extensionPath.first {
            case .module(.search): return SettingsPage.search.rawValue
            case .module(.clipboard): return SettingsPage.clipboard.rawValue
            case .module(.snippets): return SettingsPage.snippets.rawValue
            case .module(.windows): return SettingsPage.windows.rawValue
            case .module(.systemActions): return SettingsPage.systemActions.rawValue
            case .module(.quickActions): return SettingsPage.quickActions.rawValue
            case .module(.commands):
                return (commandsTab == .app || commandsTab == .shortcut)
                    ? SettingsPage.aliases.rawValue
                    : SettingsPage.keywords.rawValue
            case .module(.terminal): return SettingsPage.terminal.rawValue
            case .module(.plugins): return SettingsPage.plugins.rawValue
            default: return SettingsTab.extensions.rawValue
            }
        case .shortcuts:
            return SettingsPage.hotkey.rawValue
        case .model:
            return SettingsPage.model.rawValue
        case .agent:
            return SettingsPage.data.rawValue
        case .dataAndMCP:
            return dataAndMCPSection == .mcp ? SettingsPage.mcp.rawValue : SettingsPage.sources.rawValue
        case .permissions:
            return SettingsPage.permissions.rawValue
        case .about:
            return SettingsPage.about.rawValue
        }
    }

    /// Window display title reflecting the active tab or deepest extension/subpage route.
    var activePageTitle: String {
        switch selectedTab {
        case .extensions:
            switch extensionPath.last {
            case .module(let id): return id.title
            case .searchIncludedFolders: return NSLocalizedString("包含的文件夹", comment: "")
            case .searchExcludedDirectories: return NSLocalizedString("排除的目录名", comment: "")
            case .clipboardExcludedApps: return NSLocalizedString("排除的应用 Bundle ID", comment: "")
            case .windowTilingCommands: return NSLocalizedString("分屏指令与快捷键", comment: "")
            case .none: return selectedTab.title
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
