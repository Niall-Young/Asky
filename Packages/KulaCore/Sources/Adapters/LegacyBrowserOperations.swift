import Contracts
import Foundation
import ToolService

/// Keep MCP and Launcher contracts intact. Map the Agent's historical calls onto the same
/// browser grants and URL redaction as the domain tool, without a second submission.
struct LegacyBrowserOperation: DesktopWritePlanning {
    let original: any ToolAdapter
    let browser: OperationTool
    var definition: ToolDefinition { original.definition }

    private var action: String {
        switch definition.name {
        case "chrome_list_tabs": "tabs"
        case "chrome_search_bookmarks": "bookmarks"
        case "chrome_activate_tab": "activate"
        default: "open"
        }
    }

    func definition(for origin: CallerOrigin) -> ToolDefinition {
        var def = definition
        if case .agent = origin { def.agentExposable = browser.browserSources(action).contains(.chrome) }
        return def
    }

    func resolvedDefinition(_ arguments: JSONValue, origin: CallerOrigin) -> ToolDefinition { definition }

    private func hits() async throws -> [BrowserHit] {
        guard browser.browserSources(action).contains(.chrome) else { throw DesktopStop(.sourceDisabled(.chrome)) }
        let values = try await browser.host.browser.load(.chrome, action == "activate" ? "tabs" : action,
                                                          browser.host.settings(), browser.host.grant())
        guard browser.browserSources(action).contains(.chrome) else { throw DesktopStop(.sourceDisabled(.chrome)) }
        return values.filter { $0.source == .chrome && safeWebURL($0.url) }
    }

    func execute(_ a: JSONValue) async throws -> AdapterOutput {
        guard ToolAccess.inChat else { return try await original.execute(a) }
        guard a["action"] == nil, ["tabs", "bookmarks"].contains(action) else { throw invalidTarget("action") }
        let query = a.text("query")
        let values = try await hits().filter {
            query.isEmpty || $0.publicTitle.localizedStandardContains(query) || $0.publicURL.localizedStandardContains(query)
                || PinyinMatcher.matches(query, in: $0.publicTitle)
        }
        let rows: [JSONValue] = values.prefix(Args.int(a["limit"], default: 30, max: 100)).map { hit in
            var row: [String: JSONValue] = ["title": .string(hit.publicTitle), "url": .string(hit.publicURL)]
            if let tab = hit.tab {
                row["windowID"] = .string(tab.windowID)
                row["tabID"] = .string(tab.tabID)
            }
            return .object(row)
        }
        return AdapterOutput(output: .array(rows))
    }

    func plan(_ a: JSONValue) async throws -> DesktopWrite {
        guard ToolAccess.inChat else {
            let preview = try await original.preview(a)
            return DesktopWrite(definition, preview) { try await original.execute(a) }
        }
        guard a["action"] == nil else { throw invalidTarget("action") }
        if action == "open" {
            guard browser.browserSources(action).contains(.chrome) else { throw DesktopStop(.sourceDisabled(.chrome)) }
            let raw = try Args.requiredString(a, "url")
            let normalized = raw.lowercased().hasPrefix("www.") ? "https://" + raw : raw
            guard let url = URL(string: normalized), safeWebURL(url) else { throw invalidTarget("url") }
            let hit = BrowserHit(source: .chrome, action: action, title: a.text("title"), url: url)
            return DesktopWrite(definition, .init(target: hit.publicURL, changes: [hit.publicTitle])) {
                guard browser.browserSources(action).contains(.chrome) else { throw DesktopStop(.sourceDisabled(.chrome)) }
                _ = try await original.execute(a)
                return AdapterOutput(output: ["url": .string(hit.publicURL), "title": .string(hit.publicTitle)])
            }
        }
        let window = try Args.requiredString(a, "windowID")
        let tabID = try Args.requiredString(a, "tabID")
        guard let hit = try await hits().first(where: { $0.tab?.windowID == window && $0.tab?.tabID == tabID }),
              let tab = hit.tab, a["url"] == nil || [hit.publicURL, hit.url.absoluteString].contains(a.text("url"))
        else { throw staleTarget() }
        return DesktopWrite(definition, .init(target: hit.publicTitle, changes: [hit.publicURL])) {
            guard try await hits().contains(hit) else { throw staleTarget() }
            try await browser.host.browser.activate(tab, hit.url)
            return AdapterOutput(output: ["url": .string(hit.publicURL), "title": .string(hit.publicTitle)])
        }
    }
}
