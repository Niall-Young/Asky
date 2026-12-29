import Contracts
import Foundation
import Search
import ToolService

struct PluginsLauncherDomain: LauncherDomainHandler {
    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard model.app.preferences.pluginsEnabled else { return false }
        if result.target.kind == "plugin-page" {
            model.pluginUI?.invoke(0)
            return true
        }
        if result.target.kind == "plugin-command" {
            guard let entry = model.pluginCommands.first(where: { $0.id == result.target.identifier }) else { return true }
            model.enterPlugin(entry, text: model.pendingCommandArgument)
            if entry.command.mode == .action && entry.command.queryArgument == nil { model.runPlugin(entry) }
            return true
        }
        if result.target.kind == "plugin-run", let entry = model.pluginScope {
            model.runPlugin(entry)
            return true
        }
        if result.target.kind == "plugin-result" {
            guard let scope = model.pluginScope else { return true }
            Task { [weak model] in
                guard let model, model.app.preferences.pluginsEnabled,
                      await model.app.tools.plugins.launcherCommands().contains(scope), model.pluginScope == scope else { return }
                switch action {
                case .copy(let text):
                    if ToolService.copyPluginText(text) {
                        model.onHide()
                        model.showToast(L10n.text("已复制"), kind: .success)
                    } else {
                        model.showToast(L10n.text("复制失败", table: .plugins), kind: .error)
                    }
                case .openURL(let url):
                    if ToolService.openLauncherURL(url) { model.onHide() }
                    else { model.status = L10n.text("无法打开链接", table: .plugins) }
                default: break
                }
            }
            return true
        }
        return false
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard ["plugin-command", "plugin-run"].contains(result.target.kind) else { return nil }
        return LauncherAction(title: result.title, icon: "tool", actionIcon: .command(model.pluginResultIcon(result) ?? .plugin),
                              shortcut: model.actionPreferences.shortcut(.execute).label, kind: .result(action))
    }
}

