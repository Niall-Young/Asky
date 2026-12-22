import AppKit
import Carbon.HIToolbox
import Contracts
import Foundation
import ToolService

struct ApplicationsLauncherDomain: LauncherDomainHandler {
    static let showPackageContentsShortcut = LauncherActionShortcut(
        code: UInt32(kVK_ANSI_I),
        modifiers: UInt32(optionKey | cmdKey),
        label: "⌥⌘ I"
    )
    static let copyBundleIDShortcut = LauncherActionShortcut(
        code: UInt32(kVK_ANSI_C),
        modifiers: UInt32(controlKey | cmdKey),
        label: "⌃⌘ C"
    )
    static let configureAliasShortcut = LauncherActionShortcut(
        code: UInt32(kVK_ANSI_Comma),
        modifiers: UInt32(shiftKey | cmdKey),
        label: "⇧⌘ ,"
    )
    static let configureHotKeyShortcut = LauncherActionShortcut(
        code: UInt32(kVK_ANSI_Comma),
        modifiers: UInt32(optionKey | cmdKey),
        label: "⌥⌘ ,"
    )
    static let forceQuitShortcut = LauncherActionShortcut(
        code: UInt32(kVK_ANSI_Q),
        modifiers: UInt32(controlKey | optionKey | shiftKey),
        label: "⌃⌥⇧ Q"
    )
    static let restartShortcut = LauncherActionShortcut(
        code: UInt32(kVK_ANSI_R),
        modifiers: UInt32(cmdKey),
        label: "⌘ R"
    )
    static let hideFromSearchShortcut = LauncherActionShortcut(
        code: UInt32(kVK_ANSI_D),
        modifiers: UInt32(controlKey | shiftKey | cmdKey),
        label: "⌃⇧⌘ D"
    )

    static func isApplicationResult(_ result: SearchResult) -> Bool {
        if result.source == .app { return true }
        return result.target.kind == "launcher-alias" && result.primaryAction == .open
    }

    func primaryAction(for result: SearchResult, action: ResultAction, in model: LauncherModel) -> LauncherAction? {
        guard Self.isApplicationResult(result), action == .open else { return nil }
        let path = result.target.identifier
        return LauncherAction(
            title: "打开应用",
            icon: "arrow.up.right",
            actionIcon: .applicationBundle(path: path),
            shortcut: model.actionPreferences.shortcut(.execute).label,
            kind: .result(action)
        )
    }

