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

/// Builds and queries the global Settings search index across sidebar pages, extension modules,
/// subpages, commands, aliases, shortcuts, and settings fields (with Chinese, English, and Pinyin matching).
@MainActor
enum SettingsSearchIndex {
    static var appHotKeyKeywords: [String] {
        [L10n.text("应用启动与切换快捷键"), L10n.text("应用快捷键行为"), L10n.text("切换显隐"),
         L10n.text("始终唤出窗口"), L10n.text("选择其他位置应用…"),
         "应用快捷键", "应用热键", "启动应用", "切换应用", "⌘1", "App Hotkey", "App Shortcut", "Launch App", "Switch App",
         "應用程式快捷鍵", "啟動應用程式", "切換應用程式", "アプリのショートカット", "アプリを起動", "アプリを切り替え",
         "앱 단축키", "앱 실행", "앱 전환", "atajo de aplicación", "abrir aplicación", "cambiar de aplicación",
         "raccourci d’application", "ouvrir une application", "changer d’application",
         "atalho de aplicativo", "abrir aplicativo", "alternar aplicativo"]
    }

    static func search(_ query: String, app: AppModel, plugins: [InstalledPlugin] = []) -> [SettingsSearchItem] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var items = buildItems(app: app)
        for plugin in plugins {
            let hasPage = plugin.manifest.apiVersion == 4
            if hasPage {
                func addRow(_ key: String, title: String, keywords: [String] = [], reveal: String? = nil) {
                    let id = "plugin-field/" + plugin.id + "/" + key
                    items.append(SettingsSearchItem(id: id, title: title, breadcrumb: plugin.manifest.name,
                        iconAsset: SettingsTab.extensions.iconAsset, keywords: keywords,
                        destination: .pluginSettings(id: plugin.id, title: plugin.manifest.name, highlightID: reveal.map { "plugin-field/" + plugin.id + "/" + $0 } ?? id)))
                }
                for field in plugin.manifest.configuration ?? [] {
                    let prerequisite = field.visibleWhen.flatMap { plugin.configuration[$0]?.boolValue == true ? nil : $0 }
                    addRow(field.key, title: field.label, reveal: prerequisite)
                }
                for command in plugin.manifest.commands ?? [] {
                    let shortcut = app.preferences.pluginHotKeys[plugin.id + "/" + command.name]?.label
                    let keyword = plugin.configuration["$keyword." + command.name]?.stringValue ?? command.keyword
                    addRow("cmd-" + command.name, title: command.title,
                           keywords: [command.subtitle, keyword, shortcut].compactMap { $0 })
                }
            }
            guard PluginSettingsSearch.matches(plugin, query: term) else { continue }
            items.append(SettingsSearchItem(
                id: "plugin-" + plugin.id, title: plugin.manifest.name,
                breadcrumb: SettingsTab.extensions.title,
                iconAsset: SettingsTab.extensions.iconAsset, keywords: [term],
                destination: hasPage ? .pluginSettings(id: plugin.id, title: plugin.manifest.name)
                                     : .tab(.extensions, highlightID: "plugin-" + plugin.id)
            ))
        }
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

