import Contracts
import DirectActions
import Foundation
import ToolService

/// A searchable Settings entry surfaced in the sidebar global search list.
struct SettingsSearchItem: Identifiable, Hashable {
    let id: String
    let title: String
    let breadcrumb: String
    let iconAsset: String
    let keywords: [String]
    let destination: SettingsDestination
}

/// Builds and queries the global Settings search index across all 8 tabs, extension modules,
/// subpages, commands, aliases, shortcuts, and settings fields (with Chinese, English, and Pinyin matching).
@MainActor
enum SettingsSearchIndex {
    static func search(_ query: String, app: AppModel) -> [SettingsSearchItem] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let items = buildItems(app: app)
        var scored: [(score: Int, item: SettingsSearchItem)] = []
        for item in items {
            if let score = matchScore(term: term, item: item) {
                scored.append((score, item))
            }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.title.localizedCompare(rhs.item.title) == .orderedAscending
        }
        return Array(scored.prefix(24).map(\.item))
    }

    private static func matchScore(term: String, item: SettingsSearchItem) -> Int? {
        if item.title.caseInsensitiveCompare(term) == .orderedSame { return 100 }
        if item.title.localizedStandardContains(term) { return 85 }
        if PinyinMatcher.matches(term, in: item.title) { return 75 }
        if item.keywords.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) { return 70 }
        if item.keywords.contains(where: { $0.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0) }) { return 55 }
        if item.breadcrumb.localizedStandardContains(term) || PinyinMatcher.matches(term, in: item.breadcrumb) { return 40 }
        return nil
    }

    private static func loc(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    private static func buildItems(app: AppModel) -> [SettingsSearchItem] {
        var items: [SettingsSearchItem] = []

        // MARK: General
        let generalCrumb = SettingsTab.general.title
        items += [
            SettingsSearchItem(
                id: "general-launch",
                title: loc("登录时启动"),
                breadcrumb: generalCrumb,
                iconAsset: SettingsTab.general.iconAsset,
                keywords: ["菜单栏", "Dock", "启动", "launch", "login", "menubar", "dock"],
                destination: .tab(.general, highlightID: "general-launch")
            ),
            SettingsSearchItem(
                id: "general-theme",
                title: loc("应用主题"),
                breadcrumb: generalCrumb,
                iconAsset: SettingsTab.general.iconAsset,
                keywords: ["外观", "深色", "浅色", "跟随系统", "品牌色", "液态玻璃", "appearance", "theme", "dark", "light", "color", "glass"],
                destination: .tab(.general, highlightID: "general-appearance")
            ),
            SettingsSearchItem(
                id: "general-window-mode",
                title: loc("窗口模式"),
                breadcrumb: generalCrumb,
                iconAsset: SettingsTab.general.iconAsset,
                keywords: ["简洁", "展开", "compact", "expanded", "launcher", "window"],
                destination: .tab(.general, highlightID: "general-window-mode")
            ),
            SettingsSearchItem(
                id: "general-language",
                title: loc("应用语言"),
                breadcrumb: generalCrumb,
                iconAsset: SettingsTab.general.iconAsset,
                keywords: ["中文", "English", "language", "locale"],
                destination: .tab(.general, highlightID: "general-language")
            ),
        ]

        // MARK: Extensions Hub & Built-in Modules
        let extCrumb = SettingsTab.extensions.title
        for ext in SettingsExtensionID.allCases {
            items.append(SettingsSearchItem(
                id: "ext-\(ext.rawValue)",
                title: ext.title,
                breadcrumb: extCrumb,
                iconAsset: ext.iconAsset,
                keywords: [ext.titleKey, ext.subtitle, ext.rawValue],
                destination: .extensionModule(ext)
            ))
        }

        // Search & Navigation details
        let searchCrumb = "\(extCrumb) › \(SettingsExtensionID.search.title)"
        items += [
            SettingsSearchItem(
                id: "search-folders",
                title: loc("包含的文件夹"),
                breadcrumb: searchCrumb,
                iconAsset: SettingsExtensionID.search.iconAsset,
                keywords: ["搜索范围", "文件夹", "folder", "scope", "file"],
                destination: .extensionPath([.module(.search), .searchIncludedFolders])
            ),
            SettingsSearchItem(
                id: "search-excluded",
                title: loc("排除的目录名"),
                breadcrumb: searchCrumb,
                iconAsset: SettingsExtensionID.search.iconAsset,
                keywords: ["排除", "目录", "exclude", "ignore"],
                destination: .extensionPath([.module(.search), .searchExcludedDirectories])
            ),
            SettingsSearchItem(
                id: "search-timezone",
                title: loc("默认目标时区"),
                breadcrumb: searchCrumb,
                iconAsset: SettingsExtensionID.search.iconAsset,
                keywords: ["时区", "换算", "timezone", "time"],
                destination: .extensionModule(.search, highlightID: "search-defaults")
            ),
            SettingsSearchItem(
                id: "search-currency",
                title: loc("默认目标货币"),
                breadcrumb: searchCrumb,
                iconAsset: SettingsExtensionID.search.iconAsset,
                keywords: ["货币", "汇率", "换算", "千分位", "currency", "calculator"],
                destination: .extensionModule(.search, highlightID: "search-defaults")
            ),
        ]

        // Clipboard details
        let clipCrumb = "\(extCrumb) › \(SettingsExtensionID.clipboard.title)"
        items += [
            SettingsSearchItem(
                id: "clipboard-retention",
                title: loc("历史保留时间"),
                breadcrumb: clipCrumb,
                iconAsset: SettingsExtensionID.clipboard.iconAsset,
                keywords: ["剪贴板", "清空历史", "clipboard", "retention", "history"],
                destination: .extensionModule(.clipboard, highlightID: "clipboard-history")
            ),
            SettingsSearchItem(
                id: "clipboard-excluded",
                title: loc("排除的应用 Bundle ID"),
                breadcrumb: clipCrumb,
                iconAsset: SettingsExtensionID.clipboard.iconAsset,
                keywords: ["隐私保护", "排除", "1password", "privacy", "exclude"],
                destination: .extensionPath([.module(.clipboard), .clipboardExcludedApps])
            ),
        ]

        // Snippets details
        let snippetsCrumb = "\(extCrumb) › \(SettingsExtensionID.snippets.title)"
        items.append(SettingsSearchItem(
            id: "snippets-auto-expand",
            title: loc("全局关键词自动展开"),
            breadcrumb: snippetsCrumb,
            iconAsset: SettingsExtensionID.snippets.iconAsset,
            keywords: ["snippets", "文本片段", "自动展开", "关键词", "占位符", "expand", "keyword", "placeholder"],
            destination: .extensionModule(.snippets, highlightID: "snippets-auto-expand")
        ))
        for snippet in app.snippets {
            items.append(SettingsSearchItem(
                id: "snippet-\(snippet.id)",
                title: snippet.name,
                breadcrumb: snippetsCrumb,
                iconAsset: SettingsExtensionID.snippets.iconAsset,
                keywords: [snippet.normalizedKeyword, snippet.previewLine, "snippet", "文本片段"].filter { !$0.isEmpty },
                destination: .extensionModule(.snippets, highlightID: "snippet-\(snippet.id)")
            ))
        }

        // Window Management details
        let winCrumb = "\(extCrumb) › \(SettingsExtensionID.windows.title)"
        items += [
            SettingsSearchItem(
                id: "windows-options",
                title: loc("窗口间距"),
                breadcrumb: winCrumb,
                iconAsset: SettingsExtensionID.windows.iconAsset,
                keywords: ["分屏", "循环", "跨屏", "预设", "gap", "tiling", "preset", "rectangle", "raycast"],
                destination: .extensionModule(.windows, highlightID: "windows-options")
            ),
            SettingsSearchItem(
                id: "windows-rooms",
                title: loc("多窗口场景（Rooms）"),
                breadcrumb: winCrumb,
                iconAsset: SettingsExtensionID.windows.iconAsset,
                keywords: ["场景", "工作区", "布局", "多窗口", "room", "rooms", "workspace", "layout", "scene"],
                destination: .extensionModule(.windows)
            ),
            SettingsSearchItem(
                id: "windows-commands",
                title: loc("分屏指令与快捷键"),
                breadcrumb: winCrumb,
                iconAsset: SettingsExtensionID.windows.iconAsset,
                keywords: ["左半", "右半", "居中", "最大化", "分屏快捷键", "window", "tile", "half", "maximize"],
                destination: .extensionPath([.module(.windows), .windowTilingCommands])
            ),
        ]
        for cmd in WindowTilingCatalog.all {
            let localized = loc(cmd.titleKey)
            let alias = app.preferences.windowCommandAlias(cmd.id)
            let shortcut = app.preferences.windowHotKey(for: cmd.id)?.label ?? ""
            items.append(SettingsSearchItem(
                id: "win-cmd-\(cmd.id.rawValue)",
                title: localized,
                breadcrumb: "\(winCrumb) › \(loc("分屏指令与快捷键"))",
                iconAsset: SettingsExtensionID.windows.iconAsset,
                keywords: [cmd.englishTitle, cmd.titleKey, alias, shortcut].filter { !$0.isEmpty },
                destination: .extensionPath([.module(.windows), .windowTilingCommands], highlightID: "window-cmd-\(cmd.id.rawValue)")
            ))
        }

        for room in app.preferences.windowRooms {
            let shortcut = room.hotKey?.label ?? ""
            items.append(SettingsSearchItem(
                id: "win-room-\(room.id.uuidString)",
                title: room.name,
                breadcrumb: "\(winCrumb) › \(loc("多窗口场景（Rooms）"))",
                iconAsset: SettingsExtensionID.windows.iconAsset,
                keywords: ([shortcut, "room", "场景", "工作区"] + room.uniqueApplicationNames).filter { !$0.isEmpty },
                destination: .extensionModule(.windows, highlightID: "window-room-\(room.id.uuidString)")
            ))
        }

        // System Actions details
        let sysCrumb = "\(extCrumb) › \(SettingsExtensionID.systemActions.title)"
        for action in SystemActionCatalog.all {
            let localized = loc(action.titleKey)
            let alias = app.preferences.systemActionAlias(action.id)
            items.append(SettingsSearchItem(
                id: "sys-action-\(action.id.rawValue)",
                title: localized,
                breadcrumb: sysCrumb,
                iconAsset: SettingsExtensionID.systemActions.iconAsset,
                keywords: ([action.englishTitle, action.titleKey, alias] + action.defaultSearchAliases).filter { !$0.isEmpty },
                destination: .extensionModule(.systemActions, highlightID: "sys-action-\(action.id.rawValue)")
            ))
        }

        // AI Quick Actions details
        let qaCrumb = "\(extCrumb) › \(SettingsExtensionID.quickActions.title)"
        for action in app.preferences.resolvedQuickActions {
            items.append(SettingsSearchItem(
                id: "quick-action-\(action.id)",
                title: action.isBuiltIn ? loc(action.title) : action.title,
                breadcrumb: qaCrumb,
                iconAsset: SettingsExtensionID.quickActions.iconAsset,
                keywords: [action.title] + action.keywords + ["AI", "快捷动作", "quick action"],
                destination: .extensionModule(.quickActions)
            ))
        }

        // Commands & Aliases
        let cmdCrumb = "\(extCrumb) › \(SettingsExtensionID.commands.title)"
        for item in AppModel.searchCommands {
            let keyword = app.commandKeyword(item.0)
            items.append(SettingsSearchItem(
                id: "cmd-search-\(item.0)",
                title: loc(item.1),
                breadcrumb: "\(cmdCrumb) › \(CommandsAndAliasesTab.search.title)",
                iconAsset: SettingsExtensionID.commands.iconAsset,
                keywords: [item.0, item.1, item.2, keyword],
                destination: .commands(tab: .search, editCommandID: item.0)
            ))
        }
        for cmd in KeywordCommand.builtIn {
            let keyword = app.commandKeyword(cmd.keyword)
            items.append(SettingsSearchItem(
                id: "cmd-builtin-\(cmd.keyword)",
                title: loc(cmd.name),
                breadcrumb: "\(cmdCrumb) › \(CommandsAndAliasesTab.builtIn.title)",
                iconAsset: SettingsExtensionID.commands.iconAsset,
                keywords: [cmd.keyword, cmd.name, keyword],
                destination: .commands(tab: .builtIn, editCommandID: cmd.keyword)
            ))
        }
        items.append(SettingsSearchItem(
            id: "cmd-quicklinks",
            title: loc("快速链接"),
            breadcrumb: "\(cmdCrumb) › \(CommandsAndAliasesTab.quicklinks.title)",
            iconAsset: SettingsExtensionID.commands.iconAsset,
            keywords: ["quicklink", "quicklinks", "url", "deeplink", "链接", "路径", "模板", "{query}", "{clipboard}", "{date}"],
            destination: .commands(tab: .quicklinks)
        ))
        for quicklink in app.preferences.quicklinks {
            items.append(SettingsSearchItem(
                id: "quicklink-\(quicklink.id.uuidString)",
                title: quicklink.normalizedKeyword.map { "\(quicklink.name) (\($0))" } ?? quicklink.name,
                breadcrumb: "\(cmdCrumb) › \(CommandsAndAliasesTab.quicklinks.title)",
                iconAsset: SettingsExtensionID.commands.iconAsset,
                keywords: [quicklink.name, quicklink.normalizedKeyword ?? "", quicklink.template, "quicklink", "快速链接"].filter { !$0.isEmpty },
                destination: .commands(tab: .quicklinks, editQuicklinkID: quicklink.id)
            ))
        }
        for alias in app.preferences.aliases {
            let display = alias.kind == "app"
                ? URL(filePath: alias.target).deletingPathExtension().lastPathComponent
                : alias.target
            let tab: CommandsAndAliasesTab = alias.kind == "app" ? .app : .shortcut
            items.append(SettingsSearchItem(
                id: "alias-\(alias.id.uuidString)",
                title: "\(display) (\(alias.alias))",
                breadcrumb: "\(cmdCrumb) › \(tab.title)",
                iconAsset: "Settings-aliases",
                keywords: [display, alias.alias, alias.kind],
                destination: .commands(tab: tab)
            ))
        }

        // Terminal
        let termCrumb = "\(extCrumb) › \(SettingsExtensionID.terminal.title)"
        items.append(SettingsSearchItem(
            id: "terminal-settings",
            title: loc("执行命令的终端"),
            breadcrumb: termCrumb,
            iconAsset: SettingsExtensionID.terminal.iconAsset,
            keywords: ["终端", "工作目录", "触发指令", "terminal", "shell", app.settings.terminalCommandKeyword],
            destination: .extensionModule(.terminal)
        ))

        // MARK: Shortcuts
        let shortcutCrumb = SettingsTab.shortcuts.title
        for slot in GlobalHotKeySlot.allCases {
            items.append(SettingsSearchItem(
                id: "hotkey-global-\(slot.rawValue)",
                title: slot.localizedTitle,
                breadcrumb: "\(shortcutCrumb) › \(loc("全局快捷键"))",
                iconAsset: SettingsTab.shortcuts.iconAsset,
                keywords: [slot.shortcut(in: app.preferences).label, "快捷键", "hotkey", "shortcut"],
                destination: .tab(.shortcuts, highlightID: "hotkey-global-\(slot.rawValue)")
            ))
        }
        items.append(SettingsSearchItem(
            id: "hotkey-global-quickActions",
            title: loc("AI 快捷动作"),
            breadcrumb: "\(shortcutCrumb) › \(loc("全局快捷键"))",
            iconAsset: SettingsTab.shortcuts.iconAsset,
            keywords: [app.preferences.quickActionsHotKey?.label ?? "", "AI", "快捷动作", "翻译", "润色", "quick actions", "hotkey", "shortcut"].filter { !$0.isEmpty },
            destination: .tab(.shortcuts, highlightID: "hotkey-global-quickActions")
        ))
        for action in LocalShortcutAction.allCases where action.isConfigurable {
            items.append(SettingsSearchItem(
                id: "hotkey-local-\(action.rawValue)",
                title: loc(action.title),
                breadcrumb: shortcutCrumb,
                iconAsset: SettingsTab.shortcuts.iconAsset,
                keywords: [app.preferences.shortcut(action).label, action.scope, "shortcut"],
                destination: .tab(.shortcuts, highlightID: "hotkey-local-\(action.rawValue)")
            ))
        }

        // MARK: Model
        let modelCrumb = SettingsTab.model.title
        items.append(SettingsSearchItem(
            id: "model-config",
            title: loc("已配置模型"),
            breadcrumb: modelCrumb,
            iconAsset: SettingsTab.model.iconAsset,
            keywords: ["API Key", "模型能力", "供应商", "model", "provider", "openai", "claude", "gemini", "deepseek"],
            destination: .tab(.model)
        ))

        // MARK: Agent
        let agentCrumb = SettingsTab.agent.title
        items += [
            SettingsSearchItem(
                id: "agent-soul",
                title: "Soul",
                breadcrumb: agentCrumb,
                iconAsset: SettingsTab.agent.iconAsset,
                keywords: ["人设", "个性化", "提示词", "SOUL.md", "persona", "prompt"],
                destination: .agent(.soul)
            ),
            SettingsSearchItem(
                id: "agent-memory",
                title: loc("开启记忆"),
                breadcrumb: agentCrumb,
                iconAsset: SettingsTab.agent.iconAsset,
                keywords: ["记忆", "MEMORY.md", "memory", "长期记忆"],
                destination: .agent(.memory)
            ),
            SettingsSearchItem(
                id: "agent-permissions",
                title: loc("访问权限"),
                breadcrumb: agentCrumb,
                iconAsset: SettingsTab.agent.iconAsset,
                keywords: ["执行权限", "自动审批", "完全访问权限", "approval", "对话历史", "生成文件目录"],
                destination: .tab(.agent, highlightID: "agent-data-control")
            ),
        ]

        // MARK: Data & Connections (Sources + MCP)
        let dataCrumb = SettingsTab.dataAndMCP.title
        items += [
            SettingsSearchItem(
                id: "sources-list",
                title: loc("AI 与工具可使用的来源"),
                breadcrumb: "\(dataCrumb) › \(DataAndMCPSection.sources.title)",
                iconAsset: SettingsTab.dataAndMCP.iconAsset,
                keywords: ["日历", "提醒事项", "备忘录", "通讯录", "Chrome", "联网搜索", "主动提醒", "短信", "iMessage", "sources"],
                destination: .dataAndMCP(.sources)
            ),
            SettingsSearchItem(
                id: "sources-notes-folders",
                title: loc("授权的备忘录文件夹"),
                breadcrumb: "\(dataCrumb) › \(DataAndMCPSection.sources.title)",
                iconAsset: SettingsTab.dataAndMCP.iconAsset,
                keywords: ["备忘录", "notes", "folder"],
                destination: .dataAndMCP(.sources, route: .notesFolders)
            ),
            SettingsSearchItem(
                id: "mcp-instances",
                title: loc("外部 MCP"),
                breadcrumb: "\(dataCrumb) › MCP",
                iconAsset: "Settings-mcp",
                keywords: ["MCP", "实例", "本地连接", "bridge", "client"],
                destination: .dataAndMCP(.mcp)
            ),
        ]

        // MARK: Permissions
        items.append(SettingsSearchItem(
            id: "permissions-root",
            title: SettingsTab.permissions.title,
            breadcrumb: SettingsTab.permissions.title,
            iconAsset: SettingsTab.permissions.iconAsset,
            keywords: ["辅助功能", "完全磁盘访问", "自动化", "Chrome 书签", "日历", "通讯录", "accessibility", "permissions"],
            destination: .tab(.permissions)
        ))

        // MARK: About & Author
        let aboutCrumb = SettingsTab.about.title
        items += [
            SettingsSearchItem(
                id: "about-updates",
                title: loc("软件更新"),
                breadcrumb: aboutCrumb,
                iconAsset: SettingsTab.about.iconAsset,
                keywords: ["版本", "自动更新", "检查更新", "开源", "GitHub", "update", "version"],
                destination: .tab(.about)
            ),
            SettingsSearchItem(
                id: "about-author",
                title: loc("关于作者"),
                breadcrumb: aboutCrumb,
                iconAsset: "Settings-author",
                keywords: ["Niall Young", "联系与反馈", "邮箱", "GitHub", "X", "author", "contact"],
                destination: .tab(.about, highlightID: "about-author")
            ),
        ]

        return items
    }
}
