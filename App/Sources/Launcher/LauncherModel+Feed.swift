import Contracts
import DirectActions
import Foundation
import LocalStore
import Search
import ToolService

extension LauncherModel {
    static let defaultExpandedSuggestedLimit = 6
    static let defaultExpandedRecentFileLimit = 4

    /// Maps a concrete launcher row to its persistent usage identity for frecency, pinning, and reset ranking.
    func usageIdentity(for result: SearchResult) -> (kind: LauncherUsageItemKind, targetID: String, title: String)? {
        if QuitAskyCommand.isResult(result) { return nil }
        switch result.target.kind {
        case "app", "launcher-alias":
            guard result.source == .app || result.primaryAction == .open else { return nil }
            return (.app, result.target.identifier, result.title)
        case "file":
            guard result.source == .file else { return nil }
            return (.file, result.target.identifier, result.title)
        case "search-command":
            return (.searchCommand, result.target.identifier, result.title)
        case Self.fileSearchKind:
            return (.searchCommand, "files", L10n.text("搜索文件"))
        case "tab-search":
            return (.searchCommand, "tabs", L10n.text("搜索开启的标签页"))
        case Self.bookmarkSearchKind:
            return (.searchCommand, "bookmark", L10n.text("搜索书签"))
        case Self.browserHistorySearchKind:
            return (.searchCommand, "browserHistory", L10n.text("搜索浏览器历史记录"))
        case "quicklink", "quicklink-keyword-match":
            return (.quicklink, result.target.identifier, result.title)
        case "shortcut":
            return (.shortcut, result.target.identifier, result.title)
        case "plugin-command":
            return (.pluginCommand, result.target.identifier, result.title)
        default:
            return nil
        }
    }

