import AppKit
import Contracts
import ScriptingBridge

// Safari's scripting dictionary exposes window IDs but only positional tab indices.
@objc private protocol SafariWindow {
    @objc optional var id: Int { get }
    @objc optional var tabs: SBElementArray { get }
    @objc optional func setCurrentTab(_ tab: SBObject)
    @objc optional func setIndex(_ index: Int)
}

@objc private protocol SafariTab {
    @objc optional var name: String { get }
    @objc optional var URL: String { get }
}

extension SBObject: SafariWindow, SafariTab {}

/// Serialize synchronous Apple events off the main actor. Never retain scripting objects or tab data.
public actor SafariTabs {
    public static let shared = SafariTabs()

    private static func tab(windowID: Int, index: Int, title: String, url: String) -> LauncherChromeBridge.Tab? {
        guard index > 0, let address = URL(string: url),
              ["http", "https"].contains(address.scheme?.lowercased() ?? ""),
              address.host?.isEmpty == false else { return nil }
        return .init(windowID: String(windowID), tabID: String(index), title: String(title.prefix(512)),
                     url: url, browser: .safari)
    }

    func list() throws -> [LauncherChromeBridge.Tab] {
        try Self.readWindows(SearchBrowser.safari.scriptingApplication())
    }

    private static func readWindows(_ app: SBApplication) throws -> [LauncherChromeBridge.Tab] {
        let deadline = ContinuousClock.now + .seconds(2)
        func checkDeadline() throws {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else {
                throw ToolError(.timeout, CoreLocalization.text("目标应用响应超时"))
            }
        }
        guard let windows = (app as BrowserApplication).windows else { return [] }
        var results: [LauncherChromeBridge.Tab] = []
        for case let window as SafariWindow in windows {
            try checkDeadline()
            guard let id = window.id, let tabs = window.tabs else { continue }
            let count = tabs.count
            try checkDeadline()
            let titles = tabs.array(byApplying: #selector(getter: SafariTab.name))
            try checkDeadline()
            let urls = tabs.array(byApplying: #selector(getter: SafariTab.URL))
            results += try Self.tabs(windowID: id, count: count, titles: titles, urls: urls) { offset in
                try checkDeadline()
                guard let tab = tabs[offset] as? SafariTab else { return ("", "") }
                return (tab.name ?? "", tab.URL ?? "")
            }
        }
        return results
    }

    // Missing values can shorten either batch. Fall back to individual reads for that window only.
    static func tabs(windowID: Int, count: Int, titles: [Any], urls: [Any],
                     read: (Int) throws -> (String, String)) throws -> [LauncherChromeBridge.Tab] {
        let aligned = titles.count == count && urls.count == count
        return try (0..<count).compactMap { offset in
            try Task.checkCancellation()
            let (title, url) = aligned
                ? (titles[offset] as? String ?? "", urls[offset] as? String ?? "")
                : try read(offset)
            return tab(windowID: windowID, index: offset + 1, title: title, url: url)
        }
    }

    static func matches(_ target: BrowserTabTarget, expectedURL: String,
                        windowID: Int, index: Int, url: String) -> Bool {
        guard let item = tab(windowID: windowID, index: index, title: "", url: url) else { return false }
        return item.url == expectedURL && BrowserTabTarget(item.ref.identifier) == target
    }

    func activate(_ target: BrowserTabTarget, expectedURL: String) throws {
        let app = try SearchBrowser.safari.scriptingApplication()
        let missing = ToolError(.targetNotFound, CoreLocalization.text("找不到该标签页"))
        guard let id = Int(target.windowID), let index = Int(target.tabID),
              index > 0,
              let windows = (app as BrowserApplication).windows,
              let object = windows.object(withID: NSNumber(value: id)) as? SBObject else { throw missing }
        let window = object as SafariWindow
        guard let windowID = window.id, let tabs = window.tabs, index <= tabs.count,
              let tab = tabs[index - 1] as? SBObject,
              let url = (tab as SafariTab).URL,
              Self.matches(target, expectedURL: expectedURL, windowID: windowID, index: index, url: url)
        else { throw missing }
        try Task.checkCancellation()
        guard window.setCurrentTab?(tab) != nil, object.lastError() == nil,
              window.setIndex?(1) != nil, object.lastError() == nil else { throw missing }
        app.activate()
    }
}
