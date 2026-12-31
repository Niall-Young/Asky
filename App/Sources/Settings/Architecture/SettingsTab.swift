import SwiftUI
import ToolService

/// Stable sidebar groups, independent of installed plugins.
enum SettingsSidebarGroup: String, CaseIterable, Identifiable {
    case core, launcher
    case features
    case intelligence
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .core: L10n.text("通用")
        case .launcher: L10n.text("启动器")
        case .features: L10n.text("功能")
        case .intelligence: NSLocalizedString("智能", comment: "")
        case .system: L10n.text("高级")
        }
    }

    var tabs: [SettingsTab] {
        switch self {
        case .core: [.general, .shortcuts, .permissions, .iCloudSync]
        case .launcher: [.apps, .systemActions, .systemSettings, .settingsPages, .quicklinks, .shortcutAliases]
        case .features: [.clipboard, .screenshot, .snippets, .notepad, .calendar, .contacts, .colorPicker, .chrome, .search, .windows, .calculator, .terminal]
        case .intelligence: [.model, .quickActions, .agent, .voiceInput, .aiCapabilities, .dataAndMCP, .mcp]
        case .system: [.extensions, .usage, .backup, .about]
        }
    }
}

/// Top-level Settings sidebar destinations.
enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    // Keep the former page ID decodable for backups, saved hotkeys and deep links.
    static var allCases: [SettingsTab] { SettingsSidebarGroup.allCases.flatMap(\.tabs) }

    case general = "advanced"
    case apps, builtIn, commands, systemActions, systemSettings, quicklinks, scriptCommands, shortcutAliases
    case clipboard, screenshot, snippets, notepad, calendar, contacts, colorPicker, chrome, search, windows, calculator, terminal, mcp, backup, usage
    case extensions
    case settingsPages
    case shortcuts = "hotkey"
    case model, quickActions, voiceInput
    case aiCapabilities
    case agent = "data"
    case dataAndMCP = "sources"
    case permissions
    case iCloudSync
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: NSLocalizedString("通用", comment: "")
        case .search: SettingsPage.search.title
        case .apps: CommandsAndAliasesTab.app.title
        case .builtIn: CommandsAndAliasesTab.builtIn.title
        case .commands: CommandsAndAliasesTab.search.title
        case .quicklinks: CommandsAndAliasesTab.quicklinks.title
        case .scriptCommands: L10n.text("快捷脚本")
        case .shortcutAliases: CommandsAndAliasesTab.shortcut.title
        case .windows: SettingsPage.windows.title
        case .systemActions: SettingsPage.systemActions.title
        case .systemSettings: L10n.text("系统设置", table: .systemSettings)
        case .colorPicker: L10n.text("屏幕取色")
        case .chrome: L10n.text("浏览器搜索")
        case .contacts: L10n.text("联系人", table: .launcher)
        case .snippets: SettingsPage.snippets.title
        case .notepad: SettingsPage.notepad.title
        case .calendar: L10n.text("日历")
        case .settingsPages: SettingsPageCommands.groupTitle
        case .calculator: L10n.text("计算与换算")
        case .usage: L10n.text("使用情况")
        case .backup: L10n.text("备份")
        case .mcp: SettingsPage.mcp.title
        case .clipboard: SettingsPage.clipboard.title
        case .screenshot: L10n.text("截图")
        case .terminal: SettingsPage.terminal.title
        case .extensions: SettingsPage.plugins.title
        case .shortcuts: NSLocalizedString("快捷键", comment: "")
        case .model: NSLocalizedString("模型配置", comment: "")
        case .quickActions: L10n.text("快速操作", table: .quickActions)
        case .voiceInput: L10n.text("语音输入")
        case .agent: NSLocalizedString("智能体", comment: "")
        case .aiCapabilities: NSLocalizedString("AI 能力", comment: "")
        case .dataAndMCP: DataAndMCPSection.sources.title
        case .permissions: NSLocalizedString("系统权限", comment: "")
        case .iCloudSync: L10n.text("iCloud 同步")
        case .about: NSLocalizedString("关于", comment: "")
        }
    }

    var moduleDescription: String {
        switch self {
        case .general: L10n.text("设置 Asky 的启动方式、外观和语言")
        case .shortcuts: L10n.text("自定义全局快捷键和 Asky 内的快捷键")
        case .permissions: L10n.text("查看和管理 Asky 使用的系统权限")
        case .iCloudSync: L10n.text("通过 iCloud 在多台 Mac 之间自动同步所选数据")
        case .apps: L10n.text("用别名或快捷键打开常用应用")
        case .builtIn: L10n.text("用内置指令打开网站或在站内搜索")
        case .commands: L10n.text("为启动器中的搜索功能设置别名和快捷键")
        case .systemActions: L10n.text("从启动器切换系统开关或执行常用操作")
        case .systemSettings: L10n.text("从启动器直接打开 macOS 的各项系统设置")
        case .settingsPages: L10n.text("用别名或快捷键直达 Asky 的设置页面")
        case .quicklinks: L10n.text("创建自定义链接，快速打开网页或发起搜索")
        case .scriptCommands: L10n.text("通过别名或快捷键运行本机脚本")
        case .shortcutAliases: L10n.text("在启动器中搜索并运行 Mac 上的快捷指令")
        case .clipboard: L10n.text("查找并复用之前复制的文字、图片和文件")
        case .screenshot: L10n.text("区域、窗口与长图截图，支持标注、贴图、取字和 AI 联动")
        case .calendar: L10n.text("查看、搜索和新建日程")
        case .contacts: L10n.text("在启动器中搜索和新建联系人")
        case .snippets: L10n.text("输入简短的别名，自动展开常用文本")
        case .notepad: L10n.text("用快捷键呼出浮窗，快速记录和搜索多篇 Markdown 笔记")
        case .colorPicker: L10n.text("拾取屏幕上的颜色，按指定格式复制色值")
        case .chrome: L10n.text("在启动器中搜索网页、书签、已打开的标签页和历史记录")
        case .search: L10n.text("搜索 Mac 上的文件和文件夹，选择要索引的目录")
        case .windows: L10n.text("快速排列窗口，保存并恢复常用布局")
        case .calculator: L10n.text("在启动器中做计算，换算单位、货币和时区")
        case .terminal: L10n.text("从启动器在常用终端中执行命令")
        case .model: L10n.text("连接本机 AI 或管理 API 供应商")
        case .quickActions: L10n.text("选中文字，快速翻译、改写或总结")
        case .voiceInput: L10n.text("设置语音快捷键、识别模型和光效")
        case .agent: L10n.text("自定义智能体的个性、记忆和执行权限")
        case .aiCapabilities: L10n.text("管理技能目录，选择 AI 可以使用的技能")
        case .dataAndMCP: L10n.text("选择 AI 和工具可以访问的数据来源")
        case .mcp: L10n.text("连接外部 MCP 服务，并管理其他应用对 Asky 的访问权限")
        case .extensions: L10n.text("安装和更新插件，为 Asky 添加新功能")
        case .usage: L10n.text("查看你使用 Asky 的频率")
        case .backup: L10n.text("导出选定的设置，或从备份中恢复")
        case .about: L10n.text("搜索、剪贴板与 AI，一个快捷键呼出")
        }
    }

    private var artworkName: String { self == .voiceInput ? "VoiceInput" : rawValue }
    var sidebarIconAsset: String { "SettingsSidebar-" + artworkName }
    var headerIconAsset: String { "SettingsHeader-" + artworkName }

    /// Light or dark tiles that blur into dark surfaces need a hairline rim to stay defined.
    var iconNeedsDarkSurfaceRim: Bool {
        switch self {
        case .apps, .builtIn, .shortcutAliases, .calculator, .terminal, .screenshot, .mcp: true
        default: false
        }
    }

    var iconAsset: String {
        switch self {
        case .general: "Settings-advanced"
        case .colorPicker: "MingCute-color_picker"
        case .apps: SettingsPage.aliases.iconAsset
        case .commands: "MingCute-list_check"
        case .builtIn: SettingsPage.keywords.iconAsset
        case .quicklinks: "MingCute-link"
        case .scriptCommands, .settingsPages: sidebarIconAsset
        case .shortcutAliases: "MingCute-layers"
        case .calculator: "Calculator"
        case .usage, .notepad, .calendar, .contacts, .screenshot, .iCloudSync, .voiceInput: sidebarIconAsset
        case .backup: "MingCute-transfer_vertical"
        case .systemSettings: "MingCute-tool"
        case .systemActions, .snippets, .windows, .mcp, .search, .chrome, .clipboard, .terminal: "Settings-" + rawValue
        case .extensions: "Settings-plugins"
        case .shortcuts: "Settings-hotkey"
        case .model: "Settings-model"
        case .quickActions: "MingCute-sparkles"
        case .agent: "Settings-data"
        case .aiCapabilities: "MingCute-flash"
        case .dataAndMCP: "Settings-sources"
        case .permissions: "Settings-permissions"
        case .about: "Settings-about"
        }
    }
}

