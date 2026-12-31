import AppKit
import Contracts
import DirectActions
import LocalStore
import ToolService

struct QuicklinksLauncherDomain: LauncherDomainHandler {
    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard LauncherModel.isQuicklinkKind(result.target.kind), action == .open else { return false }
        guard let item = model.quicklink(for: result) else { return true }
        if result.target.kind != "quicklink-expanded", item.supportsQuery {
            model.enterQuicklink(item, text: model.pendingCommandArgument)
            return true
        }
        model.openQuicklink(item, query: model.quicklinkScope?.id == item.id ? model.quicklinkText : "")
        return true
    }

    private func openActionIcon(for item: Quicklink) -> LauncherActionIcon {
        if let appPath = item.normalizedApplicationPath {
            return .applicationBundle(path: appPath)
        }
        if let resolved = try? item.resolve().get() {
            switch item.targetKind {
            case .localPath:
                return .defaultAppForFile(path: resolved.displayTarget)
            case .web, .deeplink, .none:
                return .defaultAppForURL(resolved.url)
            }
        }
        return .command(.quickLinks)
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard LauncherModel.isQuicklinkKind(result.target.kind), let item = model.quicklink(for: result) else { return nil }
        if result.target.kind != "quicklink-expanded", item.supportsQuery {
            return LauncherAction(title: item.name, icon: "magnifyingglass", actionIcon: .command(.quickLinks),
                                  shortcut: model.actionPreferences.shortcut(.execute).label, kind: .openQuicklink(item.id))
        }
        return LauncherAction(
            title: "打开",
            icon: "arrow.up.right",
            actionIcon: openActionIcon(for: item),
            shortcut: model.actionPreferences.shortcut(.execute).label,
            kind: .openQuicklink(item.id)
        )
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        guard LauncherModel.isQuicklinkKind(result.target.kind), let item = model.quicklink(for: result) else { return nil }
        let openIcon: LauncherActionIcon = (result.target.kind != "quicklink-expanded" && item.supportsQuery)
            ? .command(.quickLinks)
            : openActionIcon(for: item)
        var actions = [
            LauncherAction(
                title: "打开",
                icon: "arrow.up.right",
                actionIcon: openIcon,
                shortcut: model.actionPreferences.shortcut(.execute).label,
                kind: .openQuicklink(item.id)
            ),
            LauncherAction(
                title: item.targetKind == .localPath ? "复制展开后的路径" : "复制展开后的链接",
                icon: "copy",
                shortcut: nil,
                kind: .copyQuicklinkTarget(item.id)
            ),
        ]
        if item.targetKind == .localPath, (!item.supportsQuery || result.target.kind == "quicklink-expanded") {
            if let preview = model.previewLauncherAction { actions.insert(preview, at: 0) }
            actions.append(LauncherAction(
                title: "在访达中显示",
                icon: "folder",
                actionIcon: .application(bundleID: "com.apple.finder"),
                shortcut: model.actionPreferences.revealInFinderHotKey.label,
                kind: .revealQuicklinkInFinder(item.id)
            ))
        }
        actions.append(LauncherAction(
            title: "编辑快速链接",
            icon: "edit-3",
            shortcut: nil,
            kind: .editQuicklink(item.id)
        ))
        return actions
    }

    func performLauncherAction(_ action: LauncherAction, for result: SearchResult?, in model: LauncherModel) -> Bool {
        switch action.kind {
        case .openQuicklink(let id):
            guard let item = model.quicklink(id: id) else { return true }
            if item.supportsQuery, model.quicklinkScope?.id != id {
                model.enterQuicklink(item, text: model.pendingCommandArgument)
            } else {
                model.openQuicklink(item, query: model.quicklinkScope?.id == id ? model.quicklinkText : "")
            }
            return true
        case .copyQuicklinkTarget(let id):
            guard let item = model.quicklink(id: id) else { return true }
            let query = model.quicklinkScope?.id == id ? model.quicklinkText : ""
            switch item.resolve(with: QuicklinkContext(query: query, clipboard: model.clipboardTextProvider())) {
            case .success(let resolution):
                if ToolService.copyPluginText(resolution.displayTarget) {
                    model.onHide()
                    model.showToast(resolution.kind == .localPath
                        ? L10n.text("已拷贝路径")
                        : L10n.text("已复制链接"), kind: .success)
                }
            case .failure(let error):
                model.status = CommandCoordinator.quicklinkErrorMessage(error)
            }
            return true
        case .revealQuicklinkInFinder(let id):
            guard let item = model.quicklink(id: id) else { return true }
            let query = model.quicklinkScope?.id == id ? model.quicklinkText : ""
            switch item.resolve(with: QuicklinkContext(query: query, clipboard: model.clipboardTextProvider())) {
            case .success(let resolution) where resolution.kind == .localPath:
                ToolService.revealInFinder(resolution.url)
                model.onHide()
            case .success:
                break
            case .failure(let error):
                model.status = CommandCoordinator.quicklinkErrorMessage(error)
            }
            return true
        case .editQuicklink(let id):
            guard let item = model.quicklink(id: id) else { return true }
            model.activeForm = .quicklink(QuicklinkForm(item, direct: false))
            return true
        default:
            return false
        }
    }
}

