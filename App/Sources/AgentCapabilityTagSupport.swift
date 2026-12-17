import AppKit
import Contracts
import LocalStore
import SwiftUI
import Theme
import ToolService

/// Payload passed when jumping from a Launcher scope or item to the AI chat window.
struct AgentDraftHandoff: Equatable, Sendable {
    var prompt: String
    var capabilityTags: [MessageCapabilityTag]

    init(prompt: String = "", capabilityTags: [MessageCapabilityTag] = []) {
        self.prompt = prompt
        self.capabilityTags = capabilityTags
    }
}

/// One selectable `@` capability entry offered in the chat composer.
struct AgentCapabilityOption: Identifiable, Equatable, Sendable {
    var id: String
    var source: DataSourceID
    var title: String
    var subtitle: String
    var aliases: [String]
    var pluginID: String?

    func makeTag(contextTitle: String? = nil, contextPayload: String? = nil) -> MessageCapabilityTag {
        MessageCapabilityTag(
            id: id,
            source: source,
            title: title,
            pluginID: pluginID,
            contextTitle: contextTitle,
            contextPayload: contextPayload
        )
    }

    func matches(query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return true }
        if title.localizedStandardContains(q) || subtitle.localizedStandardContains(q) {
            return true
        }
        if aliases.contains(where: { $0.localizedStandardContains(q) }) {
            return true
        }
        if PinyinMatcher.matches(q, in: title) {
            return true
        }
        return false
    }
}

/// Separate mentions share the Chrome permission and keep distinct IDs in saved messages.
enum ChromeCapability: String, CaseIterable {
    case tabs = "source:chrome:tabs"
    case bookmarks = "source:chrome:bookmarks"

    var option: AgentCapabilityOption {
        switch self {
        case .tabs:
            AgentCapabilityOption(id: rawValue, source: .chrome,
                title: NSLocalizedString("Chrome 标签页", comment: ""),
                subtitle: NSLocalizedString("搜索开启的标签页", comment: ""),
                aliases: ["chrome", "tab", "tabs", "标签", "浏览器", "网页"], pluginID: nil)
        case .bookmarks:
            AgentCapabilityOption(id: rawValue, source: .chrome,
                title: NSLocalizedString("书签", comment: ""),
                subtitle: NSLocalizedString("搜索书签", comment: ""),
                aliases: ["bm", "bookmark", "bookmarks", "书签"], pluginID: nil)
        }
    }

    var toolPrefixHint: String {
        switch self {
        case .tabs: "chrome_list_tabs, chrome_activate_tab, chrome_open_url"
        case .bookmarks: "chrome_search_bookmarks, chrome_open_url"
        }
    }
}

enum AgentCapabilityCatalog {
    static func commandIcon(for source: DataSourceID) -> LauncherFunctionIcon.Kind? {
        switch source {
        case .snippets: .snippets
        case .askySettings: .calculator
        case .quicklinks: .quickLinks
        case .windowManagement: .windowManagement
        case .systemActions: .systemActions
        case .clipboard: .clipboard
        case .memory: .ai
        case .web: .link
        case .plugins: .plugin
        default: nil
        }
    }

    static func tag(
        for source: DataSourceID,
        contextTitle: String? = nil,
        contextPayload: String? = nil
    ) -> MessageCapabilityTag {
        let descriptor = descriptor(for: source)
        return MessageCapabilityTag(
            id: "source:\(source.rawValue)",
            source: source,
            title: descriptor.title,
            contextTitle: contextTitle,
            contextPayload: contextPayload
        )
    }

