import AppKit
import Contracts
import ToolService

@MainActor
enum BluetoothActionAuthorization {
    @discardableResult
    static func ensureAccess(
        state: PermissionState = BluetoothPermission.state,
        request: @MainActor () async -> Bool = BluetoothPermission.request,
        openSettings: @MainActor () -> Bool = BluetoothPermission.openSettings
    ) async -> Bool {
        switch state {
        case .authorized: return true
        case .notDetermined: return await request()
        case .denied, .restricted: break
        default: return false
        }

        let alert = AppDialog.make()
        alert.messageText = CoreLocalization.text("需要蓝牙权限")
        alert.informativeText = L10n.text(state.rawValue)
        guard state == .denied else {
            alert.addButton(withTitle: L10n.text("好"))
            await AppDialog.present(alert)
            return false
        }
        alert.addButton(withTitle: L10n.text("打开系统设置"))
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return false }
        if !openSettings() {
            let error = AppDialog.make()
            error.messageText = CoreLocalization.format(
                "无法打开系统设置。请手动进入系统设置 › 隐私与安全性 › %@。", "Bluetooth"
            )
            error.addButton(withTitle: L10n.text("好"))
            await AppDialog.present(error)
        }
        return false
    }
}

struct SystemActionsLauncherDomain: LauncherDomainHandler {
    func rootSearchResults(for trimmedQuery: String, pinyinQuery: [UInt8]?, in model: LauncherModel) -> [SearchResult] {
        model.matchSystemActions(for: trimmedQuery)
    }

    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        guard result.target.kind == "system-action" else { return false }
        model.executeSystemAction(result)
        return true
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard result.target.kind == "system-action",
              let sysAction = SystemActionCatalog.action(rawValue: result.target.identifier) else { return nil }
        let label: String
        if sysAction.acceptsVolumeArgument,
           SystemActionMatcher.splitTrailingVolumeArgument(model.inputText) == nil {
            label = L10n.text("输入音量", table: .systemActions)
        } else if sysAction.isToggle {
            if let state = model.systemActionStates[sysAction.id], state.known && state.available {
                label = state.enabled ? "关闭" : "开启"
            } else {
                label = "切换"
            }
        } else {
            label = "执行"
        }
        return LauncherAction(title: label, icon: "sparkles", actionIcon: .command(.systemAction(sysAction)),
                              shortcut: model.actionPreferences.shortcut(.execute).label, kind: .result(action))
    }
}

extension LauncherModel {
    private static let nowPlayingTriggerTokens: [String] = [
        "正在播放", "now playing", "nowplaying", "播放", "暂停", "音乐", "切歌", "上一首", "下一首",
        "play", "pause", "music", "spotify", "track", "song", "zzbf"
    ]

    var visibleNowPlaying: NowPlayingSnapshot? {
        guard app.preferences.systemActionsEnabled,
              app.preferences.systemActionsNowPlayingEnabled,
              !hasScope || filter == .systemActions else { return nil }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if filter == .systemActions {
            if trimmed.isEmpty { return nowPlayingSnapshot }
            let matchesMedia = Self.nowPlayingTriggerTokens.contains {
                $0.localizedStandardContains(trimmed) || trimmed.localizedStandardContains($0)
            }
            return matchesMedia ? nowPlayingSnapshot : nil
        }
        guard trimmed.count >= 2 else { return nil }
        let matchesMedia = Self.nowPlayingTriggerTokens.contains {
            $0.caseInsensitiveCompare(trimmed) == .orderedSame || $0.localizedStandardContains(trimmed)
        }
        return matchesMedia ? nowPlayingSnapshot : nil
    }

