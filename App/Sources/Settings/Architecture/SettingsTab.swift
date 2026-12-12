import SwiftUI

/// Stable sidebar groups, independent of installed plugins.
enum SettingsSidebarGroup: String, CaseIterable, Identifiable {
    case core
    case features
    case intelligence
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .core: NSLocalizedString("常规", comment: "")
        case .features: NSLocalizedString("功能与扩展", comment: "")
        case .intelligence: NSLocalizedString("智能", comment: "")
        case .system: NSLocalizedString("系统", comment: "")
        }
    }

    var tabs: [SettingsTab] {
        switch self {
        case .core: [.general, .shortcuts]
        case .features: [.search, .commands, .clipboard, .terminal, .extensions]
        case .intelligence: [.model, .agent, .dataAndMCP]
        case .system: [.permissions, .about]
        }
    }
}

/// Top-level Settings sidebar destinations.
enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general = "advanced"
    case search, commands, clipboard, terminal
    case extensions
    case shortcuts = "hotkey"
    case model
    case agent = "data"
    case dataAndMCP = "sources"
    case permissions
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: NSLocalizedString("通用", comment: "")
        case .search: SettingsPage.search.title
        case .commands: SettingsPage.keywords.title
        case .clipboard: SettingsPage.clipboard.title
        case .terminal: SettingsPage.terminal.title
        case .extensions: SettingsPage.plugins.title
        case .shortcuts: NSLocalizedString("快捷键", comment: "")
        case .model: NSLocalizedString("模型配置", comment: "")
        case .agent: NSLocalizedString("智能体", comment: "")
        case .dataAndMCP: NSLocalizedString("数据与连接", comment: "")
        case .permissions: NSLocalizedString("系统权限", comment: "")
        case .about: NSLocalizedString("关于", comment: "")
        }
    }

    var iconAsset: String {
        switch self {
        case .general: "Settings-advanced"
        case .commands: SettingsPage.keywords.iconAsset
        case .search, .clipboard, .terminal: "Settings-" + rawValue
        case .extensions: "Settings-plugins"
        case .shortcuts: "Settings-hotkey"
        case .model: "Settings-model"
        case .agent: "Settings-data"
        case .dataAndMCP: "Settings-sources"
        case .permissions: "Settings-permissions"
        case .about: "Settings-about"
        }
    }
}

/// Modules addressed by search and legacy deep links.
enum SettingsExtensionID: String, CaseIterable, Identifiable, Hashable {
    case search
    case clipboard
    case snippets
    case windows
    case systemActions
    case quickActions
    case commands
    case terminal
    case plugins

    var id: String { rawValue }

    var sidebarTab: SettingsTab {
        switch self {
        case .search: .search
        case .clipboard: .clipboard
        case .commands: .commands
        case .terminal: .terminal
        case .plugins, .windows, .quickActions, .snippets, .systemActions: .extensions
        }
    }

    @MainActor var descriptor: any SettingsExtensionDescriptor {
        SettingsExtensionRegistry.descriptor(for: self)
    }

    @MainActor var titleKey: String { descriptor.titleKey }
    @MainActor var title: String { descriptor.title }
    @MainActor var subtitle: String { descriptor.subtitle }
    @MainActor var iconAsset: String { descriptor.iconAsset }
    @MainActor var isBuiltIn: Bool { descriptor.isBuiltIn }
}

/// Feature routes. The router removes the sidebar root before presenting a stack.
enum SettingsExtensionRoute: Hashable {
    case module(SettingsExtensionID)
    case searchIncludedFolders
    case searchExcludedDirectories
    case clipboardExcludedApps
    case windowTilingCommands
}

/// Segmented sections inside the unified Data & Connections page.
enum DataAndMCPSection: String, CaseIterable, Identifiable, Hashable {
    case sources
    case mcp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sources: NSLocalizedString("数据来源", comment: "")
        case .mcp: "MCP"
        }
    }
}

/// Subpage routes pushed inside the Data & Connections navigation stack.
enum DataAndMCPRoute: Hashable {
    case notesFolders
}

