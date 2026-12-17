import AppKit
import Contracts
import LocalStore
import Search
import ToolService

/// Exposes active built-in capabilities and AI plugins as Raycast-style `Ask <Module>  @<handle>`
/// ("AI 扩展" / "AI Extension") commands directly inside Launcher root search.
struct AICapabilitiesLauncherDomain: LauncherDomainHandler {
    static let targetKind = "ai-extension"

    struct Entry {
        var id: String
        var source: DataSourceID
        var pluginID: String?
        var askTitle: String
        var tagTitle: String
        var handle: String
        var aliases: [String]

        var handleDisplay: String { "@" + handle }

        func makeTag() -> MessageCapabilityTag {
            MessageCapabilityTag(
                id: id,
                source: source,
                title: tagTitle,
                pluginID: pluginID
            )
        }
    }

    static func entries(in model: LauncherModel) -> [Entry] {
        let app = model.app
        var active = app.settings.enabledSources
        if app.settings.webSearchEnabled != false { active.insert(.web) }
        if app.settings.advisorReadsMessages != true { active.remove(.messages) }
        if !app.systemPlugins.active(.snippets) { active.remove(.snippets) }
        if !app.systemPlugins.active(.windows) { active.remove(.windowManagement) }
        if !app.systemPlugins.active(.systemActions) { active.remove(.systemActions) }

        var list: [Entry] = []
        for source in AgentCapabilityCatalog.mentionOrder where active.contains(source) {
            let desc = AgentCapabilityCatalog.descriptor(for: source)
            let meta = Self.metadata(for: source)
            list.append(Entry(
                id: "source:\(source.rawValue)",
                source: source,
                pluginID: nil,
                askTitle: L10n.text(meta.askTitleKey, table: .launcher),
                tagTitle: desc.title,
                handle: meta.handle,
                aliases: desc.aliases + meta.extraAliases + [meta.handle, "@" + meta.handle]
            ))
        }

        for plugin in model.installedAIPlugins where plugin.enabled && plugin.manifest.apiVersion != 3 {
            guard plugin.manifest.tools.contains(where: { $0.agentVisible != false }) else { continue }
            let rawHandle = plugin.id.hasPrefix("asky-") ? String(plugin.id.dropFirst(5)) : plugin.id
            list.append(Entry(
                id: "plugin:\(plugin.id)",
                source: .plugins,
                pluginID: plugin.id,
                askTitle: L10n.format("询问 %@", table: .launcher, plugin.manifest.name),
                tagTitle: plugin.manifest.name,
                handle: rawHandle,
                aliases: [plugin.id, rawHandle, "@" + rawHandle, plugin.manifest.name]
            ))
        }
        return list
    }

    private static func metadata(for source: DataSourceID) -> (askTitleKey: String, handle: String, extraAliases: [String]) {
        switch source {
        case .snippets:
            return ("询问文本片段", "snippets", ["ask snippets", "snippet", "文本片段", "片段"])
        case .chrome:
            return ("询问书签与标签页", "bookmarks", ["ask bookmarks", "ask chrome", "chrome", "tabs", "书签", "标签页"])
        case .askySettings:
            return ("询问设置与计算换算", "settings", ["ask settings", "ask calculator", "calculator", "conversion", "currency", "设置", "计算", "换算", "单位", "汇率"])
        case .clipboard:
            return ("询问剪贴板历史", "clipboard", ["ask clipboard", "剪贴板"])
        case .quicklinks:
            return ("询问快速链接", "quicklinks", ["ask quicklinks", "quicklink", "快速链接"])
        case .windowManagement:
            return ("询问窗口管理", "windows", ["ask windows", "ask window management", "窗口", "分屏", "场景"])
        case .systemActions:
            return ("询问系统动作", "system-actions", ["ask system actions", "system", "系统动作"])
        case .calendar:
            return ("询问日历", "calendar", ["ask calendar", "日历", "日程"])
        case .reminders:
            return ("询问提醒事项", "reminders", ["ask reminders", "提醒事项", "待办"])
        case .notes:
            return ("询问备忘录", "notes", ["ask notes", "备忘录", "笔记"])
        case .contacts:
            return ("询问通讯录", "contacts", ["ask contacts", "通讯录", "联系人"])
        case .shortcuts:
            return ("询问快捷指令", "shortcuts", ["ask shortcuts", "快捷指令"])
        case .maps:
            return ("询问路线时间", "maps", ["ask maps", "地图", "路线"])
        case .memory:
            return ("询问个人记忆", "memory", ["ask memory", "记忆", "个人记忆"])
        case .web:
            return ("询问联网搜索", "web", ["ask web", "联网搜索", "网页"])
        case .messages:
            return ("询问信息", "messages", ["ask messages", "短信", "imessage"])
        case .plugins:
            return ("询问插件", "plugins", ["ask plugins", "插件"])
        case .terminal:
            return ("询问终端", "terminal", ["ask terminal", "终端"])
        }
    }