    static func descriptor(for source: DataSourceID) -> (title: String, subtitle: String, aliases: [String], toolPrefixHint: String) {
        switch source {
        case .snippets:
            return (
                NSLocalizedString("文本片段", comment: ""),
                NSLocalizedString("查询、展开、创建或修改本机文本片段", comment: ""),
                ["sn", "snippet", "snippets", "片段", "模板"],
                "snippets_search, snippets_create, snippets_update, snippets_delete"
            )
        case .chrome:
            return (
                NSLocalizedString("Chrome 标签与书签", comment: ""),
                NSLocalizedString("搜索书签、打开网页或切换 Chrome 标签页", comment: ""),
                ["bm", "bookmark", "bookmarks", "chrome", "tab", "tabs", "书签", "浏览器", "网页"],
                "chrome_search_bookmarks, chrome_open_url, chrome_list_tabs, chrome_activate_tab"
            )
        case .askySettings:
            return (
                NSLocalizedString("设置与计算换算", comment: ""),
                NSLocalizedString("查询当前快捷键、配置、换算单位与实时计算汇率", comment: ""),
                ["settings", "config", "calc", "math", "unit", "fx", "设置", "单位", "换算", "计算", "汇率", "快捷键"],
                "asky_inspect_settings, calculator_evaluate"
            )
        case .clipboard:
            return (
                NSLocalizedString("剪贴板历史", comment: ""),
                NSLocalizedString("检索近期复制的文本、链接、邮箱或写入剪贴板", comment: ""),
                ["cb", "clipboard", "pasteboard", "剪贴板", "复制"],
                "clipboard_search, clipboard_copy"
            )
        case .quicklinks:
            return (
                NSLocalizedString("快速链接", comment: ""),
                NSLocalizedString("查询并带参数打开自定义 Quicklinks", comment: ""),
                ["ql", "quicklink", "quicklinks", "链接"],
                "quicklinks_list, quicklinks_open"
            )
        case .windowManagement:
            return (
                NSLocalizedString("窗口管理", comment: ""),
                NSLocalizedString("列出打开的窗口、执行分屏或恢复多窗口场景", comment: ""),
                ["wm", "sw", "window", "windows", "room", "rooms", "窗口", "分屏", "场景"],
                "window_list, window_tile, window_restore_room"
            )
        case .systemActions:
            return (
                NSLocalizedString("系统动作", comment: ""),
                NSLocalizedString("查询或切换深色模式、防休眠、静音等系统动作", comment: ""),
                ["sa", "system", "actions", "系统", "深色", "锁屏"],
                "system_actions_list, system_actions_toggle, system_actions_confirm_run"
            )
        case .calendar:
            return (
                NSLocalizedString("日历", comment: ""),
                NSLocalizedString("查询、创建或更新日历日程", comment: ""),
                ["calendar", "event", "日历", "日程"],
                "calendar_list_calendars, calendar_search_events, calendar_create_event, calendar_update_event, calendar_delete_event"
            )
        case .reminders:
            return (
                NSLocalizedString("提醒事项", comment: ""),
                NSLocalizedString("查看或新建待办提醒事项", comment: ""),
                ["reminder", "reminders", "todo", "提醒", "待办"],
                "reminders_list, reminders_create"
            )
        case .notes:
            return (
                NSLocalizedString("备忘录", comment: ""),
                NSLocalizedString("在授权的备忘录文件夹中检索、读取或新建笔记", comment: ""),
                ["note", "notes", "备忘录", "笔记"],
                "notes_list_folders, notes_search, notes_read, notes_create, notes_append"
            )
        case .contacts:
            return (
                NSLocalizedString("通讯录", comment: ""),
                NSLocalizedString("查找联系人或准备信息草稿", comment: ""),
                ["contact", "contacts", "通讯录", "联系人"],
                "contacts_search, messages_prepare_draft"
            )
        case .shortcuts:
            return (
                NSLocalizedString("快捷指令", comment: ""),
                NSLocalizedString("列出并运行 Apple 快捷指令", comment: ""),
                ["sc", "shortcut", "shortcuts", "快捷指令"],
                "shortcuts_list, shortcuts_run"
            )
        case .maps:
            return (
                NSLocalizedString("路线时间", comment: ""),
                NSLocalizedString("搜索地点与路线耗时", comment: ""),
                ["map", "maps", "route", "地图", "路线"],
                "maps_search_places, maps_routes"
            )
        case .memory:
            return (
                NSLocalizedString("个人记忆", comment: ""),
                NSLocalizedString("检索或更新本地个人记忆", comment: ""),
                ["memory", "记忆"],
                "memory_read, memory_search, memory_save, memory_correct, memory_forget"
            )
        case .web:
            return (
                NSLocalizedString("联网搜索", comment: ""),
                NSLocalizedString("检索公开网页与读取页面详情", comment: ""),
                ["web", "search", "联网", "网页搜索"],
                "web_search, web_read_page"
            )
        case .messages:
            return (
                NSLocalizedString("信息", comment: ""),
                NSLocalizedString("读取授权范围内的近期短信与 iMessage", comment: ""),
                ["sms", "imessage", "messages", "短信", "信息"],
                "messages_search, messages_prepare_draft"
            )
        case .plugins:
            return (
                NSLocalizedString("插件", comment: ""),
                NSLocalizedString("调用已启用的 AI 扩展插件", comment: ""),
                ["plugin", "plugins", "插件"],
                "plugin_*"
            )
        case .terminal:
            return (
                NSLocalizedString("终端", comment: ""),
                NSLocalizedString("终端命令参考", comment: ""),
                ["terminal", "shell", "终端"],
                ""
            )
        }
    }