    /// Current typed query for query-to-target affinity learning (nil in zero-query / empty state).
    var currentUsageQuery: String? {
        guard !isShowingDefaultExpandedResults else { return nil }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func recordUsage(for result: SearchResult, queryOverride: String? = nil) {
        guard searchProviders == nil, let identity = usageIdentity(for: result) else { return }
        let queryText = queryOverride ?? currentUsageQuery
        app.launcherUsage.recordUse(
            kind: identity.kind,
            targetID: identity.targetID,
            title: identity.title,
            query: queryText
        )
    }

    func recordSearchCommandUsage(commandID: String, title: String) {
        guard searchProviders == nil else { return }
        app.launcherUsage.recordUse(
            kind: .searchCommand,
            targetID: commandID,
            title: title,
            query: currentUsageQuery
        )
    }

    func recordQuicklinkUsage(_ quicklink: Quicklink) {
        guard searchProviders == nil else { return }
        app.launcherUsage.recordUse(
            kind: .quicklink,
            targetID: quicklink.id.uuidString,
            title: quicklink.name,
            query: currentUsageQuery
        )
    }

    func recordShortcutUsage(_ name: String) {
        guard searchProviders == nil else { return }
        app.launcherUsage.recordUse(
            kind: .shortcut,
            targetID: name,
            title: name,
            query: currentUsageQuery
        )
    }

    /// Builds the expanded empty-state feed using only O(1) in-memory caches (zero main-thread SQLite or Spotlight I/O).
    func buildDefaultExpandedFeed(loadedApps: [SearchResult]?) -> (results: [SearchResult], sectionOverrides: [String: String]) {
        let commands = defaultBuiltInSearchCommands()
        let commandsByID = Dictionary(uniqueKeysWithValues: commands.map { ($0.target.identifier, $0) })

        guard searchProviders == nil else {
            return (commands, [:])
        }

        var feed: [SearchResult] = []
        var overrides: [String: String] = [:]
        var seen = Set<String>()

        func append(_ item: SearchResult, section: String) {
            guard isPermitted(item), seen.insert(item.id).inserted else { return }
            feed.append(item)
            overrides[item.id] = section
        }

        let pinnedSection = L10n.text("置顶", table: .launcher)
        let suggestedSection = L10n.text("常用推荐", table: .launcher)
        let recentFilesSection = L10n.text("最近文件", table: .launcher)
        let appsSection = L10n.text("APP 应用")
        let commandsSection = L10n.text("搜索指令")

        // 1. Pinned items stay stable at the very top in pin order.
        let pinnedRecords = app.launcherUsage.pinnedItems()
        var hasPersonalizedTop = false
        for record in pinnedRecords {
            if let result = materializeUsageRecord(record, commandsByID: commandsByID) {
                append(result, section: pinnedSection)
                hasPersonalizedTop = true
            }
        }

        // 2. Suggested / frequently used items (mixed apps, files, commands, quicklinks, shortcuts).
        let suggestedRecords = app.launcherUsage.suggestedItems(
            limit: Self.defaultExpandedSuggestedLimit * 2,
            excludingPinned: true
        )
        if app.preferences.showFilesInRootSearch {
            checkUsageFiles(pinnedRecords + suggestedRecords)
        }
        var suggestedCount = 0
        for record in suggestedRecords {
            if suggestedCount >= Self.defaultExpandedSuggestedLimit { break }
            if let result = materializeUsageRecord(record, commandsByID: commandsByID),
               !seen.contains(result.id) {
                append(result, section: suggestedSection)
                suggestedCount += 1
                hasPersonalizedTop = true
            }
        }

        // 3. Recently modified working files from the warm local index cache (sub-millisecond, TTL-cached).
        if app.preferences.showFilesInRootSearch,
           let recentFiles = files.cachedRecentFiles(limit: Self.defaultExpandedRecentFileLimit * 2, type: .file) {
            var recentCount = 0
            for file in recentFiles {
                if recentCount >= Self.defaultExpandedRecentFileLimit { break }
                if !seen.contains(file.id) {
                    append(file, section: recentFilesSection)
                    recentCount += 1
                }
            }
        }

        // 4. Static catalog: when the user already has a personalized top section, keep commands handy first
        // and sink remaining apps below; for brand-new users with no history yet, keep apps above commands.
        let remainingApps = (loadedApps ?? []).filter { !seen.contains($0.id) }
        let remainingCommands = commands.filter { !seen.contains($0.id) }

        if hasPersonalizedTop {
            for command in remainingCommands { append(command, section: commandsSection) }
            for appResult in remainingApps { append(appResult, section: appsSection) }
        } else {
            for appResult in remainingApps { append(appResult, section: appsSection) }
            for command in remainingCommands { append(command, section: commandsSection) }
        }

        return (feed, overrides)
    }

    private func checkUsageFiles(_ records: [LauncherUsageRecord]) {
        guard fileAvailabilityTask == nil else { return }
        let paths = Set(records.compactMap {
            $0.kind == .file && fileAvailability[$0.targetID] == nil ? $0.targetID : nil
        })
        guard !paths.isEmpty else { return }
        fileAvailabilityTask = Task { [weak self] in
            let availability = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: Dictionary(uniqueKeysWithValues: paths.map {
                        ($0, FileManager.default.fileExists(atPath: $0))
                    }))
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.fileAvailabilityTask = nil
            self.fileAvailability.merge(availability) { _, current in current }
            if self.isShowingDefaultExpandedResults { self.populateDefaultExpandedResults() }
        }
    }

    private func materializeUsageRecord(
        _ record: LauncherUsageRecord,
        commandsByID: [String: SearchResult]
    ) -> SearchResult? {
        switch record.kind {
        case .app:
            return apps.cachedAppResult(forPath: record.targetID)
        case .file:
            guard app.preferences.showFilesInRootSearch,
                  fileAvailability[record.targetID] == true else { return nil }
            let url = URL(filePath: record.targetID, directoryHint: .notDirectory)
            let parent = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            return SearchResult(
                source: .file,
                target: TargetRef(kind: "file", identifier: record.targetID),
                title: url.lastPathComponent,
                subtitle: parent,
                actions: [.open, .revealInFinder],
                score: 1.0
            )
        case .searchCommand:
            return commandsByID[record.targetID]
        case .quicklink:
            guard let id = UUID(uuidString: record.targetID),
                  let item = quicklink(id: id) else { return nil }
            let preview: String
            if item.supportsQuery {
                preview = item.template
            } else if case .success(let resolution) = item.resolve(with: QuicklinkContext(query: "", clipboard: "")) {
                preview = resolution.displayTarget
            } else {
                preview = item.template
            }
            return SearchResult(
                source: .keyword,
                target: TargetRef(kind: "quicklink", identifier: item.id.uuidString),
                title: item.name,
                subtitle: preview,
                actions: [.open],
                score: 1.0
            )
        case .shortcut:
            guard !app.preferences.hiddenShortcutNames.contains(record.targetID) else { return nil }
            return SearchResult(
                source: .shortcut,
                target: TargetRef(kind: "shortcut", identifier: record.targetID),
                title: record.targetID,
                subtitle: L10n.text("快捷指令"),
                actions: [.runShortcut(name: record.targetID)],
                score: 1.0
            )
        case .pluginCommand:
            guard app.preferences.pluginsEnabled,
                  let prepared = preparedPluginCommands.first(where: {
                      pluginEntry($0.entry, kind: "plugin-command").target.identifier == record.targetID
                  }) else { return nil }
            return pluginEntry(prepared.entry, kind: "plugin-command")
        case .systemAction, .systemSetting, .settingsPage:
            return nil
        }
    }

