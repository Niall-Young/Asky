import Contracts
import CryptoKit
import DirectActions
import Router
import SwiftUI
import ToolService

extension Quicklink {
    /// Do not let two saved links call each other indefinitely.
    var canOpenFromCommandLink: Bool {
        !template.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("asky:")
    }
}

extension AskyURLSettingsTab {
    var settingsTab: SettingsTab {
        switch self {
        case .general: .general
        case .iCloudSync: .iCloudSync
        case .voiceInput: .voiceInput
        case .search: .search
        case .commands: .commands
        case .apps: .apps
        case .builtIn: .builtIn
        case .systemActions: .systemActions
        case .systemSettings: .systemSettings
        case .scriptCommands: .scriptCommands
        case .quicklinks: .quicklinks
        case .shortcutAliases: .shortcutAliases
        case .contacts: .contacts
        case .snippets: .snippets
        case .calendar: .calendar
        case .windows: .windows
        case .calculator: .calculator
        case .mcp: .mcp
        case .usage: .usage
        case .backup: .backup
        case .clipboard: .clipboard
        case .terminal: .terminal
        case .extensions: .extensions
        case .shortcuts: .shortcuts
        case .quickActions: .quickActions
        case .model: .model
        case .agent: .agent
        case .dataAndMCP: .dataAndMCP
        case .permissions: .permissions
        case .screenshot: .screenshot
        case .notepad: .notepad
        case .colorPicker: .colorPicker
        case .chrome: .chrome
        case .aiCapabilities: .aiCapabilities
        case .settingsPages: .settingsPages
        case .about: .about
        }
    }
}

/// TargetRef is shared with tools. Keep the Launcher vocabulary closed and exhaustive here.
private enum LauncherLinkTarget: String {
    case app, file, shortcut, contact, snippet, script, quicklink, clipboard, chromeTab
    case ai, url, terminal, calc, unit, tz, fx
    case alias = "launcher-alias"
    case settings = "settings-page"
    case note = "notepad-note"
    case search = "search-command"
    case quit = "asky-command"
    #if DEBUG
    case storybook = "debug-storybook"
    #endif
    case terminalEntry = "terminal-command"
    case keyword = "keyword-match"
    case scopedAI = "scoped-ask-ai"
    case aiExtension = "ai-extension"
    case quicklinkKeyword = "quicklink-keyword-match"
    case quicklinkExpanded = "quicklink-expanded"
    case capture = "window-room-capture"
    case windowCommand = "window-command"
    case windowRoom = "window-room"
    case window = "application-window"
    case systemAction = "system-action"
    case systemSetting = "system-setting"
    case quickAction = "quick-action"
    case tabSearch = "tab-search"
    case fileSearch = "file-search"
    case bookmarkSearch = "bookmark-search"
    case historySearch = "browser-history-search"
    case plugin = "plugin-command"
    case pluginPage = "plugin-page"
    case pluginRun = "plugin-run"
    case pluginResult = "plugin-result"
    case menuItem = "application-menu-item"
    case menuPermission = "application-menu-permission"
    case contactPermission = "contacts-permission"
    case calculatorHistory = "calculator-history"
    case colorHistory = "color-history"
    case scriptRun = "script-run"

    static func classify(_ result: SearchResult) -> Self? {
        switch result.source {
        case .bookmark where result.target.kind.hasPrefix("bookmark."): return .url
        case .browserHistory where result.target.kind.hasPrefix("history."): return nil // private visits
        case .app, .file, .contact, .link, .bookmark, .browserHistory, .chromeTab, .clipboard,
             .keyword, .calculator, .conversion, .currency, .timeZone, .terminal, .shortcut, .askAI:
            return Self(rawValue: result.target.kind)
        }
    }
}

extension AskyCommandLink {
    /// Never accept a caller-supplied filesystem path or CLI option as an executable target.
    static func catalogID(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
    }
}

extension LauncherModel {
    func commandLinkURL(for result: SearchResult) -> URL? {
        #if DEBUG
        if result.target == StorybookWindow.launcherResult.target { return StorybookWindow.url }
        #endif
        if result.target.kind == SettingsPageCommands.resultKind {
            guard let tab = AskyURLSettingsTab.allCases.first(where: { $0.settingsTab.rawValue == result.target.identifier })
            else { return nil }
            return URL(string: "asky://settings/\(tab.rawValue)")
        }
        if result.target.kind == NotepadLauncherDomain.targetKind {
            return AskyURLRoute.noteURL(id: result.target.identifier)
        }
        return commandLink(for: result)?.url
    }