    static func buildItems(app: AppModel) -> [SettingsSearchItem] {
        var items: [SettingsSearchItem] = []

        let scripts = SettingsTab.scriptCommands
        items.append(SettingsSearchItem(id: "script-commands", title: scripts.title,
            breadcrumb: SettingsSidebarGroup.launcher.title, iconAsset: scripts.iconAsset,
            keywords: ["Script Commands", L10n.text("别名"), "alias", "Raycast", "shell", "python", L10n.text("导入脚本…"), L10n.text("新建快捷脚本")],
            destination: .tab(.scriptCommands)))
        for item in app.scriptCommands {
            let id = item.id.uuidString
            items.append(SettingsSearchItem(id: "script-" + id, title: item.title, breadcrumb: scripts.title,
                iconAsset: MingCute.assets[ScriptLauncherDomain.listGlyph]!, keywords: [app.preferences.scriptAlias(for: id) ?? "", app.preferences.scriptHotKeys[id]?.label ?? ""],
                destination: .tab(.scriptCommands, highlightID: "script-" + id)))
        }

        items.append(SettingsSearchItem(id: "script-import", title: L10n.text("导入脚本…"), breadcrumb: scripts.title,
            iconAsset: scripts.iconAsset, keywords: ["script"], destination: .tab(.scriptCommands, highlightID: "script-import")))

        // MARK: General
        let generalCrumb = SettingsTab.general.title
        items += [
            SettingsSearchItem(
                id: "general-launch",
                title: loc("登录时启动"),
                breadcrumb: generalCrumb,
                iconAsset: SettingsTab.general.iconAsset,
                keywords: ["启动", "launch", "login"],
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
            SettingsSearchItem(
                id: "usage",
                title: SettingsTab.usage.title,
                breadcrumb: SettingsSidebarGroup.system.title,
                iconAsset: SettingsTab.usage.iconAsset,
                keywords: [loc("使用统计"), loc("每日使用量"), loc("活跃天数"), loc("AI 提问次数"), loc("启动器呼出次数"), "热力图", "usage", "statistics", "heatmap"],
                destination: .tab(.usage)
            ),
            SettingsSearchItem(
                id: "general-backup",
                title: SettingsTab.backup.title,
                breadcrumb: SettingsSidebarGroup.system.title,
                iconAsset: SettingsTab.backup.iconAsset,
                keywords: [loc("保存"), loc("恢复"), "导出配置", "导入配置", "配置备份", "导出备份", "导入备份", "备份", "恢复", "迁移", "JSON", "export", "import", "backup", "restore"],
                destination: .tab(.backup, highlightID: "general-backup")
            ),
            SettingsSearchItem(
                id: "backup-raycast",
                title: loc("从 Raycast 导入"),
                breadcrumb: SettingsTab.backup.title,
                iconAsset: SettingsTab.backup.iconAsset,
                keywords: ["Raycast", "从 Raycast 导入", ".rayconfig", "rayconfig", "JSON"],
                destination: .tab(.backup, highlightID: "backup-raycast")
            ),
            SettingsSearchItem(
                id: "icloud-sync",
                title: loc("启用 iCloud 同步"),
                breadcrumb: SettingsSidebarGroup.core.title,
                iconAsset: SettingsTab.iCloudSync.iconAsset,
                keywords: [SettingsTab.iCloudSync.title, "Enable iCloud Sync", "iCloud", "云同步", "同步", "sync", "多设备", "CloudKit"],
                destination: .tab(.iCloudSync, highlightID: "icloud-sync")
            ),
        ]

        for (id, key, terms) in [
            ("general-launcher-input-source", "启动器输入法", ["输入法", "输入源", "英文", "ABC", "IME", "input source", "input method", "launcher"]),
            ("general-pop-to-root", "自动返回首页", ["返回首页", "重置", "保留状态", "失焦", "pop to root", "reset", "launcher"]),
            ("general-dock", "在 Dock 栏显示", ["Dock"]),
            ("general-menu-bar", "显示菜单栏图标", ["菜单栏", "menu bar", "menubar"]),
            ("general-brand", "品牌色", ["外观", "brand", "color"])
        ] {
            items.append(SettingsSearchItem(id: id, title: loc(key), breadcrumb: generalCrumb,
                                            iconAsset: SettingsTab.general.iconAsset, keywords: terms,
                                            destination: .tab(.general, highlightID: id)))
        }

        // MARK: Feature pages and plugins (declaratively contributed by each extension descriptor)
        items += SettingsExtensionRegistry.searchItems(app: app, hubBreadcrumb: SettingsTab.extensions.title)

        for tab in [SettingsTab.apps, .shortcutAliases, .calculator, .contacts] {
            let group = tab == .calculator || tab == .contacts ? SettingsSidebarGroup.features : .launcher
            items.append(SettingsSearchItem(
                id: "page-" + tab.id, title: tab.title, breadcrumb: group.title,
                iconAsset: tab.iconAsset, keywords: [tab.id, tab == .apps || tab == .shortcutAliases ? "别名 aliases" : tab.title]
                    + (tab == .apps ? appHotKeyKeywords : []),
                destination: .tab(tab)
            ))
        }

        let aliasPaths = Set(app.preferences.aliases.filter { $0.kind == "app" }.map(\.target))
        for (path, key) in app.preferences.applicationHotKeys where !aliasPaths.contains(path) {
            items.append(SettingsSearchItem(
                id: "app-hotkey-" + path, title: AliasDraft.displayName(kind: "app", target: path),
                breadcrumb: SettingsTab.apps.title, iconAsset: SettingsTab.apps.iconAsset,
                keywords: [path, key.label, key.label.replacingOccurrences(of: " ", with: "")],
                destination: .applicationHotKey(path)
            ))
        }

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
            id: "hotkey-global-menuSearch",
            title: loc("搜索应用菜单"),
            breadcrumb: "\(shortcutCrumb) › \(loc("全局快捷键"))",
            iconAsset: SettingsTab.shortcuts.iconAsset,
            keywords: [app.preferences.menuSearchHotKey?.label ?? "", "菜单", "应用菜单", "菜单栏", "menu", "menu search", "hotkey", "shortcut"].filter { !$0.isEmpty },
            destination: .tab(.shortcuts, highlightID: "hotkey-global-menuSearch")
        ))
        for panel in PanelCommand.tools {
            // These shortcuts are indexed alongside their command keywords.
            if PanelCommand.snippetCommands.contains(panel) { continue }
            let tab: SettingsTab
            let destination: SettingsDestination
            switch panel {
            case .notepad:
                tab = .notepad
                destination = .extensionModule(.notepad, highlightID: panel.highlightID)
            case .windowManagement:
                tab = .windows
                destination = .extensionModule(.windows, highlightID: panel.highlightID)
            case .systemActions:
                tab = .systemActions
                destination = .extensionModule(.systemActions, highlightID: panel.highlightID)
            case .systemSettings:
                tab = .systemSettings
                destination = .extensionModule(.systemSettings, highlightID: panel.highlightID)
            case .plugins:
                tab = .extensions
                destination = .extensionModule(.plugins, highlightID: panel.highlightID)
            default:
                tab = .calculator
                destination = .tab(tab, highlightID: panel.highlightID)
            }
            let group: SettingsSidebarGroup = tab == .systemSettings || tab == .systemActions
                ? .launcher : (tab == .extensions ? .system : .features)
            items.append(SettingsSearchItem(
                id: panel.highlightID,
                title: panel.localizedTitle,
                breadcrumb: "\(group.title) › \(tab.title)",
                iconAsset: tab.iconAsset,
                keywords: [panel.hotKey(in: app.preferences)?.label ?? "", panel == .notepad ? "notepad" : panel.filter.title, tab.title, "快捷键", "hotkey", "shortcut"].filter { !$0.isEmpty },
                destination: destination
            ))
        }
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

