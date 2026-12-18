import Contracts
import Foundation
import ScriptingBridge

// Dia.sdef exposes text IDs on both windows and tabs. Older versions have no profiles.
@objc private protocol DiaItem {
    @objc optional var id: String { get }
    @objc optional var profiles: SBElementArray { get }
    @objc optional var tabs: SBElementArray { get }
    @objc optional var title: String { get }
    @objc optional var URL: String { get }
    @objc optional func focus()
}

extension SBObject: DiaItem {}

actor DiaTabs {
    static let shared = DiaTabs()
    typealias Tab = LauncherChromeBridge.Tab

    static func tab(windowID: String, id: String, title: String, url: String) -> Tab? {
        guard !windowID.isEmpty, !id.isEmpty, let address = URL(string: url),
              ["http", "https"].contains(address.scheme?.lowercased() ?? ""),
              address.host?.isEmpty == false else { return nil }
        return Tab(windowID: windowID, tabID: id, title: String(title.prefix(512)), url: url, browser: .dia)
    }

    static func matches(_ target: BrowserTabTarget, expectedURL: String,
                        windowID: String, id: String, url: String) -> Bool {
        target.browser == .dia && target.windowID == windowID && target.tabID == id &&
            expectedURL == url && tab(windowID: windowID, id: id, title: "", url: url) != nil
    }

    // Read each profile once. Window.tabs is the active profile on newer releases.
    private func groups(_ window: DiaItem) -> [SBElementArray] {
        if let profiles = window.profiles {
            let groups = profiles.compactMap { ($0 as? DiaItem)?.tabs }
            if !groups.isEmpty { return groups }
        }
        return [window.tabs].compactMap { $0 }
    }

    func list() throws -> [Tab] {
        let app = try SearchBrowser.dia.scriptingApplication()
        guard let windows = (app as BrowserApplication).windows else { return [] }
        let deadline = ContinuousClock.now + .seconds(2)
        func checkDeadline() throws {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else {
                throw ToolError(.timeout, CoreLocalization.text("目标应用响应超时"))
            }
        }
        var result = [Tab]()
        var seen = Set<String>()
        for case let window as DiaItem in windows {
            try checkDeadline()
            guard let windowID = window.id else { continue }
            for tabs in groups(window) {
                try checkDeadline()
                let count = tabs.count
                let ids = tabs.array(byApplying: #selector(getter: DiaItem.id))
                let titles = tabs.array(byApplying: #selector(getter: DiaItem.title))
                let urls = tabs.array(byApplying: #selector(getter: DiaItem.URL))
                let aligned = ids.count == count && titles.count == count && urls.count == count
                for offset in 0..<count {
                    try checkDeadline()
                    let item: Tab?
                    if aligned {
                        item = Self.tab(windowID: windowID, id: ids[offset] as? String ?? "",
                                        title: titles[offset] as? String ?? "", url: urls[offset] as? String ?? "")
                    } else {
                        guard let tab = tabs[offset] as? DiaItem else { continue }
                        item = Self.tab(windowID: windowID, id: tab.id ?? "", title: tab.title ?? "", url: tab.URL ?? "")
                    }
                    if let item, seen.insert(item.ref.identifier).inserted { result.append(item) }
                }
            }
        }
        return result
    }

    func activate(_ target: BrowserTabTarget, expectedURL: String) throws {
        let app = try SearchBrowser.dia.scriptingApplication()
        let missing = ToolError(.targetNotFound, CoreLocalization.text("找不到该标签页"))
        guard let windows = (app as BrowserApplication).windows else { throw missing }
        for case let window as DiaItem in windows where window.id == target.windowID {
            for tabs in groups(window) {
                try Task.checkCancellation()
                let ids = tabs.array(byApplying: #selector(getter: DiaItem.id))
                guard let offset = ids.firstIndex(where: { $0 as? String == target.tabID }),
                      offset < tabs.count, let object = tabs[offset] as? SBObject else { continue }
                let tab = object as DiaItem
                guard let windowID = window.id, let id = tab.id, let url = tab.URL,
                      Self.matches(target, expectedURL: expectedURL, windowID: windowID, id: id, url: url)
                else { throw missing }
                try Task.checkCancellation()
                guard tab.focus?() != nil, object.lastError() == nil else { throw missing }
                app.activate()
                return
            }
        }
        throw missing
    }
}
