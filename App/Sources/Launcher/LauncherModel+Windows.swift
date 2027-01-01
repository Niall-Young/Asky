import AppKit
import Contracts
import ToolService

struct WindowManagementLauncherDomain: LauncherDomainHandler {
    func rootSearchResults(for trimmedQuery: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        model.matchWindowCommandsAndRooms(for: trimmedQuery, pinyinQuery: pinyinQuery)
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        if result.target.kind == "window-room" {
            model.executeWindowRoom(result)
            return true
        }
        if result.target.kind == "window-room-capture" {
            model.executeWindowRoomCapture()
            return true
        }
        if result.target.kind == "window-command" {
            model.executeWindowCommand(result)
            return true
        }
        return false
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        let shortcut = model.actionPreferences.shortcut(.execute).label
        if result.target.kind == "application-window" {
            let appPath = model.windowApplicationPath(for: result)
            return LauncherAction(
                title: "切换窗口",
                icon: "web",
                actionIcon: appPath.map { .applicationBundle(path: $0) } ?? .command(.windows),
                shortcut: shortcut,
                kind: .result(action)
            )
        }
        if result.target.kind == "window-command" {
            let command = WindowTilingCatalog.command(rawValue: result.target.identifier)
            return LauncherAction(title: result.title, icon: "layout_4_line",
                                  actionIcon: command.map { .command(.windowTiling($0)) } ?? .command(.windows),
                                  shortcut: shortcut, kind: .result(action))
        }
        if result.target.kind == "window-room" {
            return LauncherAction(title: L10n.text("恢复场景"), icon: "layout_4_line",
                                  actionIcon: .command(.windowRoom(model.windowRoomIconSymbol(for: result) ?? WindowRoom.defaultIconSymbol)),
                                  shortcut: shortcut, kind: .result(action))
        }
        if result.target.kind == "window-room-capture" {
            return LauncherAction(title: L10n.text("新建场景"), icon: "plus",
                                  actionIcon: .command(.windowRoomCapture), shortcut: shortcut, kind: .result(action))
        }
        return nil
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        if result.target.kind == "window-room", model.isPermitted(result),
           let id = UUID(uuidString: result.target.identifier) {
            return [LauncherAction(title: "编辑窗口场景", icon: "edit-3", shortcut: nil, kind: .editWindowRoom(id),
                                   table: .localizable)]
        }
        if result.target.kind == "window-room-capture", model.isPermitted(result) {
            return [LauncherAction(title: "手动创建", icon: "add-circle-dash", shortcut: nil,
                                   kind: .newWindowRoom, table: .windowManagement)]
        }
        guard result.target.kind == "application-window" else { return nil }
        var actions: [LauncherAction] = []
        if model.app.preferences.windowManagementEnabled {
            for id in WindowTilingCatalog.menu {
                let cmd = WindowTilingCatalog.command(id)
                actions.append(LauncherAction(
                    title: cmd.titleKey,
                    icon: cmd.sfSymbol,
                    actionIcon: .command(.windowTiling(cmd)),
                    shortcut: model.app.preferences.windowHotKey(for: id)?.label,
                    kind: .tileWindow(id),
                    table: .windowManagement
                ))
            }
        }
        if model.windowActionCanMoveDisplay {
            actions.append(LauncherAction(title: "切换到上一块屏幕", icon: "arrow.left.to.line",
                actionIcon: .command(.windowTiling(WindowTilingCatalog.command(.previousDisplay))),
                shortcut: model.actionPreferences.shortcut(.windowPreviousDisplay).label, kind: .moveWindowDisplay(-1)))
            actions.append(LauncherAction(title: "切换到下一块屏幕", icon: "arrow.right.to.line",
                actionIcon: .command(.windowTiling(WindowTilingCatalog.command(.nextDisplay))),
                shortcut: model.actionPreferences.shortcut(.windowNextDisplay).label, kind: .moveWindowDisplay(1)))
        }
        let isMinimized = model.windowSnapshot?.isMinimized(result.target.identifier) == true
        if !isMinimized && model.windowActionFullScreen != true {
            actions.append(LauncherAction(title: "最小化窗口", icon: "minus.rectangle",
                shortcut: LauncherModel.minimizeWindowShortcut.label, kind: .minimizeWindow))
        }
        if model.windowSnapshot?.isOwnWindow(result.target.identifier) == true {
            actions.append(LauncherAction(title: "关闭窗口", icon: "xmark", shortcut: nil, kind: .closeWindow, group: .process))
            return actions
        }
        actions.append(LauncherAction(title: "隐藏 App", icon: "eye.slash",
            shortcut: LauncherModel.hideWindowAppShortcut.label, kind: .hideWindowApplication, group: .process))
        actions.append(LauncherAction(title: "关闭窗口", icon: "xmark", shortcut: nil, kind: .closeWindow, group: .process))
        actions.append(LauncherAction(title: "退出 App", icon: "power",
            shortcut: LauncherModel.quitWindowAppShortcut.label, kind: .quitWindowApplication, group: .process))
        return actions
    }

