import AppKit
import Contracts
import DirectActions
import Search

@main @MainActor
enum QuicklinksRegression {
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(domain: "QuicklinksRegression", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await run()
                print("Quicklinks native regression passed")
                exit(0)
            } catch {
                fputs("Quicklinks regression failed: \(error)\n", stderr)
                exit(1)
            }
        }
        application.run()
    }

    private static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Asky-quicklinks-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Backward-compatible SettingsPreferences decoding without `quicklinks`.
        let legacyJSON = #"{"brandColor":"blue","useNumberGroupingSeparator":true,"aliases":[{"id":"00000000-0000-0000-0000-000000000001","alias":"sf","kind":"app","target":"/Applications/Safari.app"}]}"#
        let decodedLegacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data(legacyJSON.utf8))
        try require(decodedLegacy.brandColor == "blue", "legacy brandColor must survive decode")
        try require(decodedLegacy.useNumberGroupingSeparator, "legacy grouping flag must survive decode")
        try require(decodedLegacy.aliases.count == 1, "legacy aliases must survive decode")
        try require(decodedLegacy.quicklinks.isEmpty, "legacy JSON must default quicklinks to empty")

        // 2. Add, persist, edit, and delete Quicklinks across AppModel restarts.
        let app = try AppModel(root: root)
        let webLink = Quicklink(name: "Linear 搜索", template: "https://linear.app/team/search?q={query}", keyword: "lin")
        let clipLink = Quicklink(name: "划词翻译", template: "https://translate.google.com/?text={clipboard}&d={date}", keyword: "fy")
        let localLink = Quicklink(name: "项目目录", template: "~/Projects/{query}", keyword: "proj")
        let deeplink = Quicklink(
            name: "Obsidian 笔记",
            template: "obsidian://open?vault=Notes&file={query}",
            keyword: "obs",
            applicationPath: "/Applications/Obsidian.app"
        )
        app.preferences.quicklinks = [webLink, clipLink, localLink, deeplink]

        let reopened = try AppModel(root: root)
        try require(reopened.preferences.quicklinks == [webLink, clipLink, localLink, deeplink],
                    "quicklinks must persist intact across restart")

        // 3. Conflict detection across built-in, search, terminal, alias, and quicklinks.
        let coord = reopened.commandCoordinator
        try require(coord.quicklinkKeywordProblem("go", excludingQuicklinkID: UUID()) != nil, "must reject built-in conflict")
        try require(coord.quicklinkKeywordProblem("ql", excludingQuicklinkID: UUID()) != nil, "must reject search-command conflict")
        try require(coord.quicklinkKeywordProblem(">", excludingQuicklinkID: UUID()) != nil, "must reject terminal conflict")
        try require(coord.quicklinkKeywordProblem("LIN", excludingQuicklinkID: UUID()) != nil, "must reject duplicate quicklink keyword")
        try require(coord.quicklinkKeywordProblem("lin", excludingQuicklinkID: webLink.id) == nil, "must allow keeping own keyword")
        try require(coord.quicklinkKeywordProblem("bad key", excludingQuicklinkID: UUID()) != nil, "must reject whitespace in keyword")
        try require(coord.launcherKeywordProblem("lin", excludingCommandID: "go") != nil, "built-in edit must detect quicklink conflict")
        try require(coord.aliasProblem("lin", excludingAliasID: UUID()) != nil, "alias edit must detect quicklink conflict")
        try require(coord.terminalKeywordProblem("lin") != nil, "terminal keyword must warn on quicklink conflict")

        // 4. Launcher routing, expansion, Pinyin search, ql filter, path traversal guard, and Cmd+K actions.
        var openedURLs: [URL] = []
        var openedWithApp: [(URL, URL)] = []
        var settingsOpened = 0
        reopened.onOpenSettings = { settingsOpened += 1 }

        let model = LauncherModel(
            app: reopened,
            searchProviders: [],
            chromeBookmarkAccessAllowed: false,
            urlOpener: { url in openedURLs.append(url); return true },
            quicklinkTargetOpener: { target, appURL in openedWithApp.append((target, appURL)) },
            clipboardTextProvider: { "Swift + 中文" }
        )

        // 4a. Keyword + space enters scope, previews live encoded URL, and opens on Return.
        model.inputText = "lin C++ 中文"
        try require(model.quicklinkScope?.id == webLink.id, "keyword + space must enter quicklink scope")
        try require(model.results.count == 1, "quicklink scope must display live preview row")
        try require(model.results[0].subtitle.contains("C%2B%2B%20"), "live preview must percent-encode + as %2B")
        model.submit(.executeSelection)
        try require(openedURLs.last?.absoluteString.contains("q=C%2B%2B%20") == true, "Return must open encoded web URL")

        // 4b. Non-query clipboard quicklink discovered by Pinyin and executed directly.
        model.leaveCommand()
        model.query = "huacifanyi"
        try require(model.results.first?.target.identifier == clipLink.id.uuidString, "Pinyin search must discover quicklink")
        model.submit(.executeSelection)
        let clipURL = try requireURL(openedURLs.last, "clipboard quicklink must open URL")
        try require(clipURL.absoluteString.contains("Swift%20%2B%20"), "clipboard placeholder must encode + as %2B")
        try require(clipURL.absoluteString.contains("&d=20"), "date placeholder must be expanded")

        // 4c. Local path quicklink expands ~ and blocks path traversal.
        model.query = "proj Asky"
        try require(model.quicklinkScope?.id == localLink.id, "local path keyword must enter scope")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        try require(model.results.first?.subtitle == "\(home)/Projects/Asky", "local path must expand ~")
        model.submit(.executeSelection)
        try require(openedURLs.last?.isFileURL == true && openedURLs.last?.path == "\(home)/Projects/Asky",
                    "local path must open file URL")

        model.inputText = "../../etc/passwd"
        try require(model.results.isEmpty && model.status != nil, "path traversal must be blocked with error status")

        // 4d. Deeplink quicklink with custom applicationPath opens via quicklinkTargetOpener.
        model.leaveCommand()
        model.query = "obs"
        try require(model.results.first?.target.identifier == deeplink.id.uuidString, "exact keyword must match deeplink")
        model.submit(.executeSelection) // enters scope because deeplink contains {query}
        try require(model.quicklinkScope?.id == deeplink.id, "selecting {query} quicklink must enter scope")
        model.inputText = "Weekly+Plan"
        try require(model.results.first?.subtitle.contains("Weekly%2BPlan") == true, "deeplink preview must encode +")
        model.submit(.executeSelection)
        try await Task.sleep(for: .milliseconds(50))
        try require(openedWithApp.count == 1 && openedWithApp[0].1.path == "/Applications/Obsidian.app"
                    && openedWithApp[0].0.scheme == "obsidian",
                    "deeplink with applicationPath must open with specified app")

        // 4e. ql category filter lists all quicklinks when empty and filters by name/Pinyin.
        model.leaveCommand()
        model.query = "ql "
        try require(model.filter == .quickLinks, "ql + space must enter quickLinks filter")
        try require(model.results.count == 4, "empty ql filter must list all custom quicklinks")
        model.inputText = "xiangmu"
        try require(model.results.first?.target.identifier == localLink.id.uuidString, "ql filter must support Pinyin")

        // 4f. Cmd+K secondary actions include Open, Copy expanded target, and Edit quicklink.
        let titles = model.secondaryActions.map(\.title)
        try require(titles.contains("打开"), "Cmd+K menu must include Open")
        try require(titles.contains("复制展开后的路径"), "Cmd+K menu must include Copy Expanded Path for local path")
        try require(titles.contains("编辑快速链接"), "Cmd+K menu must include Edit Quicklink")

        if let editAction = model.secondaryActions.first(where: { $0.title == "编辑快速链接" }) {
            model.performLauncherAction(editAction)
        }
        try require(settingsOpened == 1 && reopened.settingsRouter.commandsTab == .quicklinks
                    && reopened.settingsRouter.pendingQuicklinkEditID == localLink.id,
                    "Edit Quicklink action must navigate Settings to the Quicklink editor")

        await app.shutdown()
        await reopened.shutdown()
    }

    private static func requireURL(_ url: URL?, _ message: String) throws -> URL {
        guard let url else {
            throw NSError(domain: "QuicklinksRegression", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return url
    }
}