/// Segmented tabs inside the unified Commands & Aliases extension subpage.
enum CommandsAndAliasesTab: String, CaseIterable, Identifiable, Hashable {
    case search
    case builtIn
    case quicklinks
    case app
    case shortcut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: NSLocalizedString("搜索指令", comment: "")
        case .builtIn: NSLocalizedString("内置指令", comment: "")
        case .quicklinks: NSLocalizedString("快速链接", comment: "")
        case .app: NSLocalizedString("应用", comment: "")
        case .shortcut: NSLocalizedString("快捷指令", comment: "")
        }
    }
}

/// Type-safe deep-link destination anywhere in Settings.
enum SettingsDestination: Hashable {
    case tab(SettingsTab, highlightID: String? = nil)
    case extensionModule(SettingsExtensionID, highlightID: String? = nil)
    case extensionPath([SettingsExtensionRoute], highlightID: String? = nil)
    case commands(tab: CommandsAndAliasesTab, editCommandID: String? = nil, editQuicklinkID: UUID? = nil, highlightID: String? = nil)
    case dataAndMCP(DataAndMCPSection, route: DataAndMCPRoute? = nil, highlightID: String? = nil)
    case plugin(PluginSettingsCategory, id: String)
    case agent(AgentSettingsDeepLink)
}

/// Compatibility enum preserving legacy page identifiers for external callers and regression tests.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "advanced", search, clipboard, snippets, windows, systemActions, quickActions, model, hotkey, aliases, keywords, terminal
    case mcp, data, sources, permissions, plugins, about, author

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: NSLocalizedString("搜索与导航", comment: "")
        case .clipboard: NSLocalizedString("剪贴板", comment: "")
        case .snippets: NSLocalizedString("文本片段", comment: "")
        case .windows: NSLocalizedString("窗口管理", comment: "")
        case .systemActions: NSLocalizedString("系统动作", comment: "")
        case .quickActions: NSLocalizedString("AI 快捷动作", comment: "")
        case .general: NSLocalizedString("通用", comment: "")
        case .model: NSLocalizedString("模型配置", comment: "")
        case .mcp: "MCP"
        case .data: NSLocalizedString("智能体", comment: "")
        case .hotkey: NSLocalizedString("快捷键", comment: "")
        case .aliases: NSLocalizedString("别名与快捷指令", comment: "")
        case .keywords: NSLocalizedString("指令与别名", comment: "")
        case .terminal: NSLocalizedString("终端", comment: "")
        case .sources: NSLocalizedString("数据与连接", comment: "")
        case .permissions: NSLocalizedString("系统权限", comment: "")
        case .plugins: NSLocalizedString("插件", comment: "")
        case .about: NSLocalizedString("关于", comment: "")
        case .author: NSLocalizedString("关于作者", comment: "")
        }
    }

    var iconAsset: String {
        "Settings-" + rawValue
    }

    var destination: SettingsDestination {
        switch self {
        case .general: .tab(.general)
        case .search: .extensionModule(.search)
        case .clipboard: .extensionModule(.clipboard)
        case .snippets: .extensionModule(.snippets)
        case .windows: .extensionModule(.windows)
        case .systemActions: .extensionModule(.systemActions)
        case .quickActions: .extensionModule(.quickActions)
        case .keywords: .commands(tab: .search)
        case .aliases: .commands(tab: .app)
        case .terminal: .extensionModule(.terminal)
        case .plugins: .extensionModule(.plugins)
        case .hotkey: .tab(.shortcuts)
        case .model: .tab(.model)
        case .data: .tab(.agent)
        case .sources: .dataAndMCP(.sources)
        case .mcp: .dataAndMCP(.mcp)
        case .permissions: .tab(.permissions)
        case .about: .tab(.about)
        case .author: .tab(.about, highlightID: "about-author")
        }
    }

    static func resolve(_ id: String) -> Self {
        if id == "commands" { return .keywords }
        if id == "extensions" { return .plugins }
        if id == "shortcuts" { return .hotkey }
        if id == "agent" { return .data }
        if id == "dataAndMCP" { return .sources }
        return Self(rawValue: id) ?? .general
    }
}