    func performLauncherAction(_ action: LauncherAction, for result: SearchResult?, in model: LauncherModel) -> Bool {
        switch action.kind {
        case .editWindowRoom(let id):
            guard let result, result.target.kind == "window-room", result.target.identifier == id.uuidString,
                  model.isPermitted(result), let room = model.app.preferences.enabledWindowRoom(id: id) else { return true }
            model.activeForm = .capture(WindowRoomCaptureForm(app: model.app, direct: false, initial: room))
            return true
        case .newWindowRoom:
            guard let result, result.target.kind == "window-room-capture", model.isPermitted(result) else { return true }
            model.activeForm = .capture(WindowRoomCaptureForm(app: model.app, direct: false, captureOnOpen: false))
            return true
        case .tileWindow, .closeWindow, .moveWindowDisplay, .minimizeWindow, .hideWindowApplication, .quitWindowApplication:
            model.performWindowSearchAction(action, for: result)
            return true
        default:
            return false
        }
    }
}

extension LauncherModel {
    static let preparedWindowCommands: [(command: WindowTilingCommand, localizedTitle: String, rawPinyin: PinyinCandidate?, localizedPinyin: PinyinCandidate?)] = WindowTilingCatalog.all.map { command in
        let localized = L10n.text(command.titleKey, table: .windowManagement)
        return (command, localized, PinyinCandidate(command.titleKey), localized == command.titleKey ? nil : PinyinCandidate(localized))
    }

    func recordBehindLauncherTarget(ownWindow: NSWindow?, externalPID: pid_t?) {
        behindLauncherOwnWindow = ownWindow
        behindLauncherExternalPID = externalPID
    }

    var behindLauncherTarget: (ownWindow: NSWindow?, externalPID: pid_t?) {
        (behindLauncherOwnWindow, behindLauncherExternalPID)
    }

    func enterWindowSearch(query: String = "") {
        reset(preservingPresentation: true)
        setFilter(.windows, query: query)
    }

    /// Tiles the currently highlighted window when Window Search (`sw` / `⌃⇧W`) is active.
    @discardableResult
    func tileSelectedSearchWindow(_ command: WindowTilingCommandID) -> Bool {
        guard app.preferences.windowManagementEnabled, filter == .windows,
              let result = selectedActionResult,
              result.target.kind == "application-window",
              windowSnapshot != nil else { return false }
        performLauncherAction(LauncherAction(title: "", icon: "", shortcut: nil, kind: .tileWindow(command)))
        return true
    }

    func windowCommandShortcutLabel(for result: SearchResult) -> String? {
        if result.target.kind == "window-command",
           let command = WindowTilingCommandID(rawValue: result.target.identifier) {
            return app.preferences.windowHotKey(for: command)?.label
        }
        if result.target.kind == "window-room",
           let roomID = UUID(uuidString: result.target.identifier) {
            return app.preferences.windowRoomHotKey(for: roomID)?.label
        }
        if result.target.kind == SystemSettingsLauncherDomain.resultKind,
           let paneID = SystemSettingID(rawValue: result.target.identifier) {
            return app.preferences.systemSettingHotKey(paneID)?.label
        }
        if result.target.kind == "system-action",
           let actionID = SystemActionID(rawValue: result.target.identifier) {
            return app.preferences.systemActionHotKeys?[actionID.rawValue]?.label
        }
        return nil
    }