    func secondaryActions(for result: SearchResult, in model: LauncherModel) -> [LauncherAction]? {
        guard Self.isApplicationResult(result) else { return nil }
        _ = model.applicationStateRevision
        let path = result.target.identifier
        let url = URL(fileURLWithPath: path)
        let bundleID = ToolService.applicationBundleIdentifier(at: url)
        let isSelf = ToolService.isCurrentApplication(at: url)
        let isRunning = !isSelf && ToolService.isApplicationRunning(at: url)

        var actions: [LauncherAction] = []

        // Group 1: Copy operations (preserves indices 0..2 for copy / path / filename)
        if result.actions.contains(.revealInFinder) {
            actions.append(LauncherAction(
                title: "拷贝",
                icon: "copy",
                shortcut: model.actionPreferences.shortcut(.copyFile).label,
                kind: .copyFile,
                group: .copy,
                searchKeywords: ["copy", "拷贝"]
            ))
            actions.append(LauncherAction(
                title: "复制路径",
                icon: "doc.on.clipboard",
                shortcut: model.actionPreferences.copyPathHotKey.label,
                kind: .copyPath,
                group: .copy,
                searchKeywords: ["path", "copy path", "路径"]
            ))
            actions.append(LauncherAction(
                title: "复制文件名",
                icon: "doc.on.clipboard",
                shortcut: model.actionPreferences.shortcut(.copyName).label,
                kind: .copyFileName,
                group: .copy,
                searchKeywords: ["name", "filename", "名称", "文件名"]
            ))
        }
        if let bundleID {
            actions.append(LauncherAction(
                title: "复制 Bundle ID",
                icon: "doc.on.clipboard",
                shortcut: Self.copyBundleIDShortcut.label,
                kind: .copyBundleID(bundleID),
                group: .copy,
                searchKeywords: ["bundle", "identifier", "id", "copy bundle"]
            ))
        }

        // Group 2: Finder & Package inspection
        if result.actions.contains(.revealInFinder) {
            if result.primaryAction != .revealInFinder {
                actions.append(LauncherAction(
                    action: .revealInFinder,
                    source: result.source,
                    shortcut: model.actionPreferences.revealInFinderHotKey.label,
                    group: .finder
                ))
            }
            actions.append(LauncherAction(
                title: "展示文件信息",
                icon: "info.circle",
                shortcut: model.actionPreferences.shortcut(.fileInfo).label,
                kind: .showFileInfo,
                group: .finder,
                searchKeywords: ["info", "get info", "finder", "简介", "信息"]
            ))
            actions.append(LauncherAction(
                title: "显示包内容",
                icon: "package",
                shortcut: Self.showPackageContentsShortcut.label,
                kind: .showPackageContents,
                group: .finder,
                searchKeywords: ["package", "contents", "bundle", "包内容"]
            ))
        }

        // Group 3: Launcher configuration (Alias & Global Hotkey)
        let hasAlias = model.app.preferences.hasApplicationAlias(forPath: path)
        actions.append(LauncherAction(
            title: hasAlias ? "编辑应用别名" : "设置应用别名",
            icon: hasAlias ? "edit-3" : "gearshape",
            shortcut: Self.configureAliasShortcut.label,
            kind: .configureAppAlias(path),
            group: .configure,
            searchKeywords: ["alias", "configure", "别名"]
        ))
        let hasHotKey = model.app.preferences.applicationHotKey(forPath: path) != nil
        actions.append(LauncherAction(
            title: hasHotKey ? "编辑全局快捷键" : "设置全局快捷键",
            icon: hasHotKey ? "edit-3" : "gearshape",
            shortcut: Self.configureHotKeyShortcut.label,
            kind: .configureAppHotKey(path),
            group: .configure,
            searchKeywords: ["hotkey", "shortcut", "keybinding", "快捷键", "热键"]
        ))

        // Group 4: Process lifecycle & root search visibility
        if isRunning {
            actions.append(LauncherAction(
                title: "隐藏应用",
                icon: "eye.slash",
                shortcut: LauncherModel.hideWindowAppShortcut.label,
                kind: .hideApplication(path),
                group: .process,
                searchKeywords: ["hide", "隐藏"]
            ))
            actions.append(LauncherAction(
                title: "退出应用",
                icon: "power",
                shortcut: LauncherModel.quitWindowAppShortcut.label,
                kind: .quitApplication(path),
                group: .process,
                searchKeywords: ["quit", "exit", "close", "退出", "关闭"]
            ))
            actions.append(LauncherAction(
                title: "强制退出应用",
                icon: "octagon.exclamationmark",
                shortcut: Self.forceQuitShortcut.label,
                kind: .forceQuitApplication(path),
                group: .process,
                searchKeywords: ["force quit", "kill", "强制退出", "强退"]
            ))
            actions.append(LauncherAction(
                title: "重启应用",
                icon: "arrow.clockwise",
                shortcut: Self.restartShortcut.label,
                kind: .restartApplication(path),
                group: .process,
                searchKeywords: ["restart", "relaunch", "reload", "重启"]
            ))
        }
        if !isSelf {
            actions.append(LauncherAction(
                title: "在搜索中隐藏",
                icon: "eye.slash",
                shortcut: Self.hideFromSearchShortcut.label,
                kind: .hideApplicationFromSearch(path),
                group: .process,
                searchKeywords: ["disable", "hide", "ignore", "屏蔽", "停用", "隐藏"]
            ))
        }

        return actions
    }

    func performLauncherAction(_ action: LauncherAction, for result: SearchResult?, in model: LauncherModel) -> Bool {
        switch action.kind {
        case .showPackageContents:
            return model.showSelectedApplicationPackageContents(for: result)
        case .copyBundleID(let bundleID):
            return model.copyApplicationBundleID(bundleID)
        case .configureAppAlias(let path):
            model.onHide()
            model.app.editApplicationAlias(path: path)
            return true
        case .configureAppHotKey(let path):
            model.onHide()
            model.app.editApplicationHotKey(path: path)
            return true
        case .hideApplication(let path):
            let url = URL(fileURLWithPath: path)
            if ToolService.hideLauncherApplication(at: url) {
                model.applicationStateRevision &+= 1
                model.onHide()
            }
            return true
        case .quitApplication(let path):
            let url = URL(fileURLWithPath: path)
            let name = Self.displayName(for: result, path: path)
            if ToolService.quitLauncherApplication(at: url) {
                model.applicationStateRevision &+= 1
                model.onHide()
                model.showToast(L10n.format("已退出 %@", table: .launcher, name), kind: .success)
            }
            return true
        case .forceQuitApplication(let path):
            let url = URL(fileURLWithPath: path)
            let name = Self.displayName(for: result, path: path)
            if ToolService.forceQuitLauncherApplication(at: url) {
                model.applicationStateRevision &+= 1
                model.onHide()
                model.showToast(L10n.format("已强制退出 %@", table: .launcher, name), kind: .success)
            }
            return true
        case .restartApplication(let path):
            let url = URL(fileURLWithPath: path)
            let name = Self.displayName(for: result, path: path)
            model.onHide()
            Task { @MainActor in
                do {
                    try await ToolService.restartLauncherApplication(at: url)
                    model.applicationStateRevision &+= 1
                    model.showToast(L10n.format("已重启 %@", table: .launcher, name), kind: .success)
                } catch {
                    model.showToast(error.localizedDescription, kind: .error)
                }
            }
            return true
        case .hideApplicationFromSearch(let path):
            let name = Self.displayName(for: result, path: path)
            model.hideApplicationFromSearch(path: path, displayName: name)
            return true
        default:
            return false
        }
    }