    func commandLink(for result: SearchResult) -> AskyCommandLink? {
        let id = result.target.identifier
        guard let target = LauncherLinkTarget.classify(result) else { return nil }
        switch target {
        case .app, .alias, .shortcut:
            if case .runShortcut(let name) = result.primaryAction {
                let link = AskyCommandLink(.shortcut, name)
                return link.url != nil ? link : .init(.shortcutID, AskyCommandLink.catalogID(name))
            }
            return .init(.application, AskyCommandLink.catalogID(id))
        case .file:
            // Folder browsing and explicit paths can reach files outside the configured index.
            // Re-enter the path search after consent. Never open or run the file automatically.
            let typed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            if folderScope != nil || typed.hasPrefix("/") || typed.hasPrefix("~/") || typed == "~" {
                return .init(.command, "files", query: id)
            }
            return .init(.fileSearch, AskyCommandLink.catalogID(id), query: (id as NSString).lastPathComponent)
        case .ai, .scopedAI:
            guard case .askAI(let prompt) = result.primaryAction else { return nil }
            if target == .scopedAI, let tag = currentAICapabilityTag(includingSelection: false),
               let item = AICapabilitiesLauncherDomain.entries(in: self).first(where: { $0.source == tag.source }) {
                return .init(.aiExtension, item.id, query: prompt)
            }
            return .init(.command, "ai", query: prompt)
        case .aiExtension:
            if case .askAI(let prompt) = result.primaryAction { return .init(.aiExtension, id, query: prompt) }
            return .init(.aiExtension, id)
        case .keyword, .url:
            if let preset = builtInCommandIDs[result.id] {
                let query = target == .keyword ? pendingCommandArgument : commandInput?.text ?? inputText
                return .init(.command, preset, query: query)
            }
            guard LauncherWebURL.parse(id) != nil else { return nil }
            return .init(.command, "link", query: isLinkScope ? inputText : id)
        case .quicklink, .quicklinkKeyword, .quicklinkExpanded:
            guard let item = quicklink(for: result) else { return nil }
            let argument = quicklinkScope?.id == item.id ? quicklinkText : pendingCommandArgument
            return .init(item.canOpenFromCommandLink ? .quicklink : .quicklinkSelection, id,
                         query: item.supportsQuery ? argument : nil)
        case .scriptRun: return .init(.command, "script-history")
        case .script:
            if scriptScope?.id.uuidString == id { return .init(.script, id, query: scriptArgument) }
            let needsInput = !pendingCommandArgument.isEmpty && app.scriptCommands.contains {
                $0.id.uuidString == id && $0.requiresArgument
            }
            return .init(.script, id, query: needsInput ? pendingCommandArgument : nil)
        case .search: return .init(.command, id)
        case .contact:
            guard result.contact != nil, canAccessContacts else { return nil }
            return .init(.contact, id)
        case .capture: return .init(.command, "window-room-capture")
        case .tabSearch: return .init(.command, "tabs", query: id)
        case .fileSearch: return .init(.command, "files", query: id)
        case .historySearch: return .init(.command, "browserHistory", query: id)
        case .bookmarkSearch: return .init(.command, "bookmark", query: id)
        case .plugin: return .init(.plugin, id)
        case .pluginPage, .pluginRun, .pluginResult: return pluginScopeLink
        case .windowCommand: return .init(.windowCommand, id)
        case .windowRoom: return .init(.windowRoom, id)
        case .systemAction:
            let volume = SystemActionCatalog.action(rawValue: id)?.acceptsVolumeArgument == true
                ? SystemActionMatcher.splitTrailingVolumeArgument(inputText)?.volume : nil
            return .init(.systemAction, id, query: volume.map(String.init))
        case .systemSetting: return .init(.systemSetting, id)
        case .snippet: return .init(.snippet, id)
        case .quickAction:
            guard app.preferences.quickActions.active(id) != nil else { return nil }
            return .init(.quickAction, id)
        case .quit: return .init(.command, "quit-asky")
        case .terminalEntry: return .init(.command, "terminal-entry")
        #if DEBUG
        case .storybook: return nil // Debug-only dedicated route in commandLinkURL.
        #endif
        case .settings, .note: return nil // dedicated routes in commandLinkURL
        case .terminal, .clipboard, .window, .chromeTab, .menuItem, .menuPermission, .contactPermission,
             .calc, .unit, .tz, .fx, .calculatorHistory, .colorHistory:
            // Never serialize shell input, private content, live process handles or transient answers.
            return nil
        }
    }

    var pluginScopeLink: AskyCommandLink? {
        guard let scope = pluginScope else { return nil }
        let acceptsText = [.view, .menuBar].contains(scope.command.mode) || scope.command.queryArgument != nil
        return .init(.plugin, scope.id, query: acceptsText ? pluginText : nil)
    }

    func copyCommandLink(_ url: URL) {
        #if DEBUG
        if let onCopyCommandLink { onCopyCommandLink(url); return }
        #endif
        let copied = selectedActionResult?.contact != nil || url.host == "note"
            ? transientCopier(url.absoluteString)
            : ToolService.copyPluginText(url.absoluteString)
        if copied { onHide() }
        showToast(copied ? L10n.text("已复制链接") : L10n.text("复制失败", table: .plugins),
                  kind: copied ? .success : .error)
    }
}

extension View {
    func commandLinkMenu(_ app: AppModel, _ kind: AskyCommandLink.Kind, _ id: String) -> some View {
        commandLinkMenu(app, url: AskyCommandLink(kind, id).url)
    }

    @ViewBuilder
    func commandLinkMenu(_ app: AppModel, url: URL?) -> some View {
        if let url {
            contextMenu {
                Button(L10n.text("复制深层链接")) { app.copyCommandLink(url) }
            }
        } else {
            self
        }
    }
}

extension AppModel {
    func copyCommandLink(_ url: URL) {
        copySettingsLink(url.absoluteString)
    }

    func copySettingsLink(_ text: String) {
        if ToolService.copyPluginText(text) {
            settingsToast.showSuccess(L10n.text("已复制链接"))
        } else {
            settingsToast.showError(L10n.text("复制失败", table: .plugins))
        }
    }
}