    func windowRoomIconSymbol(for result: SearchResult) -> String? {
        if result.target.kind == "window-room",
           let roomID = UUID(uuidString: result.target.identifier) {
            return app.preferences.enabledWindowRoom(id: roomID)?.iconSymbol ?? WindowRoom.defaultIconSymbol
        }
        return nil
    }

    func windowApplicationPath(for result: SearchResult) -> String? {
        guard result.target.kind == "application-window" else { return nil }
        return windowSnapshot?.entries.first { $0.id == result.target.identifier }?.applicationPath
    }

    func windowSearchResults(from entries: [LauncherWindowSnapshot.Entry], query: String) -> [SearchResult] {
        LauncherWindowSnapshot.results(
            from: entries,
            query: query,
            minimizedLabel: L10n.text("已最小化", table: .launcher, comment: "Minimized window badge")
        )
    }

    func observeWindowTerminations() {
        if windowTerminationObserver == nil {
            windowTerminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: NSWorkspace.shared,
                queue: .main
            ) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                Task { @MainActor [weak self] in
                    guard let self, let snapshot = self.windowSnapshot else { return }
                    let updated = snapshot.removing(processIdentifier: pid)
                    guard updated.entries.count != snapshot.entries.count else { return }
                    self.windowSnapshot = updated
                    if self.filter == .windows {
                        self.direct = self.windowSearchResults(from: updated.entries, query: self.inputText)
                        self.status = nil
                        self.publish()
                    }
                }
            }
        }
        if windowSpaceObserver == nil {
            windowSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: NSWorkspace.shared,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleSilentWindowSnapshotRefresh()
                }
            }
        }
    }

    func scheduleSilentWindowSnapshotRefresh(delay: Duration = .milliseconds(150)) {
        guard filter == .windows else { return }
        windowRefreshTask?.cancel()
        let revision = inputRevision
        windowRefreshTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.isCurrentAction(revision), self.filter == .windows else { return }
            do {
                let snapshot = try await ToolService.launcherWindows(ownWindows: self.ownSearchWindows())
                guard self.isCurrentAction(revision), self.filter == .windows else { return }
                self.windowSnapshot = snapshot
                self.direct = self.windowSearchResults(from: snapshot.entries, query: self.inputText)
                self.status = nil
                self.publish()
            } catch {
                // Keep existing list on transient refresh failure.
            }
        }
    }

    func stopObservingWindowTerminations() {
        windowRefreshTask?.cancel()
        windowRefreshTask = nil
        if let token = windowTerminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            windowTerminationObserver = nil
        }
        if let token = windowSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            windowSpaceObserver = nil
        }
    }

    func searchWindows() {
        let text = inputText
        let revision = inputRevision
        batches = []
        if let cached = windowSnapshot {
            isSearching = false
            remainingSearchProviders = 0
            direct = windowSearchResults(from: cached.entries, query: text)
            publish()
            return
        }
        isSearching = true
        remainingSearchProviders = 1
        // The first snapshot needs accessibility access and takes time; drop the previous
        // query's rows so Return cannot switch to a window that no longer matches the input.
        direct = []
        publish()
        searchTask = Task { [weak self] in
            do {
                guard let self else { return }
                let snapshot = try await ToolService.launcherWindows(ownWindows: self.ownSearchWindows())
                guard !Task.isCancelled, revision == self.inputRevision,
                      self.filter == .windows, self.inputText == text else { return }
                self.windowSnapshot = snapshot
                self.observeWindowTerminations()
                self.direct = self.windowSearchResults(from: snapshot.entries, query: text)
                self.status = nil
            } catch {
                guard let self, !Task.isCancelled, revision == self.inputRevision, self.filter == .windows else { return }
                self.status = L10n.text("请在系统设置中授予 Asky 辅助功能权限后重新搜索窗口")
            }
            guard let self, !Task.isCancelled, revision == self.inputRevision else { return }
            self.isSearching = false
            self.remainingSearchProviders = 0
            self.publish()
        }
    }

    func searchWindowManagement() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        guard app.preferences.windowManagementEnabled else {
            setFilter(.all, query: "")
            return
        }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            var rows: [SearchResult] = []
            for room in app.preferences.enabledWindowRooms {
                let countLabel = L10n.format("%d 个窗口", room.items.count)
                let appSummary = room.uniqueApplicationNames.prefix(3).joined(separator: L10n.text("、", table: .windowManagement))
                let subtitle = appSummary.isEmpty ? countLabel : L10n.format("%@：%@", countLabel, appSummary)
                rows.append(SearchResult(
                    source: .keyword,
                    target: TargetRef(kind: "window-room", identifier: room.id.uuidString),
                    title: room.name,
                    subtitle: subtitle,
                    actions: [.open],
                    score: 95
                ))
            }
            rows.append(SearchResult(
                source: .keyword,
                target: TargetRef(kind: "window-room-capture", identifier: "capture"),
                title: L10n.text("捕获当前窗口为场景"),
                subtitle: L10n.text("将当前桌面多个应用窗口保存为新场景"),
                actions: [.open],
                score: 90
            ))
            for item in Self.preparedWindowCommands where app.preferences.isWindowCommandVisibleInLauncher(item.command.id) {
                rows.append(SearchResult(
                    source: .keyword,
                    target: TargetRef(kind: "window-command", identifier: item.command.id.rawValue),
                    title: item.localizedTitle,
                    subtitle: item.command.englishTitle,
                    actions: [.open],
                    score: 85
                ))
            }
            direct = rows
        } else {
            direct = matchWindowCommandsAndRooms(
                for: trimmed,
                pinyinQuery: PinyinMatcher.normalizeQuery(trimmed),
                inDedicatedScope: true
            )
        }
        publish()
    }

    func matchWindowCommandsAndRooms(for trimmed: String, pinyinQuery: [UInt8]?, inDedicatedScope: Bool = false) -> [SearchResult] {
        let windowMgmtInLauncher = app.preferences.windowManagementEnabled
            && (inDedicatedScope || app.preferences.windowManagementShowInLauncher)
        guard windowMgmtInLauncher, !trimmed.isEmpty else { return [] }
        let lowered = trimmed.lowercased()
        let isSplitDiscovery = WindowTilingCatalog.discovery.contains(lowered)
        var exactWindowMatches: [SearchResult] = []
        var fuzzyWindowMatches: [SearchResult] = []
        for item in Self.preparedWindowCommands {
            let cmd = item.command
            guard app.preferences.isWindowCommandVisibleInLauncher(cmd.id) else { continue }
            let customAlias = app.preferences.windowCommandAlias(cmd.id)
            let exactCustomAlias = !customAlias.isEmpty && customAlias.caseInsensitiveCompare(trimmed) == .orderedSame
            let exactDefaultAlias = customAlias.isEmpty
                && WindowTilingCatalog.defaultAliases[cmd.id]?.caseInsensitiveCompare(trimmed) == .orderedSame
            var matched = exactCustomAlias || exactDefaultAlias
            if !matched {
                if cmd.titleKey.localizedStandardContains(trimmed)
                    || item.localizedTitle.localizedStandardContains(trimmed)
                    || cmd.englishTitle.localizedStandardContains(trimmed)
                    || cmd.matchesLayoutGroup(trimmed)
                    || (!customAlias.isEmpty && customAlias.localizedStandardContains(trimmed))
                    || (isSplitDiscovery && WindowTilingEngine.isTileCommand(cmd.id)) {
                    matched = true
                } else if let pinyinQuery {
                    if let rawPinyin = item.rawPinyin,
                       PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: rawPinyin) {
                        matched = true
                    } else if let localizedPinyin = item.localizedPinyin,
                              PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: localizedPinyin) {
                        matched = true
                    }
                }
            }
            guard matched else { continue }
            let result = SearchResult(
                source: .keyword,
                target: TargetRef(kind: "window-command", identifier: cmd.id.rawValue),
                title: item.localizedTitle,
                subtitle: cmd.englishTitle,
                actions: [.open],
                score: exactCustomAlias ? 110 : (exactDefaultAlias ? 100 : 80)
            )
            if exactCustomAlias || exactDefaultAlias {
                exactWindowMatches.append(result)
            } else {
                fuzzyWindowMatches.append(result)
            }
        }
        var results = exactWindowMatches + fuzzyWindowMatches

        let roomMatches = WindowRoomMatcher.match(query: trimmed, in: app.preferences.enabledWindowRooms)
        for match in roomMatches {
            let room = match.room
            let countLabel = L10n.format("%d 个窗口", room.items.count)
            let appSummary = room.uniqueApplicationNames.prefix(3).joined(separator: L10n.text("、", table: .windowManagement))
            let subtitle = appSummary.isEmpty ? countLabel : L10n.format("%@：%@", countLabel, appSummary)
            results.append(SearchResult(
                source: .keyword,
                target: TargetRef(kind: "window-room", identifier: room.id.uuidString),
                title: room.name,
                subtitle: subtitle,
                actions: [.open],
                score: Double(match.score)
            ))
        }
        if WindowRoomMatcher.matchesCaptureCommand(trimmed)
            || L10n.text("新建窗口场景").localizedStandardContains(trimmed)
            || L10n.text("捕获当前窗口为场景").localizedStandardContains(trimmed) {
            results.append(SearchResult(
                source: .keyword,
                target: TargetRef(kind: "window-room-capture", identifier: "capture"),
                title: L10n.text("捕获当前窗口为场景"),
                subtitle: L10n.text("将当前桌面多个应用窗口保存为新场景"),
                actions: [.open],
                score: 78
            ))
        }
        return results
    }

    func executeWindowRoom(_ r: SearchResult) {
        guard app.preferences.windowManagementEnabled, ToolAccess.denial(for: .windowManagement) == nil,
              let roomID = UUID(uuidString: r.target.identifier),
              let room = app.preferences.enabledWindowRoom(id: roomID) else { return }
        onHide()
        if let restore = app.onRestoreWindowRoom {
            restore(room)
        } else {
            let options = app.preferences.windowTilingOptions
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                do {
                    guard app.preferences.windowManagementEnabled, app.preferences.enabledWindowRoom(id: roomID) == room,
                          ToolAccess.denial(for: .windowManagement) == nil else { return }
                    _ = try await WindowRoomHUD.shared.restore(room, options: options)
                } catch WindowSearchError.accessibility {
                    await AccessibilityAlertPresenter.present(for: app)
                } catch {
                    WindowRoomHUD.shared.show(
                        L10n.format("无法恢复场景「%@」", room.name),
                        kind: .error
                    )
                }
            }
        }
    }

    func executeWindowRoomCapture() {
        guard app.preferences.windowManagementEnabled else { return }
        closeActionsMenu()
        activeForm = .capture(WindowRoomCaptureForm(app: app, direct: false))
    }

    func executeWindowCommand(_ r: SearchResult) {
        guard isPermitted(r), ToolAccess.denial(for: .windowManagement) == nil,
              let command = WindowTilingCommandID(rawValue: r.target.identifier) else { return }
        if (command == .previousDisplay || command == .nextDisplay) && !ToolService.launcherHasMultipleDisplays {
            status = L10n.text("当前仅有一块屏幕，无法切换")
            return
        }
        let ownWindow = behindLauncherOwnWindow
        let externalPID = behindLauncherExternalPID
        let options = app.preferences.windowTilingOptions
        onHide()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            do {
                try await ToolService.applyWindowTilingCommand(
                    command,
                    options: options,
                    ownWindow: ownWindow,
                    externalPID: externalPID
                )
            } catch WindowSearchError.accessibility {
                await AccessibilityAlertPresenter.present(for: app)
            } catch WindowSpaceError.accessibility {
                await AccessibilityAlertPresenter.present(for: app)
            } catch let error as WindowSpaceError {
                WindowRoomHUD.shared.show(L10n.text(error.messageKey), kind: .error)
            } catch {
                if command.movesWindowAcrossSpaces, !(error is CancellationError) {
                    WindowRoomHUD.shared.show(L10n.text("没有可调整的窗口"), kind: .error)
                }
            }
        }
    }

    /// Close confirmations may overlap. Each operation owns its cancellation handle.
    func runWindowAction(_ operation: @escaping @MainActor (LauncherModel, Int) async -> Void) {
        let id = UUID()
        let revision = inputRevision
        windowActionTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { self.windowActionTasks[id] = nil }
            guard self.isCurrentAction(revision) else { return }
            await operation(self, revision)
        }
    }

    func performWindowSearchAction(_ action: LauncherAction, for result: SearchResult?) {
        guard let result, result.target.kind == "application-window", let snapshot = windowSnapshot else { return }
        // App-level shortcuts bypass the menu. Never hide or terminate the launcher itself.
        if snapshot.isOwnWindow(result.target.identifier) {
            switch action.kind {
            case .hideWindowApplication, .quitWindowApplication: return
            default: break
            }
        }
        let tilingOptions = app.preferences.windowTilingOptions
        runWindowAction { model, revision in
            do {
                switch action.kind {
                case .tileWindow(let command):
                    guard model.app.preferences.windowManagementEnabled else { return }
                    try await ToolService.applyWindowTilingCommand(
                        command,
                        options: tilingOptions,
                        forWindowID: result.target.identifier,
                        in: snapshot
                    )
                    guard model.isCurrentAction(revision) else { return }
                    model.windowSnapshot = nil
                    model.onHide()
                case .closeWindow:
                    let closedID = result.target.identifier
                    try await ToolService.closeLauncherWindow(closedID, in: snapshot)
                    guard model.isCurrentAction(revision), let updated = model.windowSnapshot?.removing(id: closedID) else { return }
                    model.windowSnapshot = updated
                    if model.filter == .windows {
                        model.direct = model.windowSearchResults(from: updated.entries, query: model.inputText)
                        model.status = nil
                        model.publish()
                    }
                    let disappeared = await ToolService.waitForLauncherWindowClosed(closedID, in: snapshot)
                    guard model.isCurrentAction(revision), model.filter == .windows else { return }
                    if !disappeared { model.scheduleSilentWindowSnapshotRefresh(delay: .zero) }
                case .moveWindowDisplay(let direction):
                    try await ToolService.moveLauncherWindowDisplay(direction, for: result.target.identifier, in: snapshot)
                    guard model.isCurrentAction(revision) else { return }
                    model.windowSnapshot = nil
                    model.onHide()
                case .minimizeWindow:
                    _ = try await ToolService.minimizeLauncherWindow(result.target.identifier, in: snapshot)
                    guard model.isCurrentAction(revision), let updated = model.windowSnapshot?.markingMinimized(result.target.identifier) else { return }
                    model.windowSnapshot = updated
                    if model.filter == .windows {
                        model.direct = model.windowSearchResults(from: updated.entries, query: model.inputText)
                        model.status = nil
                        model.publish()
                    }
                case .hideWindowApplication:
                    try await ToolService.hideLauncherWindowApplication(result.target.identifier, in: snapshot)
                    guard model.isCurrentAction(revision) else { return }
                    model.windowSnapshot = nil
                    model.onHide()
                case .quitWindowApplication:
                    try await ToolService.quitLauncherWindowApplication(result.target.identifier, in: snapshot)
                default:
                    break
                }
            } catch WindowSearchError.targetDisplayFullScreen {
                guard model.isCurrentAction(revision) else { return }
                model.status = L10n.text("目标屏幕当前处于全屏状态，无法移入")
            } catch WindowSearchError.fullScreenDisplayMove {
                guard model.isCurrentAction(revision) else { return }
                model.status = L10n.text("请先退出全屏，再切换屏幕")
            } catch let error as WindowSpaceError {
                guard model.isCurrentAction(revision) else { return }
                model.status = L10n.text(error.messageKey)
            } catch WindowSearchError.accessibility {
                guard model.isCurrentAction(revision) else { return }
                model.windowSnapshot = nil
                model.status = L10n.text("窗口操作需要辅助功能权限，请在系统设置中允许 Asky")
            } catch {
                guard model.isCurrentAction(revision) else { return }
                model.windowSnapshot = nil
                model.status = L10n.text("窗口已关闭或无法操作，请重新搜索")
            }
        }
    }
}

extension WindowTilingCommand {
    func matchesLayoutGroup(_ term: String) -> Bool {
        guard group == .sixths || group == .fourths else { return false }
        let keywords: [String]
        switch id {
        case .centerThreeFourths, .firstThreeFourths, .lastThreeFourths:
            keywords = ["四分之三", "three quarters", "3/4"]
        case .firstFourth, .secondFourth, .thirdFourth, .lastFourth:
            keywords = ["四等列", "fourths", "quarter columns", "1/4"]
        default:
            keywords = ["六分屏", "sixths", "3x2", "3×2", "1/6"]
        }
        return keywords.contains { $0.localizedStandardContains(term) || PinyinMatcher.matches(term, in: $0) }
            || L10n.text(group.titleKey, table: .windowManagement).localizedStandardContains(term)
    }
}