extension LauncherModel {
    static func isQuicklinkKind(_ kind: String) -> Bool {
        kind == "quicklink" || kind == "quicklink-keyword-match" || kind == "quicklink-expanded"
    }

    func quicklink(for result: SearchResult) -> Quicklink? {
        guard Self.isQuicklinkKind(result.target.kind),
              let id = UUID(uuidString: result.target.identifier) else { return nil }
        return quicklink(id: id)
    }

    func quicklink(id: UUID) -> Quicklink? {
        guard !app.preferences.disabledRecords.contains(.quicklink(id)) else { return nil }
        if let scope = quicklinkScope, scope.id == id { return scope }
        return app.preferences.quicklinks.first { $0.id == id }
    }

    func enterQuicklinkCommand(_ value: String) -> Bool {
        guard quicklinkScope == nil, pluginScope == nil, filter == .all, folderScope == nil, !inputState.hasScope,
              let separator = value.firstIndex(where: \.isWhitespace) else { return false }
        let token = String(value[..<separator])
        guard token != app.settings.terminalCommandKeyword,
              !app.keywords.commands.contains(where: { $0.keyword.caseInsensitiveCompare(token) == .orderedSame }),
              !AppModel.searchCommands.contains(where: { app.isSearchCommandEnabled($0.0) && app.commandKeyword($0.0).caseInsensitiveCompare(token) == .orderedSame }),
              let (quicklink, rest) = app.quicklinks.matchInput(value) else { return false }
        enterQuicklink(quicklink, text: rest)
        return true
    }

    func enterQuicklink(_ quicklink: Quicklink, text: String) {
        tagMenu.close()
        selectedTags.removeAll()
        quicklinkScope = quicklink
        quicklinkText = text
        pluginScope = nil
        pluginText = ""
        filter = .all
        filterText = ""
        inputState.leaveCommand()
        update()
    }

    private func quicklinkClipboardText() -> String {
        let count = ClipboardAccess.changeCount
        if let quicklinkClipboard, quicklinkClipboard.count == count { return quicklinkClipboard.text }
        let text = clipboardTextProvider()
        quicklinkClipboard = (count, text)
        return text
    }

    func updateQuicklinkScope(_ quicklink: Quicklink) {
        guard !app.preferences.disabledRecords.contains(.quicklink(quicklink.id)) else { leaveCommand(); return }
        batches = []
        remainingSearchProviders = 0
        isSearching = false
        let context = QuicklinkContext(query: quicklinkText, clipboard: quicklink.usesClipboard ? quicklinkClipboardText() : "")
        switch quicklink.resolve(with: context) {
        case .success(let resolution):
            let title = quicklinkText.isEmpty
                ? quicklink.name
                : L10n.format("%@：%@", comment: "Website search result", quicklink.name, quicklinkText)
            direct = [SearchResult(
                source: .keyword,
                target: TargetRef(kind: "quicklink-expanded", identifier: quicklink.id.uuidString),
                title: title,
                subtitle: resolution.displayTarget,
                actions: [.open],
                score: 100
            )]
            status = nil
        case .failure(let error):
            direct = []
            status = CommandCoordinator.quicklinkErrorMessage(error)
        }
        publish()
    }