    func probeNowPlayingIfNeeded(for trimmedQuery: String, inSystemActionsPanel: Bool) {
        guard app.preferences.systemActionsEnabled,
              app.preferences.systemActionsNowPlayingEnabled else {
            lastNowPlayingProbe = nil
            nowPlayingSnapshot = nil
            return
        }
        let shouldProbe: Bool
        if inSystemActionsPanel {
            shouldProbe = trimmedQuery.isEmpty || Self.nowPlayingTriggerTokens.contains {
                $0.localizedStandardContains(trimmedQuery) || trimmedQuery.localizedStandardContains($0)
            }
        } else {
            shouldProbe = trimmedQuery.count >= 2 && Self.nowPlayingTriggerTokens.contains {
                $0.caseInsensitiveCompare(trimmedQuery) == .orderedSame || $0.localizedStandardContains(trimmedQuery)
            }
        }
        guard shouldProbe else { return }
        if let lastNowPlayingProbe, lastNowPlayingProbe.duration(to: .now) < .seconds(2) { return }
        let revision = inputRevision
        nowPlayingProbeTask?.cancel()
        nowPlayingProbeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            let snapshot = await ToolService.probeNowPlaying()
            guard !Task.isCancelled, let self, revision == self.inputRevision else { return }
            self.lastNowPlayingProbe = .now
            if self.nowPlayingSnapshot != snapshot {
                self.nowPlayingSnapshot = snapshot
                self.publish()
            }
        }
    }

    func performNowPlayingTransport(_ command: MediaTransportCommand) {
        guard app.preferences.systemActionsEnabled else { return }
        let actionID: SystemActionID = switch command {
        case .playPause: .playPause
        case .nextTrack: .nextTrack
        case .previousTrack: .previousTrack
        }
        let action = SystemActionCatalog.action(for: actionID)
        let localizedTitle = L10n.text(action.titleKey, table: .systemActions)
        let options = app.preferences.systemActionExecutionOptions()
        let revision = inputRevision
        nowPlayingProbeTask?.cancel()
        lastNowPlayingProbe = nil
        nowPlayingTransportTask?.cancel()
        nowPlayingTransportTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self, self.isCurrentAction(revision),
                  self.app.preferences.systemActionsEnabled else { return }
            do {
                _ = try await ToolService.executeSystemAction(
                    actionID,
                    localizedTitle: localizedTitle,
                    options: options
                )
                try await Task.sleep(for: .milliseconds(180))
                guard self.isCurrentAction(revision) else { return }
                let updated = await ToolService.probeNowPlaying()
                guard self.isCurrentAction(revision) else { return }
                self.lastNowPlayingProbe = .now
                self.nowPlayingSnapshot = updated
                self.publish()
            } catch {
                guard self.isCurrentAction(revision) else { return }
                WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
            }
        }
    }

    func activateNowPlayingApp() {
        guard app.preferences.systemActionsEnabled, let bundleID = nowPlayingSnapshot?.bundleIdentifier,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        onHide()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
    }

    func searchSystemActions() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        guard app.preferences.systemActionsEnabled else {
            setFilter(.all, query: "")
            return
        }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        probeNowPlayingIfNeeded(for: trimmed, inSystemActionsPanel: true)
        if trimmed.isEmpty {
            let visibleActions = SystemActionCatalog.all.filter {
                app.preferences.isSystemActionEnabled($0.id)
            }
            probeSystemActionStatesIfNeeded(for: visibleActions)
            direct = visibleActions.map { action in
                SearchResult(
                    source: .keyword,
                    target: TargetRef(kind: "system-action", identifier: action.id.rawValue),
                    title: L10n.text(action.titleKey, table: .systemActions),
                    subtitle: systemActionRowStatus(for: action),
                    actions: [.open],
                    score: 100
                )
            }
        } else {
            direct = matchSystemActions(for: trimmed)
        }
        publish()
    }

    private func probeSystemActionStatesIfNeeded(for actions: [SystemAction]) {
        let missingToggleIDs = actions
            .filter { $0.isToggle && systemActionStates[$0.id] == nil }
            .map(\.id)
        guard !missingToggleIDs.isEmpty else { return }
        let revision = inputRevision
        systemActionProbeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            let probed = await ToolService.probeSystemActionStates(for: missingToggleIDs)
            guard !Task.isCancelled, let self, revision == self.inputRevision else { return }
            for (id, state) in probed {
                self.systemActionStates[id] = state
            }
            self.refreshSystemActionResultSubtitles()
            self.publish()
        }
    }

    func matchSystemActions(for trimmed: String) -> [SearchResult] {
        guard let matcher = app.systemActionMatcher, !trimmed.isEmpty else { return [] }
        if filter != .systemActions {
            probeNowPlayingIfNeeded(for: trimmed, inSystemActionsPanel: false)
        }
        let matches = matcher.match(
            query: trimmed,
            disabledIDs: app.preferences.disabledSystemActionIDs,
            customAliases: app.preferences.systemActionAliasMap
        )
        guard !matches.isEmpty else { return [] }
        probeSystemActionStatesIfNeeded(for: matches.map(\.action))
        return matches.map { match in
            SearchResult(
                source: .keyword,
                target: TargetRef(kind: "system-action", identifier: match.action.id.rawValue),
                title: L10n.text(match.action.titleKey, table: .systemActions),
                subtitle: systemActionRowStatus(for: match.action, volumeArgument: match.volumeArgument),
                actions: [.open],
                score: match.score
            )
        }
    }

    func systemActionRowStatus(for action: SystemAction, volumeArgument: Int? = nil) -> String {
        if action.acceptsVolumeArgument {
            if let vol = volumeArgument ?? SystemActionMatcher.splitTrailingVolumeArgument(inputText)?.volume {
                return L10n.format("设为 %d%%", table: .systemActions, vol)
            }
            return L10n.text("输入 0～100%，如 设置音量 50", table: .systemActions)
        }
        guard action.isToggle else {
            return L10n.text("系统动作", table: .launcher, comment: "Result type")
        }
        guard let state = systemActionStates[action.id] else {
            return L10n.text("系统开关", table: .launcher, comment: "Result type")
        }
        if !state.available {
            return L10n.text("不可用", table: .launcher, comment: "System action state")
        }
        if !state.known {
            return L10n.text("系统开关", table: .launcher, comment: "Result type")
        }
        if action.id == .bluetoothHeadphones, let device = state.detail, !device.isEmpty {
            let statusWord = state.enabled
                ? L10n.text("已连接", table: .launcher, comment: "System action state")
                : L10n.text("未连接", table: .launcher, comment: "System action state")
            return "\(device) (\(statusWord))"
        }
        return state.enabled
            ? L10n.text("已开启", table: .launcher, comment: "System action state")
            : L10n.text("已关闭", table: .launcher, comment: "System action state")
    }

    func refreshSystemActionResultSubtitles() {
        for index in direct.indices {
            guard direct[index].target.kind == "system-action",
                  let action = SystemActionCatalog.action(rawValue: direct[index].target.identifier) else {
                continue
            }
            let updatedSubtitle = systemActionRowStatus(for: action)
            if direct[index].subtitle != updatedSubtitle {
                let item = direct[index]
                direct[index] = SearchResult(
                    source: item.source,
                    target: item.target,
                    title: item.title,
                    subtitle: updatedSubtitle,
                    actions: item.actions,
                    score: item.score
                )
            }
        }
    }

    func executeSystemAction(_ r: SearchResult, fromLink: Bool = false, explicitVolume: Int? = nil) {
        _ = startSystemAction(r, fromLink: fromLink, explicitVolume: explicitVolume)
    }

    func performSystemAction(_ r: SearchResult, fromLink: Bool, explicitVolume: Int? = nil) async -> OpenRouteOutcome {
        guard let task = startSystemAction(r, fromLink: fromLink, explicitVolume: explicitVolume) else { return .busy }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func startSystemAction(_ r: SearchResult, fromLink: Bool, explicitVolume: Int?) -> Task<OpenRouteOutcome, Never>? {
        guard app.preferences.systemActionsEnabled,
              let action = SystemActionCatalog.action(rawValue: r.target.identifier),
              app.preferences.isSystemActionEnabled(action.id) else { return nil }
        let localizedTitle = L10n.text(action.titleKey, table: .systemActions)
        let resolvedVolume = explicitVolume ?? (fromLink ? nil : SystemActionMatcher.splitTrailingVolumeArgument(inputText)?.volume)
        if action.acceptsVolumeArgument, resolvedVolume == nil {
            let customAlias = app.preferences.systemActionAlias(action.id)
            let prefix = customAlias.isEmpty ? localizedTitle : customAlias
            inputText = prefix + " "
            return nil
        }
        let currentState = fromLink ? nil : systemActionStates[action.id]
        let frontPID = behindLauncherExternalPID
        let requiresConfirmation = app.preferences.systemActionRequiresConfirmation(action)
        let execOptions = app.preferences.systemActionExecutionOptions(volumePercent: resolvedVolume)
        guard !isConfirmingAction else { return nil }
        if requiresConfirmation { isConfirmingAction = true }
        let revision = inputRevision
        let app = self.app
        return Task { @MainActor [weak self] () -> OpenRouteOutcome in
            if requiresConfirmation {
                defer { self?.isConfirmingAction = false }
                guard fromLink || self?.isCurrentAction(revision) == true else { return .cancelled }
                let alert = AppDialog.make()
                alert.messageText = L10n.text(action.confirmTitleKey ?? action.titleKey, table: .systemActions)
                alert.informativeText = L10n.text(action.confirmMessageKey ?? action.detailKey, table: .systemActions)
                let confirmTitle = action.confirmActionKey.map { L10n.text($0, table: .systemActions) } ?? L10n.text("确定")
                let confirm = alert.addButton(withTitle: confirmTitle)
                confirm.keyEquivalent = "\r"
                alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
                guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return .cancelled }
            }
            if !fromLink {
                guard self?.isCurrentAction(revision) == true else { return .cancelled }
                self?.onHide()
            }
            if action.hidesLauncherBeforeExecution {
                try? await Task.sleep(for: .milliseconds(80))
            }
            if action.id == .bluetoothHeadphones {
                guard await BluetoothActionAuthorization.ensureAccess() else { return .permissionDenied("bluetooth") }
            }
            do {
                guard !Task.isCancelled else { return .cancelled }
                guard app.preferences.systemActionsEnabled else { return .featureDisabled(.systemActions) }
                guard app.preferences.isSystemActionEnabled(action.id) else {
                    return .commandDisabled(action.id.rawValue, settingsTab: "systemActions")
                }
                if let denied = ToolAccess.denial(for: .systemActions, feature: .systemActions) { return denied }
                let execution = try await ToolService.executeSystemAction(
                    action.id,
                    currentState: currentState,
                    frontApplicationPID: frontPID,
                    localizedTitle: localizedTitle,
                    options: execOptions
                )
                if self?.isCurrentAction(revision) == true { self?.systemActionStates[action.id] = execution.state }
                if !Self.suppressesCompletionHUD(for: action.id, state: execution.state) {
                    WindowRoomHUD.shared.show(execution.feedbackMessage, kind: .success)
                }
                return .completed
            } catch {
                if self?.isCurrentAction(revision) == true, let sysError = error as? SystemActionError, sysError.code == .unavailable {
                    self?.systemActionStates[action.id] = SystemActionState(enabled: false, available: false, known: true)
                }
                if !Self.isUserCanceledSystemAction(error) {
                    WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
                }
                return Self.isUserCanceledSystemAction(error) ? .cancelled : .failed(error.localizedDescription)
            }
        }
    }

    private static func suppressesCompletionHUD(for id: SystemActionID, state: SystemActionState) -> Bool {
        switch id {
        case .lockScreen, .displaySleep, .screenSaver, .sleep, .restart, .shutDown, .logOut:
            return true
        case .cleanScreen:
            return state.enabled
        default:
            return false
        }
    }

    private static func isUserCanceledSystemAction(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return error.localizedDescription.contains("(-128)")
    }
}