extension SettingsTab {
    var commandsTab: CommandsAndAliasesTab {
        CommandsAndAliasesTab.allCases.first { $0.sidebarTab == self } ?? .search
    }
}

/// Modules addressed by search and legacy deep links.
enum SettingsExtensionID: String, CaseIterable, Identifiable, Hashable {
    case search
    case clipboard
    case screenshot
    case snippets, notepad, calendar, colorPicker, chrome
    case windows
    case systemActions
    case systemSettings
    case commands
    case terminal
    case plugins

    var id: String { rawValue }

    var sidebarTab: SettingsTab {
        switch self {
        case .search: .search
        case .clipboard: .clipboard
        case .screenshot: .screenshot
        case .commands: .shortcuts
        case .terminal: .terminal
        case .plugins: .extensions
        case .windows: .windows
        case .colorPicker: .colorPicker
        case .chrome: .chrome
        case .snippets: .snippets
        case .notepad: .notepad
        case .calendar: .calendar
        case .systemActions: .systemActions
        case .systemSettings: .systemSettings
        }
    }

    @MainActor var descriptor: any SettingsExtensionDescriptor {
        SettingsExtensionRegistry.descriptor(for: self)
    }

    @MainActor var title: String { descriptor.title }
    @MainActor var subtitle: String { descriptor.subtitle }
}