extension LauncherModel {
    func searchPlugins() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        guard app.preferences.pluginsEnabled else {
            setFilter(.all, query: "")
            return
        }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            direct = pluginCommands.prefix(LauncherFilter.categoryLimit).map {
                pluginEntry($0, kind: "plugin-command")
            }
        } else {
            let normalized = FuzzyMatch.normalize(trimmed)
            let pinyin = PinyinMatcher.normalizeQuery(trimmed)
            let ranked = pluginCommands.compactMap { entry -> (entry: PluginLauncherCommand, score: Double)? in
                let text = [entry.command.title, entry.command.subtitle ?? "", entry.command.keyword ?? "", entry.pluginName]
                    .joined(separator: " ")
                let candidate = FuzzyMatch.PreparedCandidate(text)
                guard let score = FuzzyMatch.score(normalizedQuery: normalized, pinyinQuery: pinyin, in: candidate) else { return nil }
                return (entry, score)
            }.sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.entry.command.title.localizedStandardCompare(rhs.entry.command.title) == .orderedAscending
            }
            direct = ranked.prefix(LauncherFilter.categoryLimit).map {
                pluginEntry($0.entry, kind: "plugin-command")
            }
        }
        publish()
    }

    func pluginIcon(_ entry: PluginLauncherCommand) -> LauncherFunctionIcon.Kind {
        .pluginCommand(entry.command, logo: app.pluginLogo(entry.pluginID))
    }

    func pluginResultIcon(_ result: SearchResult) -> LauncherFunctionIcon.Kind? {
        let target = result.target
        if target.kind == AICapabilitiesLauncherDomain.targetKind, target.identifier.hasPrefix("plugin:") {
            let id = String(target.identifier.dropFirst("plugin:".count))
            return .pluginCommand(nil, logo: app.pluginLogo(id))
        }
        guard target.kind.hasPrefix("plugin-") else { return nil }
        let entry = target.kind == "plugin-command"
            ? pluginCommands.first { $0.id == target.identifier } : pluginScope
        return entry.map { pluginIcon($0) }
    }

    var isConfirmingPluginCommand: Bool {
        pluginRunID != nil && app.confirmations.queue.contains {
            $0.request.origin == .launcher && $0.request.tool.hasPrefix("plugin_")
        }
    }

    func pluginEntry(_ entry: PluginLauncherCommand, kind: String) -> SearchResult {
        SearchResult(source: .keyword, target: TargetRef(kind: kind, identifier: entry.id),
                     title: entry.command.title, subtitle: entry.command.subtitle ?? entry.pluginName,
                     actions: [.open], score: 100)
    }

    func enterPluginCommand(_ value: String) -> Bool {
        guard quicklinkScope == nil, pluginScope == nil, filter == .all, folderScope == nil, !inputState.hasScope,
              let separator = value.firstIndex(where: \.isWhitespace) else { return false }
        let token = String(value[..<separator])
        // Existing user-defined and built-in triggers always keep their meaning.
        guard token != app.settings.terminalCommandKeyword,
              !app.keywords.commands.contains(where: { $0.keyword.caseInsensitiveCompare(token) == .orderedSame }),
              !AppModel.searchCommands.contains(where: { app.isSearchCommandEnabled($0.0) && app.commandKeyword($0.0).caseInsensitiveCompare(token) == .orderedSame }),
              !app.preferences.quicklinks.contains(where: { $0.normalizedKeyword?.caseInsensitiveCompare(token) == .orderedSame }),
              !app.preferences.aliases.contains(where: { $0.alias.caseInsensitiveCompare(token) == .orderedSame && app.preferences.isAliasEnabled($0) }) else { return false }
        let matches = pluginCommands.filter { $0.command.mode != .noView && $0.command.keyword?.caseInsensitiveCompare(token) == .orderedSame }
        guard matches.count == 1, let entry = matches.first else { return false }
        enterPlugin(entry, text: String(value[value.index(after: separator)...]))
        return true
    }

    func runHeadlessPlugin(_ entry: PluginLauncherCommand) async -> OpenRouteOutcome {
        guard app.preferences.pluginsEnabled else { return .featureDisabled(.plugins) }
        guard headlessPlugin == nil else { return .busy }
        let session = PluginUISession(entry, model: self)
        headlessPlugin = session
        defer { headlessPlugin = nil }
        do {
            if let message = try await session.runHeadless() { WindowRoomHUD.shared.show(message, kind: .success) }
            return .completed
        } catch is CancellationError {
            return .cancelled
        } catch {
            WindowRoomHUD.shared.show(error.localizedDescription, kind: .warning)
            return .failed(error.localizedDescription)
        }
    }

    func enterPlugin(_ entry: PluginLauncherCommand, text: String) {
        guard app.preferences.pluginsEnabled else { return }
        if entry.command.mode == .noView {
            Task { _ = await runHeadlessPlugin(entry) }
            return
        }
        pluginUI?.close()
        pluginUI = nil
        pluginScope = entry
        pluginText = text
        inputState.leaveCommand()
        update()
    }

    func updatePluginScope(_ entry: PluginLauncherCommand) {
        batches = []
        remainingSearchProviders = 0
        isSearching = false
        guard app.preferences.pluginsEnabled else {
            pluginScope = nil
            pluginText = ""
            setFilter(.all, query: "")
            return
        }
        if [.view,.menuBar].contains(entry.command.mode) {
            if pluginUI == nil {
                direct = []
                publish()
                pluginUI = PluginUISession(entry, model: self)
            }
            pluginUI?.send("search")
        } else if entry.command.mode == .search {
            runPlugin(entry, debounce: true)
        } else {
            direct = [pluginEntry(entry, kind: "plugin-run")]
            publish()
        }
    }

    func runPlugin(_ entry: PluginLauncherCommand, debounce: Bool = false,
                   completion: ((OpenRouteOutcome) -> Void)? = nil) {
        guard app.preferences.pluginsEnabled, pluginRunID == nil else { completion?(.busy); return }
        let text = pluginText
        let runID = UUID()
        let revision = inputRevision
        pluginRunID = runID
        isSearching = true
        // A debounced run must not leave the previous query's rows actionable either.
        direct = []
        publish()
        pluginTask = Task { [weak self] in
            var outcome = OpenRouteOutcome.cancelled
            defer { completion?(outcome) }
            guard let self else { return }
            if debounce {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            }
            let result = await self.app.tools.runPluginCommand(id: entry.id, query: text)
            guard !Task.isCancelled, revision == self.inputRevision, self.pluginRunID == runID,
                  self.pluginScope == entry, self.pluginText == text else { return }
            self.pluginRunID = nil
            self.isSearching = false
            if result.status == .completed, let output = result.output ?? result.readback {
                do {
                    self.direct = try PluginLauncherOutput.results(output, commandID: entry.id)
                    self.status = self.direct.isEmpty && entry.command.mode == .action ? L10n.text("已完成", table: .plugins) : nil
                    outcome = .completed
                } catch {
                    self.status = error.localizedDescription
                    outcome = .failed(error.localizedDescription)
                }
            } else {
                let message = result.error?.message ?? L10n.text(result.status == .pendingVerification ? "操作结果尚未核实" : "操作未完成", table: .plugins)
                self.status = message
                switch result.status {
                case .pendingVerification: outcome = .pending
                case .cancelled, .rejected: outcome = .cancelled
                default: outcome = .failed(message)
                }
            }
            self.publish()
        }
    }
}