        // MARK: Settings page commands
        items.append(SettingsSearchItem(
            id: "settings-pages", title: SettingsTab.settingsPages.title,
            breadcrumb: SettingsSidebarGroup.launcher.title, iconAsset: SettingsTab.settingsPages.iconAsset,
            keywords: ["settings", "hotkey", "alias", "快捷键", "别名", "设置入口"],
            destination: .tab(.settingsPages)
        ))

        // MARK: Model
        items.append(SettingsSearchItem(
            id: "quick-actions", title: SettingsTab.quickActions.title,
            breadcrumb: SettingsSidebarGroup.intelligence.title, iconAsset: SettingsTab.quickActions.iconAsset,
            keywords: ["AI", "quick actions", "提示词"] + app.preferences.quickActions.actions.map(\.title),
            destination: .tab(.quickActions)
        ))
        items.append(SettingsSearchItem(
            id: "ai-capabilities", title: SettingsTab.aiCapabilities.title,
            breadcrumb: SettingsSidebarGroup.intelligence.title, iconAsset: SettingsTab.aiCapabilities.iconAsset,
            keywords: ["AI", "skill", "skills", "SKILL.md", loc("技能目录"), loc("添加技能目录"), loc("已发现的技能")],
            destination: .tab(.aiCapabilities)
        ))
        items.append(SettingsSearchItem(
            id: "agent-instructions", title: loc("自定义提示词"), breadcrumb: SettingsTab.agent.title,
            iconAsset: SettingsTab.agent.iconAsset, keywords: ["custom instructions", "prompt"],
            destination: .tab(.agent, highlightID: "agent-instructions")
        ))
        items.append(SettingsSearchItem(
            id: "skill-directories", title: loc("技能目录"), breadcrumb: SettingsTab.aiCapabilities.title,
            iconAsset: SettingsTab.aiCapabilities.iconAsset, keywords: [loc("添加技能目录"), "skill directories"],
            destination: .tab(.aiCapabilities, highlightID: "skill-directories")
        ))
        let modelCrumb = SettingsTab.model.title
        items.append(SettingsSearchItem(
            id: "model-local", title: loc("本机 AI"), breadcrumb: modelCrumb,
            iconAsset: SettingsTab.model.iconAsset,
            keywords: ["Codex", "Claude Code", "Cursor", "OpenCode", "Antigravity", "agy", "反重力"],
            destination: .tab(.model, highlightID: "model-local")
        ))
        items.append(SettingsSearchItem(
            id: "model-config",
            title: loc("已配置供应商"),
            breadcrumb: modelCrumb,
            iconAsset: SettingsTab.model.iconAsset,
            keywords: ["API Key", "模型能力", "供应商", "model", "provider", "openai", "claude", "gemini", "deepseek"],
            destination: .tab(.model, highlightID: "model-config")
        ))