/// Feature routes. The router removes the sidebar root before presenting a stack.
enum SettingsExtensionRoute: Hashable {
    case module(SettingsExtensionID)
    case searchIncludedFolders
    case searchExcludedDirectories
    case clipboardExcludedApps
    case windowRooms // Legacy destination only. SettingsRouter opens the inline section.
    case windowTilingCommands
    case builtInWebSearch
}

/// Connection destinations retained for existing deep links.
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

/// Data source subpages.
enum DataAndMCPRoute: Hashable {
    case notesFolders
    case askyMCP
    case addExternalMCP
    case editExternalMCP(id: String)
}

/// Shared editor modes for the launcher pages.
enum CommandsAndAliasesTab: String, CaseIterable, Identifiable, Hashable {
    case search
    case builtIn
    case quicklinks
    case app
    case shortcut

    var sidebarTab: SettingsTab {
        switch self {
        case .app: .apps
        case .shortcut: .shortcutAliases
        case .builtIn: .chrome
        case .search: .commands
        case .quicklinks: .quicklinks
        }
    }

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
    case applicationHotKey(String)
    case pluginSettings(id: String, title: String, highlightID: String? = nil)
    case tab(SettingsTab, highlightID: String? = nil)
    case extensionModule(SettingsExtensionID, highlightID: String? = nil)
    case extensionPath([SettingsExtensionRoute], highlightID: String? = nil)
    case commands(tab: CommandsAndAliasesTab, editCommandID: String? = nil, editQuicklinkID: UUID? = nil, highlightID: String? = nil)
    case dataAndMCP(DataAndMCPSection, route: DataAndMCPRoute? = nil, highlightID: String? = nil)
    case agent(AgentSettingsDeepLink)
}

/// Compatibility enum preserving legacy page identifiers for external callers and regression tests.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "advanced", search, clipboard, snippets, notepad, windows, systemActions, systemSettings, model, hotkey, aliases, keywords, terminal
    case mcp, data, sources, permissions, plugins, about, author

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: L10n.text("文件搜索")
        case .clipboard: NSLocalizedString("剪贴板", comment: "")
        case .snippets: NSLocalizedString("文本片段", comment: "")
        case .notepad: L10n.text("记事本")
        case .windows: NSLocalizedString("窗口管理", comment: "")
        case .systemActions: NSLocalizedString("系统动作", comment: "")
        case .systemSettings: L10n.text("系统设置", table: .systemSettings)
        case .general: NSLocalizedString("通用", comment: "")
        case .model: NSLocalizedString("模型配置", comment: "")
        case .mcp: "MCP"
        case .data: NSLocalizedString("智能体", comment: "")
        case .hotkey: NSLocalizedString("快捷键", comment: "")
        case .aliases: NSLocalizedString("别名与快捷指令", comment: "")
        case .keywords: NSLocalizedString("指令与别名", comment: "")
        case .terminal: NSLocalizedString("终端", comment: "")
        case .sources: DataAndMCPSection.sources.title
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
        case .notepad: .extensionModule(.notepad)
        case .windows: .extensionModule(.windows)
        case .systemActions: .extensionModule(.systemActions)
        case .systemSettings: .extensionModule(.systemSettings)
        case .keywords: .tab(.shortcuts)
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
        if ["windowRooms", "window-rooms", "windows-rooms"].contains(id) { return .windows }
        if id == "commands" { return .keywords }
        if id == "extensions" { return .plugins }
        if id == "shortcuts" { return .hotkey }
        if id == "agent" { return .data }
        if id == "dataAndMCP" { return .sources }
        return Self(rawValue: id) ?? .general
    }
}