    func searchQuicklinks() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        if !selectedTags.isEmpty {
            selectedTags.formIntersection(app.quicklinks.quicklinks.compactMap(\.tag))
        }
        direct = quicklinkSearchResults(for: inputText, includeAllWhenEmpty: true)
        publish()
    }

    func quicklinkSearchResults(for text: String, includeAllWhenEmpty: Bool) -> [SearchResult] {
        var hits = app.quicklinks.search(text, includeAllWhenEmpty: includeAllWhenEmpty)
        if filter == .quickLinks, !selectedTags.isEmpty {
            hits.removeAll { $0.quicklink.tag.map(selectedTags.contains) != true }
        }
        guard !hits.isEmpty else { return [] }
        let clipboard = hits.contains(where: { !$0.quicklink.supportsQuery && $0.quicklink.usesClipboard })
            ? quicklinkClipboardText()
            : ""
        let context = QuicklinkContext(query: "", clipboard: clipboard)
        return hits.map { hit in
            let item = hit.quicklink
            let preview: String
            if item.supportsQuery {
                preview = item.template
            } else if case .success(let resolution) = item.resolve(with: context) {
                preview = resolution.displayTarget
            } else {
                preview = item.template
            }
            return SearchResult(
                source: .keyword,
                target: TargetRef(
                    kind: hit.isExactKeyword ? "quicklink-keyword-match" : "quicklink",
                    identifier: item.id.uuidString
                ),
                title: item.name,
                subtitle: preview,
                actions: [.open],
                score: hit.score
            )
        }
    }

    func openQuicklinkFromRoute(_ quicklink: Quicklink, query: String) async -> OpenRouteOutcome {
        let context = QuicklinkContext(query: query, clipboard: clipboardTextProvider())
        switch quicklink.resolve(with: context) {
        case .failure(let error):
            return .failed(CommandCoordinator.quicklinkErrorMessage(error))
        case .success(let resolution):
            let url = resolution.url
            let browser = app.webSearchBrowserID
            if let path = quicklink.normalizedApplicationPath {
                do { try await quicklinkTargetOpener(url, URL(fileURLWithPath: path)) }
                catch { return .failed(error.localizedDescription) }
            } else if !browser.isEmpty, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      let application = await resolveWebBrowser(browser) {
                guard !Task.isCancelled else { return .cancelled }
                if let block = ToolAccess.denial(for: .quicklinks) { return block }
                do { try await quicklinkTargetOpener(url, application) }
                catch { guard urlOpener(url) else { return .failed(error.localizedDescription) } }
            } else if !urlOpener(url) {
                return .failed(L10n.text("无法打开快速链接，请检查目标地址或应用是否可用"))
            }
            recordQuicklinkUsage(quicklink)
            try? ActivityStore(app.store).append(kind: "launcher", sourceID: "launcher", text: quicklink.name)
            onHide()
            return .opened
        }
    }

    func openQuicklink(_ quicklink: Quicklink, query: String) {
        guard !app.preferences.disabledRecords.contains(.quicklink(quicklink.id)) else { return }
        let context = QuicklinkContext(query: query, clipboard: clipboardTextProvider())
        switch quicklink.resolve(with: context) {
        case .failure(let error):
            status = CommandCoordinator.quicklinkErrorMessage(error)
        case .success(let resolution):
            recordQuicklinkUsage(quicklink)
            try? ActivityStore(app.store).append(kind: "launcher", sourceID: "launcher", text: quicklink.name)
            if let appPath = quicklink.normalizedApplicationPath {
                let appURL = URL(fileURLWithPath: appPath)
                let opener = quicklinkTargetOpener
                Task { @MainActor [weak self] in
                    do {
                        try await opener(resolution.url, appURL)
                        self?.onHide()
                    } catch {
                        self?.status = L10n.text("无法使用指定应用打开快速链接，请检查应用或链接是否有效")
                    }
                }
            } else {
                openSearchURL(resolution.url, failure: L10n.text("无法打开快速链接，请检查目标地址或应用是否可用"))
            }
        }
    }
}