    private static func displayName(for result: SearchResult?, path: String) -> String {
        if let result, result.source == .app, !result.title.isEmpty {
            return result.title
        }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }
}

extension LauncherModel {
    func handleApplicationActionShortcut(_ event: NSEvent) -> Bool {
        guard let result = selectedActionResult,
              ApplicationsLauncherDomain.isApplicationResult(result) else { return false }
        let path = result.target.identifier
        let url = URL(fileURLWithPath: path, isDirectory: true)

        if ApplicationsLauncherDomain.showPackageContentsShortcut.matches(event) {
            if !event.isARepeat {
                closeActionsMenu()
                _ = showSelectedApplicationPackageContents(for: result)
            }
            return true
        }
        if ApplicationsLauncherDomain.copyBundleIDShortcut.matches(event),
           let bundleID = ToolService.applicationBundleIdentifier(at: url) {
            if !event.isARepeat {
                closeActionsMenu()
                _ = copyApplicationBundleID(bundleID)
            }
            return true
        }
        if ApplicationsLauncherDomain.configureAliasShortcut.matches(event) {
            if !event.isARepeat {
                closeActionsMenu()
                onHide()
                app.editApplicationAlias(path: path)
            }
            return true
        }
        if ApplicationsLauncherDomain.configureHotKeyShortcut.matches(event) {
            if !event.isARepeat {
                closeActionsMenu()
                onHide()
                app.editApplicationHotKey(path: path)
            }
            return true
        }
        let hideFromSearch = ApplicationsLauncherDomain.hideFromSearchShortcut.matches(event)
        guard hideFromSearch || Self.hideWindowAppShortcut.matches(event) || Self.quitWindowAppShortcut.matches(event)
            || ApplicationsLauncherDomain.forceQuitShortcut.matches(event)
            || ApplicationsLauncherDomain.restartShortcut.matches(event) else { return false }
        guard !ToolService.isCurrentApplication(at: url) else { return false }
        if hideFromSearch {
            if !event.isARepeat {
                closeActionsMenu()
                let name = result.source == .app ? result.title : url.deletingPathExtension().lastPathComponent
                hideApplicationFromSearch(path: path, displayName: name)
            }
            return true
        }
        guard ToolService.isApplicationRunning(at: url) else { return false }
        if Self.hideWindowAppShortcut.matches(event) {
            if !event.isARepeat {
                performLauncherAction(LauncherAction(title: "", icon: "eye.slash", shortcut: nil, kind: .hideApplication(path)))
            }
            return true
        }
        if Self.quitWindowAppShortcut.matches(event) {
            if !event.isARepeat {
                performLauncherAction(LauncherAction(title: "", icon: "power", shortcut: nil, kind: .quitApplication(path)))
            }
            return true
        }
        if ApplicationsLauncherDomain.forceQuitShortcut.matches(event) {
            if !event.isARepeat {
                performLauncherAction(LauncherAction(title: "", icon: "xmark", shortcut: nil, kind: .forceQuitApplication(path)))
            }
            return true
        }
        if ApplicationsLauncherDomain.restartShortcut.matches(event) {
            if !event.isARepeat {
                performLauncherAction(LauncherAction(title: "", icon: "arrow.clockwise", shortcut: nil, kind: .restartApplication(path)))
            }
            return true
        }
        return false
    }

    @discardableResult
    func showSelectedApplicationPackageContents(for result: SearchResult?) -> Bool {
        guard let target = result ?? selectedActionResult,
              ApplicationsLauncherDomain.isApplicationResult(target) else { return false }
        let url = URL(fileURLWithPath: target.target.identifier)
        closeActionsMenu()
        if ToolService.showApplicationPackageContents(at: url) {
            onHide()
            return true
        }
        return false
    }

    @discardableResult
    func copyApplicationBundleID(_ bundleID: String) -> Bool {
        closeActionsMenu()
        guard ToolService.copyPluginText(bundleID) else {
            showToast(L10n.text("复制失败", table: .plugins), kind: .error)
            return false
        }
        onHide()
        showToast(L10n.text("已复制 Bundle ID", table: .launcher), kind: .success)
        return true
    }

    func hideApplicationFromSearch(path: String, displayName: String) {
        let previousSelection = selection
        app.preferences.hideApplication(path: path)
        update()
        selection = min(previousSelection, max(0, results.count - 1))
        showToast(L10n.format("已在搜索中隐藏 %@", table: .launcher, displayName), kind: .success)
    }
}