        items.append(SettingsSearchItem(
            id: "voice-input", title: SettingsTab.voiceInput.title,
            breadcrumb: SettingsSidebarGroup.intelligence.title, iconAsset: SettingsTab.voiceInput.iconAsset,
            keywords: [loc("语音光效"), loc("语音识别模型"), loc("火山引擎（豆包语音）"), "voice", "speech",
                       "ASR", "dictation", "Whisper", "Groq", "SiliconFlow", "麦克风", "听写"] + VoiceGlowStyle.allCases.map(\.title),
            destination: .tab(.voiceInput)
        ))

        // MARK: Agent
        let agentCrumb = SettingsTab.agent.title
        items += [
            SettingsSearchItem(
                id: "agent-reply-notifications",
                title: loc("AI 回复完成时通知我"),
                breadcrumb: agentCrumb,
                iconAsset: SettingsTab.agent.iconAsset,
                keywords: ["AI 对话", "系统通知", "提醒", "notification", "reply", "alert"],
                destination: .tab(.agent, highlightID: "agent-reply-notifications")
            ),
            SettingsSearchItem(
                id: "agent-avatar",
                title: loc("Asky 的伙伴"),
                breadcrumb: agentCrumb,
                iconAsset: SettingsTab.agent.iconAsset,
                keywords: ["头像", "伙伴", "添加伙伴", loc("添加伙伴"), "avatar", "companion"],
                destination: .tab(.agent, highlightID: "agent-avatar")
            ),
            SettingsSearchItem(
                id: "agent-soul",
                title: loc("人设"),
                breadcrumb: agentCrumb,
                iconAsset: SettingsTab.agent.iconAsset,
                keywords: ["人设", "个性化", "提示词", "SOUL.md", "persona", "prompt"],
                destination: .agent(.soul)
            ),
            SettingsSearchItem(
                id: "agent-memory",
                title: loc("记忆"),
                breadcrumb: agentCrumb,
                iconAsset: SettingsTab.agent.iconAsset,
                keywords: ["记忆", "MEMORY.md", "memory", "长期记忆"],
                destination: .agent(.memory)
            ),
            SettingsSearchItem(
                id: "agent-memory-enabled",
                title: loc("开启记忆"),
                breadcrumb: agentCrumb,
                iconAsset: SettingsTab.agent.iconAsset,
                keywords: ["记忆", "memory"],
                destination: .tab(.agent, highlightID: "agent-memory-enabled")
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
                breadcrumb: dataCrumb,
                iconAsset: SettingsTab.dataAndMCP.iconAsset,
                keywords: ["日历", "提醒事项", "备忘录", "通讯录", "Chrome", "联网搜索", "主动提醒", "短信", "iMessage", "sources"],
                destination: .dataAndMCP(.sources)
            ),
            SettingsSearchItem(
                id: "sources-notes-folders",
                title: loc("授权的备忘录文件夹"),
                breadcrumb: dataCrumb,
                iconAsset: SettingsTab.dataAndMCP.iconAsset,
                keywords: ["备忘录", "notes", "folder"],
                destination: .dataAndMCP(.sources, route: .notesFolders)
            ),
            SettingsSearchItem(
                id: "mcp-instances",
                title: loc("外部 MCP 服务"),
                breadcrumb: SettingsTab.mcp.title,
                iconAsset: "Settings-mcp",
                keywords: ["MCP", "添加 MCP 服务", "工具", "本地", "远程", "stdio", "SSE", "HTTP", "client"],
                destination: .dataAndMCP(.mcp)
            ),
            SettingsSearchItem(
                id: "asky-mcp",
                title: loc("Asky MCP"),
                breadcrumb: SettingsTab.mcp.title,
                iconAsset: "Settings-mcp",
                keywords: ["MCP", "实例", "本地连接", "连接应用", "Claude", "Cursor", "Codex", "bridge"],
                destination: .dataAndMCP(.mcp, route: .askyMCP)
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
                destination: .tab(.about, highlightID: "about-updates")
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

        // A breadcrumb match can fall outside the first 24 results. Every sidebar
        // title needs an exact match, including pages with only field-level entries.
        for group in SettingsSidebarGroup.allCases {
            for tab in group.tabs where !items.contains(where: { $0.title == tab.title && $0.iconAsset == tab.iconAsset }) {
                items.append(SettingsSearchItem(id: "sidebar-" + tab.id, title: tab.title, breadcrumb: group.title,
                                                iconAsset: tab.iconAsset, keywords: [tab.id], destination: .tab(tab)))
            }
        }
        return items
    }
}