    /// Secondary actions (`⌘K`) for pinning and resetting ranking weight.
    func rankingAndPinActions(for result: SearchResult) -> [LauncherAction] {
        guard searchProviders == nil,
              !hasAnswerCard,
              let identity = usageIdentity(for: result) else { return [] }
        let pinned = app.launcherUsage.isPinned(kind: identity.kind, targetID: identity.targetID)
        var actions: [LauncherAction] = [
            LauncherAction(
                title: pinned ? "取消置顶" : "置顶",
                icon: "pin",
                shortcut: nil,
                kind: .togglePinInLauncher(identity.kind, identity.targetID, identity.title),
                group: .configure,
                searchKeywords: ["pin", "unpin", "top", "置顶", "取消置顶"]
            )
        ]
        if app.launcherUsage.hasRankingHistory(kind: identity.kind, targetID: identity.targetID) {
            actions.append(LauncherAction(
                title: "重置排序权重",
                icon: "arrow.counterclockwise",
                shortcut: nil,
                kind: .resetLauncherRanking(identity.kind, identity.targetID),
                group: .configure,
                searchKeywords: ["reset", "ranking", "weight", "frecency", "重置", "权重", "排序"]
            ))
        }
        return actions
    }

    func performTogglePin(kind: LauncherUsageItemKind, targetID: String, title: String) {
        let nowPinned = !app.launcherUsage.isPinned(kind: kind, targetID: targetID)
        app.launcherUsage.setPinned(nowPinned, kind: kind, targetID: targetID, title: title)
        if isShowingDefaultExpandedResults {
            populateDefaultExpandedResults()
        }
        showToast(L10n.text(nowPinned ? "已置顶" : "已取消置顶", table: .launcher), kind: .success)
    }

    func performResetRanking(kind: LauncherUsageItemKind, targetID: String) {
        app.launcherUsage.resetRanking(kind: kind, targetID: targetID)
        if isShowingDefaultExpandedResults {
            populateDefaultExpandedResults()
        } else {
            update()
        }
        showToast(L10n.text("已重置排序权重", table: .launcher), kind: .success)
    }

    /// Re-orders same-bucket root results (commands, quicklinks, shortcuts) using persistent frecency & query affinity.
    func rankWithPersistentUsage(_ items: [SearchResult], query: String) -> [SearchResult] {
        guard searchProviders == nil, items.count > 1 else { return items }
        let now = Date()
        let scored = items.enumerated().map { offset, item -> (SearchResult, Double, Int) in
            guard let identity = usageIdentity(for: item) else {
                return (item, item.score, offset)
            }
            let frecency = app.launcherUsage.effectiveScore(kind: identity.kind, targetID: identity.targetID, at: now)
            let affinity = app.launcherUsage.queryAffinityScore(
                query: query,
                kind: identity.kind,
                targetID: identity.targetID,
                at: now
            )
            let combined = frecency + affinity * 2.0
            let boost = combined > 0 ? min(0.08, log2(1.0 + combined) / 4.5 * 0.08) : 0
            return (item, item.score + boost, offset)
        }
        return scored.sorted { lhs, rhs in
            if abs(lhs.1 - rhs.1) > 1e-6 { return lhs.1 > rhs.1 }
            return lhs.2 < rhs.2
        }.map(\.0)
    }
}
