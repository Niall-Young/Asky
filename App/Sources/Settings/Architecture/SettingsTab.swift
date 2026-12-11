import SwiftUI

/// Primary sidebar groups for the reorganized 8-tab Settings window.
enum SettingsSidebarGroup: String, CaseIterable, Identifiable {
    case core
    case intelligence
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .core: NSLocalizedString("常规", comment: "")
        case .intelligence: NSLocalizedString("智能", comment: "")
        case .system: NSLocalizedString("系统", comment: "")
        }
    }

    var tabs: [SettingsTab] {
        switch self {
        case .core: [.general, .extensions, .shortcuts]
        case .intelligence: [.model, .agent, .dataAndMCP]
        case .system: [.permissions, .about]
        }
    }
}

/// Top-level Settings sidebar destinations.
enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general = "advanced"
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
        case .extensions: NSLocalizedString("功能与扩展", comment: "")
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

/// Built-in & plugin feature modules registered inside the unified Extensions Hub.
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

    var titleKey: String {
        switch self {
        case .search: "搜索与导航"
        case .clipboard: "剪贴板"
        case .snippets: "文本片段"
        case .windows: "窗口管理"
        case .systemActions: "系统动作"
        case .quickActions: "AI 快捷动作"
        case .commands: "指令与别名"
        case .terminal: "终端"
        case .plugins: "插件"
        }
    }

    var title: String {
        NSLocalizedString(titleKey, comment: "")
    }

    var subtitle: String {
        switch self {
        case .search: NSLocalizedString("文件搜索范围、文件夹导航、时区与货币换算", comment: "")
        case .clipboard: NSLocalizedString("剪贴板历史保留、隐私排除与搜索指令", comment: "")
        case .snippets: NSLocalizedString("文本片段模板、动态占位符与全局关键词自动展开", comment: "")
        case .windows: NSLocalizedString("窗口分屏布局、间距选项、快捷键与预设", comment: "")
        case .systemActions: NSLocalizedString("锁屏、深色模式、保持唤醒、清理与常用 macOS 系统开关", comment: "")
        case .quickActions: NSLocalizedString("选中文本快速翻译、润色、纠错、总结与自定义提示词", comment: "")
        case .commands: NSLocalizedString("搜索指令、内置网站指令、应用与快捷指令别名", comment: "")
        case .terminal: NSLocalizedString("终端触发指令、执行终端与默认工作目录", comment: "")
        case .plugins: NSLocalizedString("AI 插件与功能插件的安装、更新与配置", comment: "")
        }
    }

    var iconAsset: String {
        switch self {
        case .search: "Settings-search"
        case .clipboard: "Settings-clipboard"
        case .snippets: "Settings-snippets"
        case .windows: "Settings-windows"
        case .systemActions: "Settings-systemActions"
        case .quickActions: "Settings-quickActions"
        case .commands: "Settings-keywords"
        case .terminal: "Settings-terminal"
        case .plugins: "Settings-plugins"
        }
    }

    var isBuiltIn: Bool { self != .plugins }
}

/// Subpage routes pushed inside the Extensions Hub navigation stack.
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
    case commands(tab: CommandsAndAliasesTab, editCommandID: String? = nil, editQuicklinkID: UUID? = nil)
    case dataAndMCP(DataAndMCPSection, route: DataAndMCPRoute? = nil, highlightID: String? = nil)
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
        if id == "extensions" { return .plugins }
        if id == "shortcuts" { return .hotkey }
        if id == "agent" { return .data }
        if id == "dataAndMCP" { return .sources }
        return Self(rawValue: id) ?? .general
    }
}