    static let mentionOrder: [DataSourceID] = [
        .snippets, .chrome, .askySettings, .clipboard, .quicklinks,
        .windowManagement, .systemActions, .calendar, .reminders,
        .notes, .contacts, .shortcuts, .maps, .memory, .web, .messages
    ]

    static func availableOptions(
        enabledSources: Set<DataSourceID>,
        webSearchEnabled: Bool,
        advisorReadsMessages: Bool,
        systemPlugins: SystemPluginState,
        aiPlugins: [InstalledPlugin]
    ) -> [AgentCapabilityOption] {
        var active = enabledSources
        if webSearchEnabled { active.insert(.web) }
        if !advisorReadsMessages { active.remove(.messages) }
        if !systemPlugins.active(.snippets) { active.remove(.snippets) }
        if !systemPlugins.active(.windows) { active.remove(.windowManagement) }
        if !systemPlugins.active(.systemActions) { active.remove(.systemActions) }

        var options: [AgentCapabilityOption] = []
        for source in mentionOrder where active.contains(source) {
            if source == .chrome {
                options += ChromeCapability.allCases.map(\.option)
                continue
            }
            let desc = descriptor(for: source)
            options.append(AgentCapabilityOption(
                id: "source:\(source.rawValue)",
                source: source,
                title: desc.title,
                subtitle: desc.subtitle,
                aliases: desc.aliases + [source.rawValue],
                pluginID: nil
            ))
        }
        for plugin in aiPlugins where plugin.enabled && plugin.manifest.apiVersion != 3 {
            let firstVisibleTool = plugin.manifest.tools.first { $0.agentVisible != false }
            guard let firstVisibleTool else { continue }
            options.append(AgentCapabilityOption(
                id: "plugin:\(plugin.id)",
                source: .plugins,
                title: plugin.manifest.name,
                subtitle: firstVisibleTool.description.isEmpty ? NSLocalizedString("调用已启用的 AI 扩展插件", comment: "") : firstVisibleTool.description,
                aliases: [plugin.id, plugin.manifest.name],
                pluginID: plugin.id
            ))
        }
        return options
    }

