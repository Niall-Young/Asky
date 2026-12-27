import Contracts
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

extension LauncherModel {
    func commandLinkURL(for result: SearchResult) -> URL? {
        if result.target.kind == SettingsPageCommands.resultKind,
           result.target.identifier == SettingsTab.scriptCommands.rawValue {
            return URL(string: "asky://settings/scriptCommands")
        }
        return commandLink(for: result)?.url
    }

    func commandLink(for result: SearchResult) -> AskyCommandLink? {
        let id = result.target.identifier
        if isAIScope, result.source == .askAI { return .init(.command, "ai", query: inputText) }
        if isLinkScope, result.source == .link { return .init(.command, "link", query: inputText) }
        if let preset = builtInCommandIDs[result.id] {
            return .init(.command, preset, query: commandInput?.text)
        }
        if case .runShortcut(let name) = result.primaryAction { return .init(.shortcut, name) }
        if let item = quicklink(for: result) {
            guard item.canOpenFromCommandLink else { return nil }
            return .init(.quicklink, item.id.uuidString, query: quicklinkScope?.id == item.id ? quicklinkText : nil)
        }
        switch result.target.kind {
        case "script":
            return .init(.script, id, query: scriptScope?.id.uuidString == id ? scriptArgument : nil)
        case "script-create": return .init(.command, id)
        case "contact":
            guard result.contact != nil, canAccessContacts else { return nil }
            return .init(.contact, id)
        case "search-command": return .init(.command, id)
        case "window-room-capture": return .init(.command, result.target.kind)
        case "tab-search": return .init(.command, "tabs", query: id)
        case Self.fileSearchKind: return .init(.command, "files", query: id)
        case Self.browserHistorySearchKind: return .init(.command, "browserHistory", query: id)
        case Self.bookmarkSearchKind: return .init(.command, "bookmark", query: id)
        case "plugin-command": return .init(.plugin, id)
        case "plugin-page":
            guard let scope = pluginScope else { return nil }
            return .init(.plugin, scope.id, query: pluginText)
        case "plugin-run", "plugin-result":
            guard let scope = pluginScope else { return nil }
            return .init(.plugin, scope.id, query: scope.command.queryArgument == nil ? nil : pluginText)
        case "window-command", "window-room", "system-action", "system-setting", "quick-action", "snippet":
            return AskyCommandLink.Kind(rawValue: result.target.kind).map { .init($0, id) }
        default: return nil
        }
    }

    func copyCommandLink(_ url: URL) {
        #if DEBUG
        if let onCopyCommandLink { onCopyCommandLink(url); return }
        #endif
        let copied = selectedActionResult?.contact != nil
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
