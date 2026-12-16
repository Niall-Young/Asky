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
        if sysAction.isToggle {
            if let state = model.systemActionStates[sysAction.id], state.known && state.available {
                label = state.enabled ? "关闭" : "开启"
            } else {
                label = "切换"
            }
        } else {
            label = "执行"
        }
        return LauncherAction(title: label, icon: "sparkles", shortcut: model.actionPreferences.shortcut(.execute).label, kind: .result(action))
    }
}

extension LauncherModel {
    func searchSystemActions() {
        batches = []
        isSearching = false
        remainingSearchProviders = 0
        guard app.systemPlugins.active(.systemActions) else {
            setFilter(.all, query: "")
            return
        }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let visibleActions = app.systemPlugins.systemActions.filter {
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
                subtitle: systemActionRowStatus(for: match.action),
                actions: [.open],
                score: match.score
            )
        }
    }

    func systemActionRowStatus(for action: SystemAction) -> String {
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
            return "\(device) · \(statusWord)"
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

    func executeSystemAction(_ r: SearchResult, fromLink: Bool = false) {
        guard app.systemPlugins.active(.systemActions),
              let action = SystemActionCatalog.action(rawValue: r.target.identifier),
              app.systemPlugins.actions?.actions[r.target.identifier] != nil,
              app.preferences.isSystemActionEnabled(action.id) else { return }
        let currentState = fromLink ? nil : systemActionStates[action.id]
        let frontPID = behindLauncherExternalPID
        let localizedTitle = L10n.text(action.titleKey, table: .systemActions)
        Task { @MainActor [weak self] in
            if action.needsConfirmation {
                let alert = AppDialog.make()
                alert.messageText = L10n.text(action.confirmTitleKey ?? action.titleKey, table: .systemActions)
                alert.informativeText = L10n.text(action.confirmMessageKey ?? action.detailKey, table: .systemActions)
                let confirmTitle = action.confirmActionKey.map { L10n.text($0, table: .systemActions) } ?? L10n.text("确定")
                let confirm = alert.addButton(withTitle: confirmTitle)
                confirm.hasDestructiveAction = action.isDestructiveConfirmation
                confirm.keyEquivalent = "\r"
                alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
                guard await AppDialog.present(alert) == .alertFirstButtonReturn else { return }
            }
            if action.hidesLauncherBeforeExecution {
                self?.onHide()
                try? await Task.sleep(for: .milliseconds(80))
            }
            if action.id == .bluetoothHeadphones {
                guard await BluetoothActionAuthorization.ensureAccess() else { return }
            }
            do {
                guard let app = self?.app, app.systemPlugins.active(.systemActions),
                      app.systemPlugins.actions?.actions[action.id.rawValue] != nil,
                      app.preferences.isSystemActionEnabled(action.id) else { return }
                let execution = try await ToolService.executeSystemAction(
                    action.id,
                    currentState: currentState,
                    frontApplicationPID: frontPID,
                    localizedTitle: localizedTitle
                )
                if !action.hidesLauncherBeforeExecution, let self {
                    self.systemActionStates[action.id] = execution.state
                    self.refreshSystemActionResultSubtitles()
                    self.publish()
                    if !fromLink { self.showToast(execution.feedbackMessage, kind: .success) }
                    else { WindowRoomHUD.shared.show(execution.feedbackMessage, kind: .success) }
                }
            } catch {
                if let sysError = error as? SystemActionError, sysError.code == .unavailable, let self {
                    self.systemActionStates[action.id] = SystemActionState(enabled: false, available: false, known: true)
                    self.refreshSystemActionResultSubtitles()
                    self.publish()
                }
                if action.hidesLauncherBeforeExecution {
                    let alert = AppDialog.make()
                    alert.messageText = localizedTitle
                    alert.informativeText = error.localizedDescription
                    alert.addButton(withTitle: L10n.text("好"))
                    _ = await AppDialog.present(alert)
                } else {
                    if !fromLink { self?.showToast(error.localizedDescription, kind: .error) }
                    else { WindowRoomHUD.shared.show(error.localizedDescription, kind: .error) }
                }
            }
        }
    }
}
