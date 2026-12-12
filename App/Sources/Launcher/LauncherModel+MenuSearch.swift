import AppKit
import Contracts
import ToolService

struct MenuSearchLauncherDomain: LauncherDomainHandler {
    func execute(_ result: SearchResult, action: ResultAction, in model: LauncherModel) -> Bool {
        if result.target.kind == "application-menu-permission" {
            model.onHide()
            model.app.openSettings(.permissions)
            return true
        }
        if result.target.kind == "application-menu-item" {
            model.executeMenuItem(result)
            return true
        }
        return false
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        let shortcut = model.actionPreferences.shortcut(.execute).label
        if result.target.kind == "application-menu-permission" {
            return LauncherAction(
                title: "前往系统权限",
                icon: "gearshape",
                shortcut: shortcut,
                kind: .result(action)
            )
        }
        if result.target.kind == "application-menu-item" {
            return LauncherAction(
                title: "执行菜单项",
                icon: "line.2.horizontal",
                shortcut: shortcut,
                kind: .result(action)
            )
        }
        return nil
    }
}

extension LauncherModel {
    var isMenuSearch: Bool { filter == .menuItems }

    var isMenuSearchBrowsing: Bool {
        isMenuSearch && inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func enterMenuSearch(directly: Bool = false) {
        let ownWindow = behindLauncherOwnWindow
        let externalPID = behindLauncherExternalPID
        reset()
        behindLauncherOwnWindow = ownWindow
        behindLauncherExternalPID = externalPID
        menuSearchOpenedDirectly = directly
        setFilter(.menuItems, query: "")
    }

    func cancelMenuSearchTask() {
        menuSnapshotTask?.cancel()
        menuSnapshotTask = nil
        menuSnapshotTargetPID = nil
    }

    func menuItemShortcutLabel(for result: SearchResult) -> String? {
        guard result.target.kind == "application-menu-item" else { return nil }
        return menuSnapshot?.entry(for: result.target.identifier)?.shortcut
    }

    func menuItemTopLevelMenu(for result: SearchResult) -> String? {
        guard result.target.kind == "application-menu-item" else { return nil }
        return menuSnapshot?.entry(for: result.target.identifier)?.path.first
    }

    func menuItemPathLabel(for result: SearchResult) -> String? {
        guard result.target.kind == "application-menu-item" else { return nil }
        guard let entry = menuSnapshot?.entry(for: result.target.identifier) else {
            return result.subtitle.isEmpty ? nil : result.subtitle
        }
        if isMenuSearchBrowsing {
            guard entry.path.count > 1 else { return nil }
            return entry.path.dropFirst().joined(separator: " › ")
        }
        let crumb = entry.breadcrumb
        return crumb.isEmpty ? nil : crumb
    }

    var menuSearchApplicationName: String? {
        if let name = menuSnapshot?.applicationName, !name.isEmpty { return name }
        guard let pid = resolvedMenuTargetPID,
              let running = NSRunningApplication(processIdentifier: pid),
              !running.isTerminated,
              let name = running.localizedName,
              !name.isEmpty else { return nil }
        return name
    }

    var menuSearchApplicationPath: String? {
        if let path = menuSnapshot?.applicationPath, !path.isEmpty { return path }
        guard let pid = resolvedMenuTargetPID,
              let running = NSRunningApplication(processIdentifier: pid),
              !running.isTerminated,
              let path = running.bundleURL?.path,
              !path.isEmpty else { return nil }
        return path
    }

    var resolvedMenuTargetPID: pid_t? {
        if let pid = behindLauncherExternalPID,
           pid > 0,
           pid != getpid(),
           let running = NSRunningApplication(processIdentifier: pid),
           !running.isTerminated {
            return pid
        }
        return ToolService.frontmostExternalApplicationPID()
    }

    func menuPermissionPromptResult() -> SearchResult {
        SearchResult(
            source: .keyword,
            target: TargetRef(kind: "application-menu-permission", identifier: "accessibility"),
            title: L10n.text("需要辅助功能权限以搜索应用菜单", table: .launcher),
            subtitle: L10n.text("按回车前往系统权限设置", table: .launcher),
            actions: [.open],
            score: 100
        )
    }

    func searchMenuItems() {
        batches = []
        guard menuAccessibilityChecker() else {
            cancelMenuSearchTask()
            menuSnapshot = nil
            isSearching = false
            remainingSearchProviders = 0
            direct = [menuPermissionPromptResult()]
            status = nil
            publish()
            return
        }

        guard let targetPID = resolvedMenuTargetPID else {
            cancelMenuSearchTask()
            menuSnapshot = nil
            isSearching = false
            remainingSearchProviders = 0
            direct = []
            status = L10n.text("当前没有可读取菜单的前台应用", table: .launcher)
            publish()
            return
        }

        if let cached = menuSnapshot, cached.processIdentifier == targetPID {
            isSearching = false
            remainingSearchProviders = 0
            applyMenuSnapshot(cached)
            return
        }

        // Reuse an in-flight capture for the same target app while the user refines their query,
        // so typing never spawns overlapping AX traversals, while leaving or hiding cancels immediately.
        if menuSnapshotTask != nil, menuSnapshotTargetPID == targetPID {
            isSearching = true
            remainingSearchProviders = 1
            direct = []
            status = nil
            publish()
            return
        }

        cancelMenuSearchTask()
        menuSnapshot = nil
        menuSnapshotTargetPID = targetPID
        isSearching = true
        remainingSearchProviders = 1
        direct = []
        status = nil
        publish()

        let loader = menuSnapshotLoader
        menuSnapshotTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.menuSnapshotTargetPID == targetPID {
                    self.menuSnapshotTask = nil
                    self.menuSnapshotTargetPID = nil
                }
            }
            do {
                let snapshot = try await loader(targetPID)
                guard let self, !Task.isCancelled, self.filter == .menuItems else { return }
                self.menuSnapshot = snapshot
                self.isSearching = false
                self.remainingSearchProviders = 0
                self.applyMenuSnapshot(snapshot)
            } catch is CancellationError {
                return
            } catch ApplicationMenuSearchError.accessibility {
                guard let self, !Task.isCancelled, self.filter == .menuItems else { return }
                self.menuSnapshot = nil
                self.isSearching = false
                self.remainingSearchProviders = 0
                self.direct = [self.menuPermissionPromptResult()]
                self.status = nil
                self.publish()
            } catch {
                guard let self, !Task.isCancelled, self.filter == .menuItems else { return }
                self.menuSnapshot = nil
                self.isSearching = false
                self.remainingSearchProviders = 0
                self.direct = []
                self.status = L10n.text("无法读取当前应用菜单，请重试", table: .launcher)
                self.publish()
            }
        }
    }

    private func applyMenuSnapshot(_ snapshot: ApplicationMenuSnapshot) {
        direct = ApplicationMenuSnapshot.results(from: snapshot.entries, query: inputText)
        if direct.isEmpty {
            status = snapshot.entries.isEmpty
                ? L10n.text("该应用没有可用的菜单项", table: .launcher)
                : L10n.text("没有匹配的菜单项", table: .launcher)
        } else {
            status = nil
        }
        publish()
    }

    func executeMenuItem(_ result: SearchResult) {
        guard let snapshot = menuSnapshot else { return }
        let itemID = result.target.identifier
        let appModel = app
        let executor = menuItemExecutor
        onWillHide()
        onHide()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            do {
                try await executor(itemID, snapshot)
            } catch ApplicationMenuSearchError.accessibility {
                let alert = AppDialog.make()
                alert.messageText = L10n.text("执行应用菜单需要辅助功能权限，请在系统设置中允许 Asky", table: .launcher)
                alert.addButton(withTitle: L10n.text("前往系统权限"))
                alert.addButton(withTitle: L10n.text("好")).keyEquivalent = "\u{1b}"
                NSApp.activate()
                if await AppDialog.present(alert) == .alertFirstButtonReturn {
                    appModel.openSettings(.permissions)
                }
            } catch {
                // Target app closed or menu item became unavailable after snapshot.
            }
        }
    }
}