    func rootSearchResults(for trimmedQuery: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        guard !trimmedQuery.isEmpty else { return [] }
        let entries = Self.entries(in: model)
        guard !entries.isEmpty else { return [] }

        // 1. Explicit `@` query in root search:
        //    - `@` lists all active AI extensions
        //    - `@snipp` filters matching AI extensions
        //    - `@snippets 国邮箱的单位是什么` offers direct handoff with prompt prefilled!
        if trimmedQuery.hasPrefix("@") {
            let afterAt = String(trimmedQuery.dropFirst())
            let parts = afterAt.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            let token = parts.first.map(String.init) ?? ""
            let trailingPrompt = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

            if !trailingPrompt.isEmpty {
                let exactOrPrefix = entries.filter {
                    $0.handle.caseInsensitiveCompare(token) == .orderedSame
                        || $0.tagTitle.caseInsensitiveCompare(token) == .orderedSame
                        || $0.handle.lowercased().hasPrefix(token.lowercased())
                        || $0.aliases.contains(where: { $0.caseInsensitiveCompare(token) == .orderedSame })
                }
                return exactOrPrefix.map { entry in
                    SearchResult(
                        source: .keyword,
                        target: TargetRef(kind: Self.targetKind, identifier: entry.id),
                        title: "\(entry.askTitle)：\(trailingPrompt)",
                        subtitle: entry.handleDisplay,
                        actions: [.askAI(prompt: trailingPrompt)],
                        score: 1200
                    )
                }
            }

            let matched = entries.filter { entry in
                if token.isEmpty { return true }
                if entry.handle.localizedStandardContains(token)
                    || entry.askTitle.localizedStandardContains(token)
                    || entry.tagTitle.localizedStandardContains(token)
                    || entry.aliases.contains(where: { $0.localizedStandardContains(token) }) {
                    return true
                }
                if PinyinMatcher.matches(token, in: entry.tagTitle) || PinyinMatcher.matches(token, in: entry.askTitle) {
                    return true
                }
                return false
            }
            return matched.enumerated().map { idx, entry in
                SearchResult(
                    source: .keyword,
                    target: TargetRef(kind: Self.targetKind, identifier: entry.id),
                    title: entry.askTitle,
                    subtitle: entry.handleDisplay,
                    actions: [.open],
                    score: Double(1100 - idx)
                )
            }
        }

        // 2. Ordinary root search (e.g. `snippet`, `snipp`, `片段`, `bookmark`, `书签`, `calendar`, `设置`, `lark`):
        //    Match module/capability names, aliases, English names, and Pinyin >= 2 chars.
        guard trimmedQuery.count >= 2 || trimmedQuery.unicodeScalars.contains(where: { !$0.isASCII }) else {
            return []
        }
        let lower = trimmedQuery.lowercased()
        var results: [SearchResult] = []
        for entry in entries {
            var matched = false
            var score: Double = 98
            if entry.handle.caseInsensitiveCompare(trimmedQuery) == .orderedSame
                || entry.tagTitle.caseInsensitiveCompare(trimmedQuery) == .orderedSame
                || entry.askTitle.caseInsensitiveCompare(trimmedQuery) == .orderedSame {
                matched = true
                score = 105
            } else if (lower.count >= 3 && entry.handle.lowercased().hasPrefix(lower))
                || entry.askTitle.localizedStandardContains(trimmedQuery)
                || entry.tagTitle.localizedStandardContains(trimmedQuery)
                || entry.aliases.contains(where: {
                    $0.caseInsensitiveCompare(trimmedQuery) == .orderedSame
                        || (lower.count >= 3 && $0.lowercased().hasPrefix(lower))
                        || (!trimmedQuery.allSatisfy(\.isASCII) && $0.localizedStandardContains(trimmedQuery))
                }) {
                matched = true
            } else if let pinyinQuery {
                if let cand = PinyinCandidate(entry.tagTitle),
                   PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: cand) {
                    matched = true
                } else if let askCand = PinyinCandidate(entry.askTitle),
                          PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: askCand) {
                    matched = true
                }
            }
            guard matched else { continue }
            results.append(SearchResult(
                source: .keyword,
                target: TargetRef(kind: Self.targetKind, identifier: entry.id),
                title: entry.askTitle,
                subtitle: entry.handleDisplay,
                actions: [.open],
                score: score
            ))
        }
        return results
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard result.target.kind == Self.targetKind else { return false }
        guard let entry = Self.entries(in: model).first(where: { $0.id == result.target.identifier }) else {
            return false
        }
        let prompt: String
        if case .askAI(let inlinePrompt) = action {
            prompt = inlinePrompt
        } else {
            prompt = ""
        }
        model.submitScopedAskAI(prompt: prompt, tag: entry.makeTag())
        return true
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard result.target.kind == Self.targetKind else { return nil }
        return LauncherAction(
            title: "询问 AI",
            icon: "sparkles",
            shortcut: model.actionPreferences.shortcut(.execute).label,
            kind: .result(action),
            table: .launcher
        )
    }

    static func isExplicitAIQuery(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("@") || trimmed.hasPrefix("ask ") || trimmed.hasPrefix("询问")
    }

    /// Finds the index of the natural local sibling row in `results` that an `ai-extension` row
    /// should sit immediately underneath (and share a section with), matching Raycast's layout
    /// across Snippets, Bookmarks, Clipboard, Quicklinks, Shortcuts, Windows, System Actions,
    /// Calculator/Conversions, System Apps, and Plugins.
    static func anchorIndex(for aiExtensionID: String, in results: [SearchResult]) -> Int? {
        func firstSearchCommand(_ ids: Set<String>) -> Int? {
            results.firstIndex { $0.target.kind == "search-command" && ids.contains($0.target.identifier) }
        }
        func lastSearchCommand(_ ids: Set<String>) -> Int? {
            results.lastIndex { $0.target.kind == "search-command" && ids.contains($0.target.identifier) }
        }
        func firstApp(_ bundleNames: Set<String>) -> Int? {
            results.firstIndex {
                guard $0.source == .app else { return false }
                let name = ($0.target.identifier as NSString).lastPathComponent
                return bundleNames.contains(name)
            }
        }

        if aiExtensionID.hasPrefix("plugin:") {
            let pluginID = String(aiExtensionID.dropFirst("plugin:".count))
            return results.lastIndex {
                $0.target.kind == "plugin-command"
                    && ($0.target.identifier == pluginID || $0.target.identifier.hasPrefix(pluginID + "/"))
            }
        }

        switch aiExtensionID {
        case "source:snippets":
            return firstSearchCommand([SnippetCommand.search.rawValue])
                ?? firstSearchCommand(Set(SnippetCommand.allCases.map(\.rawValue)))
                ?? results.lastIndex { $0.target.kind == "snippet" }
        case "source:chrome":
            return lastSearchCommand(["bookmark", "tabs"])
                ?? results.firstIndex { ["bookmark-search", "tab-search"].contains($0.target.kind) }
                ?? firstApp(["Google Chrome.app", "Safari.app", "Arc.app"])
        case "source:clipboard":
            return firstSearchCommand(["clipboard"])
        case "source:quicklinks":
            return firstSearchCommand(["quickLinks"])
                ?? results.lastIndex { LauncherModel.isQuicklinkKind($0.target.kind) }
        case "source:shortcuts":
            return firstSearchCommand(["shortcuts"])
                ?? firstApp(["Shortcuts.app"])
        case "source:windowManagement":
            return lastSearchCommand(["windows", "windowManagement", "windowPreviousDisplay", "windowNextDisplay"])
                ?? results.firstIndex { ["window-command", "window-room", "window-room-capture"].contains($0.target.kind) }
        case "source:systemActions":
            return firstSearchCommand(["systemActions"])
                ?? results.firstIndex { $0.target.kind == "system-action" }
        case "source:askySettings":
            return lastSearchCommand(["calculator", "conversion", "currency", "calculatorHistory"])
                ?? firstApp(["System Settings.app"])
        case "source:calendar":
            return firstApp(["Calendar.app"])
        case "source:reminders":
            return firstApp(["Reminders.app"])
        case "source:notes":
            return firstApp(["Notes.app"])
        case "source:contacts":
            return firstApp(["Contacts.app"])
        case "source:maps":
            return firstApp(["Maps.app"])
        case "source:messages":
            return firstApp(["Messages.app"])
        case "source:terminal":
            return firstApp(["Terminal.app", "iTerm.app", "Ghostty.app", "Warp.app"])
        case "source:plugins":
            return results.lastIndex { $0.target.kind == "plugin-command" }
        default:
            return nil
        }
    }

    static func arrangeResults(_ merged: [SearchResult], explicitAIQuery: Bool) -> [SearchResult] {
        guard !explicitAIQuery else { return merged }
        let aiRows = merged.filter { $0.target.kind == Self.targetKind }
        guard !aiRows.isEmpty else { return merged }

        var arranged = merged.filter { $0.target.kind != Self.targetKind }
        var unpaired: [SearchResult] = []

        for aiRow in aiRows {
            if let anchor = anchorIndex(for: aiRow.target.identifier, in: arranged) {
                var insertAt = anchor + 1
                while insertAt < arranged.count, arranged[insertAt].target.kind == Self.targetKind {
                    insertAt += 1
                }
                arranged.insert(aiRow, at: insertAt)
            } else {
                unpaired.append(aiRow)
            }
        }

        if !unpaired.isEmpty {
            let fallbackStart = arranged.firstIndex { result in
                if ["search-command", "plugin-command", Self.targetKind, "keyword-match", "quicklink-keyword-match", "launcher-alias"].contains(result.target.kind) {
                    return false
                }
                if result.source == .app || result.source == .shortcut {
                    return false
                }
                return true
            } ?? arranged.endIndex
            arranged.insert(contentsOf: unpaired, at: fallbackStart)
        }

        return arranged
    }
}
