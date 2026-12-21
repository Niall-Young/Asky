import AppKit
import Contracts

/// Safari and Dia automation may include private tabs. Only pass explicitly opted-in tab sources.
public struct LauncherChromeBridge: Sendable {
    public static let bundleID = "com.google.Chrome"
    let browsers: Set<SearchBrowser>
    let runner: SystemScriptRunner
    public init(runner: SystemScriptRunner = .shared, browsers: Set<SearchBrowser> = [.chrome]) {
        self.runner = runner
        self.browsers = browsers
    }

    public struct Tab: Sendable, Hashable {
        public var windowID: String
        public var tabID: String
        public var title: String
        public var url: String
        public var browser: SearchBrowser = .chrome
        public var ref: TargetRef {
            if browser == .dia {
                let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
                let ids = [windowID, tabID].map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
                return TargetRef(kind: "chromeTab", identifier: "dia:" + ids.joined(separator: ":"))
            }
            let prefix = browser == .chrome ? "" : browser.rawValue + ":"
            return TargetRef(kind: "chromeTab", identifier: prefix + "\(windowID):\(tabID)")
        }
    }

    /// Never launches Chrome just to list tabs.
    public var isRunning: Bool { browsers.contains(where: \.isRunning) }

    public func tabs(authorizedOnly: Bool = false) async throws -> [Tab] {
        try Task.checkCancellation()
        if browsers == [.chrome], !authorizedOnly { return try await chromiumTabs(.chrome) }
        return await withTaskGroup(of: [Tab].self) { group in
            for browser in browsers where browser.isRunning {
                group.addTask {
                    // Launcher searches must never bring up a consent prompt for a legacy source.
                    if authorizedOnly, await browser.automationPermission() != .authorized { return [] }
                    switch browser {
                    case .chrome, .ego: return (try? await chromiumTabs(browser)) ?? []
                    case .dia: return (try? await DiaTabs.shared.list()) ?? []
                    case .safari: return (try? await SafariTabs.shared.list()) ?? []
                    }
                }
            }
            var result: [Tab] = []
            for await tabs in group { result += tabs }
            return result.sorted { $0.browser.rawValue < $1.browser.rawValue }
        }
    }

    private func chromiumTabs(_ browser: SearchBrowser) async throws -> [Tab] {
        guard browser.isRunning else { return [] }
        let src = """
        \(SystemScript.joinHandler)
        tell application id "\(browser.bundleID)"
          set out to {}
          repeat with w in windows
            if mode of w is "normal" then
              set wid to (id of w) as text
              repeat with t in tabs of w
                set end of out to my kjoin({wid, (id of t) as text, title of t, URL of t}, \(SystemScript.us))
              end repeat
            end if
          end repeat
          return my kjoin(out, \(SystemScript.rs))
        end tell
        """
        return SystemScript.parseRecords(try await runner.run(src), fields: 4).map {
            Tab(windowID: $0[0], tabID: $0[1], title: $0[2], url: $0[3], browser: browser)
        }
    }

    /// Re-validates the target (exists, not incognito, same URL if given) right before switching.
    public func activate(windowID: String, tabID: String, expectedURL: String?) async throws -> Tab {
        try Task.checkCancellation()
        return try await activateChromium(.chrome, windowID: windowID, tabID: tabID, expectedURL: expectedURL)
    }

    public func activate(_ target: BrowserTabTarget, expectedURL: String) async throws {
        try Task.checkCancellation()
        guard browsers.contains(target.browser) else { throw CancellationError() }
        switch target.browser {
        case .chrome, .ego:
            _ = try await activateChromium(target.browser, windowID: target.windowID, tabID: target.tabID, expectedURL: expectedURL)
        case .safari:
            try await SafariTabs.shared.activate(target, expectedURL: expectedURL)
        case .dia:
            try await DiaTabs.shared.activate(target, expectedURL: expectedURL)
        }
    }

    private func activateChromium(_ browser: SearchBrowser, windowID: String, tabID: String, expectedURL: String?) async throws -> Tab {
        guard browser.isRunning else { throw ToolError(.unavailable, CoreLocalization.text("目标应用未运行")) }
        guard let w = Int(windowID), let t = Int(tabID) else { throw ToolError(.invalidArguments, CoreLocalization.text("标签标识无效")) }
        let check = expectedURL.map { "if URL of tb is not \(SystemScript.literal($0)) then error \(SystemScript.literal(CoreLocalization.text("标签页已变化"))) number -1728" } ?? ""
        let src = """
        \(SystemScript.joinHandler)
        tell application id "\(browser.bundleID)"
          set w to window id \(w)
          if mode of w is not "normal" then error \(SystemScript.literal(CoreLocalization.text("无痕窗口不可访问"))) number -1728
          set tb to tab id \(t) of w
          \(check)
          set idx to 0
          repeat with i from 1 to count of tabs of w
            if (id of tab i of w) as text is "\(t)" then
              set idx to i as integer
              exit repeat
            end if
          end repeat
          if idx < 1 then error \(SystemScript.literal(CoreLocalization.text("该标签页已关闭或不可访问，请刷新标签列表"))) number -1728
          if id of tab idx of w is not \(t) then error \(SystemScript.literal(CoreLocalization.text("标签页已变化，请刷新标签列表"))) number -1728
          set active tab index of w to idx
          set index of w to 1
          activate
          return my kjoin({(id of w) as text, (id of tb) as text, title of tb, URL of tb}, \(SystemScript.us))
        end tell
        """
        guard let f = SystemScript.parseRecords(try await runner.run(src), fields: 4).first else {
            throw ToolError(.targetNotFound, CoreLocalization.text("找不到该标签页"))
        }
        return Tab(windowID: f[0], tabID: f[1], title: f[2], url: f[3], browser: browser)
    }


}