    static func contextGuidance(
        for tags: [MessageCapabilityTag],
        activeSources: Set<DataSourceID>
    ) -> String {
        var lines: [String] = [
            "用户在本轮消息中显式挂载了以下功能标签（类似 @扩展 聚焦）。请优先使用对应能力工具查询或执行，并在拿到确切信息后直接给出方便复制或操作的结果，无需让用户自行去设置页翻找："
        ]
        for tag in tags {
            if let pluginID = tag.pluginID {
                lines.append("- @\(tag.title)（插件 ID: \(pluginID)，优先使用 plugin_\(pluginID)__* 工具，必要时先调用 \(PluginManager.guidanceReadToolName)）")
            } else {
                let tools = ChromeCapability(rawValue: tag.id)?.toolPrefixHint ?? descriptor(for: tag.source).toolPrefixHint
                let enabled = activeSources.contains(tag.source)
                if enabled {
                    lines.append("- @\(tag.title)（优先调用工具：\(tools)）")
                } else {
                    lines.append("- @\(tag.title)（注意：该数据源当前未在「设置 › 数据来源」或「设置 › 插件」中启用；若下方无附带条目内容且工具不可用，请提示用户前往「设置 › 数据来源」开启「\(tag.title)」）")
                }
            }
            if let payload = tag.contextPayload?.trimmingCharacters(in: .whitespacesAndNewlines), !payload.isEmpty {
                lines.append("  关联上下文（\(tag.contextTitle ?? tag.title)）：\n  \(payload)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Matches the token ending at the caret, leaving the rest of the draft untouched.
struct ComposerMentionMatch: Equatable, Sendable {
    var query: String
    var replacementRange: Range<String.Index>

    static func detect(in text: String, selection: NSRange? = nil, explicitStart: Int? = nil) -> ComposerMentionMatch? {
        let end: String.Index
        if let selection {
            guard selection.length == 0, let range = Range(selection, in: text) else { return nil }
            end = range.lowerBound
        } else {
            end = text.endIndex
        }
        guard let atIndex = text[..<end].suffix(33).lastIndex(of: "@") else { return nil }
        let query = text[text.index(after: atIndex)..<end]
        guard !query.contains(where: \.isWhitespace) else { return nil }
        // An explicit menu action is intentional even immediately after an ASCII word.
        if atIndex > text.startIndex, explicitStart != atIndex.utf16Offset(in: text) {
            let prev = text[text.index(before: atIndex)]
            if prev.isASCII && (prev.isLetter || prev.isNumber || "._-+%".contains(prev)) {
                return nil
            }
        }
        return ComposerMentionMatch(query: String(query), replacementRange: atIndex..<end)
    }
}

// MARK: - Composer & Sent Message Capability Tag Views

extension EnvironmentValues {
    @Entry var sentCapabilities: [String: SentCapabilityBadge] = [:]
    @Entry var capabilityPluginIcons: [String: NSImage] = [:]
}

struct CapabilityLogo: View {
    let tag: MessageCapabilityTag
    let size: CGFloat
    @Environment(\.capabilityPluginIcons) private var pluginIcons

    private var command: LauncherFunctionIcon.Kind? {
        if tag.source == .snippets { return .snippetAsk }
        if tag.source == .chrome {
            return tag.id == ChromeCapability.bookmarks.rawValue ? .bookmark : nil
        }
        return AgentCapabilityCatalog.commandIcon(for: tag.source)
    }

    @ViewBuilder private func commandLogo(_ kind: LauncherFunctionIcon.Kind) -> some View {
        // These two exports have a 37 px tile centered half a pixel high on a 40 px canvas.
        let inset = tag.source == .windowManagement || tag.source == .systemActions
        let tile = inset ? LauncherIconTile.size * 37 / 40 : LauncherIconTile.size
        LauncherFunctionIcon(kind: kind)
            .scaleEffect(size / tile)
            .offset(y: inset ? size * 0.5 / 37 : 0)
    }

    var body: some View {
        Group {
            if let pluginID = tag.pluginID, let image = pluginIcons[pluginID] {
                Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
            } else if let command {
                commandLogo(command)
            } else if let image = ToolService.dataSourceApplicationIcon(tag.source) {
                // Fit the colored Chrome disc, not its white surround. Other native
                // icons use the full macOS tile on ToolService's 96 px canvas.
                let chrome = tag.source == .chrome
                Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
                    .scaleEffect(96 / (chrome ? 62 : 78))
                    .clipShape(LauncherIconClip(radius: chrome ? size / 2 : size / 4))
            } else if tag.source == .chrome {
                commandLogo(.tabs)
            } else {
                DataSourceIcon(source: tag.source)
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .accessibilityHidden(true)
    }
}

struct ComposerCapabilityTagChip: View {
    let tag: MessageCapabilityTag
    let onRemove: () -> Void
    var hovering = false
    var pluginIcons: [String: NSImage] = [:]

    static let height: CGFloat = 22
    private static let labelFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    static func width(for tag: MessageCapabilityTag) -> CGFloat {
        let textWidth = ceil((tag.badgeText as NSString).size(withAttributes: [.font: labelFont]).width)
        return min(196, max(58, textWidth + 34))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 4) {
            CapabilityLogo(tag: tag, size: 16)
            Text(tag.badgeText)
                .font(Font(Self.labelFont))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask {
                    if hovering {
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 12)
                            Color.clear.frame(width: 14)
                        }
                    } else {
                        Color.black
                    }
                }
        }
        .padding(.leading, 5)
        .padding(.trailing, 7)
        .frame(width: Self.width(for: tag), height: Self.height)
        .background(shape.fill(ThemeColor.kBackgroundNeutral))
        .overlay(alignment: .trailing) {
            Button(action: onRemove) {
                Image(mingCute: "xmark", size: 10)
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .frame(width: 20, height: Self.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
            .accessibilityLabel(NSLocalizedString("移除能力标签", comment: ""))
        }
        .contentShape(shape)
        .environment(\.capabilityPluginIcons, pluginIcons)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tag.badgeText)
        .accessibilityAction(named: Text(NSLocalizedString("移除能力标签", comment: "")), onRemove)
        .actionArrowCursor()
    }
}

/// Keep positions in the Markdown source until each paragraph has been parsed. Only the
/// display string gets markers, so neither prompts nor stored text contain placeholders.
struct SentCapabilityText {
    let markdown: String
    let badges: [String: SentCapabilityBadge]

    init(text: String, tags: [MessageCapabilityTag], pluginIcons: [String: NSImage]) {
        var badges: [String: SentCapabilityBadge] = [:]
        var next = 0xE000
        markdown = Self.inserting(tags, into: text) { tag in
            while let scalar = UnicodeScalar(next), next <= 0xF8FF {
                next += 1
                let marker = String(scalar)
                guard !text.contains(marker) else { continue }
                // The render cache only needs the public label and icon, never a snippet's payload.
                var displayTag = tag
                displayTag.contextPayload = nil
                displayTag.utf16Offset = nil
                badges[marker] = SentCapabilityBadge(tag: displayTag, icon: tag.pluginID.flatMap { pluginIcons[$0] })
                return marker
            }
            return "@" + tag.badgeText
        }
        self.badges = badges
    }

    static func inserting(_ tags: [MessageCapabilityTag], into text: String,
                          label: (MessageCapabilityTag) -> String) -> String {
        guard !tags.isEmpty else { return text }
        let output = NSMutableString(string: text)
        for tag in tags.reversed() {
            let offset = tag.utf16Offset ?? 0
            let valid = (0...text.utf16.count).contains(offset)
                && Range(NSRange(location: offset, length: 0), in: text) != nil
            output.insert(label(tag), at: valid ? offset : 0)
        }
        return (output as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct SentCapabilityBadge: Hashable {
    let tag: MessageCapabilityTag
    let icon: NSImage?

    @MainActor
    func fragment(scheme: ColorScheme, contrast: ColorSchemeContrast, paragraph: NSParagraphStyle) -> NSAttributedString {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let outerSpacing: CGFloat = 3
        let badge = HStack(spacing: 4) {
            CapabilityLogo(tag: tag, size: 16)
            Text(verbatim: tag.badgeText)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .frame(height: 22)
        .background(shape.fill(SolidWindowPalette.chatBubble(scheme)))
        .overlay(shape.strokeBorder(SolidWindowPalette.cardBorder(scheme, contrast: contrast), lineWidth: 1))
        .padding(.horizontal, outerSpacing)
        .environment(\.colorScheme, scheme)
        .environment(\.capabilityPluginIcons, tag.pluginID.flatMap { id in icon.map { [id: $0] } } ?? [:])
        let renderer = ImageRenderer(content: badge)
        // Let the badge hug the truncated text instead of centering it in the full 196 pt.
        renderer.proposedSize = ProposedViewSize(width: 196 + 2 * outerSpacing, height: nil)
        renderer.scale = 2
        let label = "@" + tag.badgeText
        guard let image = renderer.nsImage else { return NSAttributedString(string: label) }
        image.accessibilityDescription = label
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(origin: NSPoint(x: 0, y: -6), size: image.size)
        let fragment = NSMutableAttributedString(attachment: attachment)
        fragment.addAttributes([.chatSelectionText: label, .paragraphStyle: paragraph],
                               range: NSRange(location: 0, length: fragment.length))
        return fragment
    }
}

/// Floating `@` capability menu anchored to the chat composer.
struct ComposerCapabilityMentionMenu: View {
    let options: [AgentCapabilityOption]
    @Binding var selectedIndex: Int
    let onSelect: (AgentCapabilityOption) -> Void

    private typealias Layout = AgentMenuLayout

    static func height(for count: Int) -> CGFloat {
        let rows = CGFloat(min(count, 6))
        return rows * Layout.rowHeight + max(0, rows - 1) * Layout.rowSpacing + 2 * Layout.padding
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SettingsChoiceLayout.menuCornerRadius, style: .continuous)

        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: Layout.rowSpacing) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        Button {
                            onSelect(option)
                        } label: {
                            HStack(spacing: Layout.iconSpacing) {
                                CapabilityLogo(tag: option.makeTag(), size: Layout.iconSlotWidth)
                                Text(option.title)
                                    .font(Layout.rowFont)
                                    .foregroundStyle(ThemeColor.kText)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, Layout.rowHorizontalPadding)
                            .frame(maxWidth: .infinity, minHeight: Layout.rowHeight, alignment: .leading)
                            .background {
                                if index == selectedIndex {
                                    RoundedRectangle(cornerRadius: SettingsChoiceLayout.rowCornerRadius, style: .continuous)
                                        .fill(ThemeColor.kInteractionHover)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressless)
                        .accessibilityLabel(option.title)
                        .accessibilityHint(option.subtitle)
                        .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
                        .onHover { if $0 { selectedIndex = index } }
                        .id(option.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selectedIndex) { _, index in
                if options.indices.contains(index) { proxy.scrollTo(options[index].id) }
            }
            .onChange(of: options.map(\.id)) { _, ids in
                if let first = ids.first { proxy.scrollTo(first, anchor: .top) }
            }
        }
        .padding(Layout.padding)
        .frame(width: Layout.width, height: Self.height(for: options.count))
        .actionArrowCursor()
        .background {
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        }
        .overlay { shape.strokeBorder(ThemeColor.kBorder, lineWidth: 0.5).allowsHitTesting(false) }
        .accessibilityIdentifier("composer-capability-mention-menu")
    }
}
