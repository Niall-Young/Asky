import Combine
import SwiftUI
import ToolService

enum BrowserSearchOption: String, CaseIterable {
    case bookmarks, tabs, history

    var title: String {
        switch self {
        case .bookmarks: L10n.text("书签搜索", table: .plugins)
        case .tabs: L10n.text("标签页搜索", table: .plugins)
        case .history: L10n.text("历史记录搜索", table: .plugins)
        }
    }

    var selection: WritableKeyPath<BrowserSearchSettings, Set<SearchBrowser>> {
        switch self {
        case .bookmarks: \.bookmarkEnabled
        case .tabs: \.tabsEnabled
        case .history: \.historyEnabled
        }
    }
}

/// Only a user-initiated switch change can present a permission dialog.
@MainActor
struct BrowserSearchAuthorization {
    let app: AppModel
    let browser: SearchBrowser
    let scheme: ColorScheme
    var chooseFolder: (SearchBrowser, Bool) async -> Data? = ToolService.chooseChromeBookmarkFolder
    var confirmPrivateTabs: (SearchBrowser) async -> Bool = confirmTabs
    var automation: (SearchBrowser, Bool) async -> PermissionState = { await $0.automationPermission(request: $1) }
    var running: (SearchBrowser) -> Bool = { $0.isRunning }
    var openAutomationSettings: () throws -> Void = { try SystemPermissions.openSettings(.automation) }

    // A user request belongs to this selection, not the lifetime of the expanded settings row.
    @discardableResult
    func start(_ option: BrowserSearchOption, completion: @escaping () -> Void) -> Task<Void, Never> {
        let revision = app.chromeRevision
        return Task {
            defer { completion() }
            guard revision == app.chromeRevision else { return }
            await enable(option)
        }
    }

    func enable(_ option: BrowserSearchOption) async {
        guard !Task.isCancelled, app.chromeEnabled, app.browserSearch.enabled.contains(browser) else { return }
        // A legacy or revoked grant can leave a saved selection behind an off switch.
        // Cancelling a retry must not reactivate it when the folder later becomes readable.
        if app.browserSearch[keyPath: option.selection].contains(browser) {
            app.browserSearch[keyPath: option.selection].remove(browser)
        }
        let revision = app.chromeRevision
        func current() -> Bool {
            !Task.isCancelled && app.chromeRevision == revision && app.chromeEnabled && app.browserSearch.enabled.contains(browser)
        }
        var next = app.browserSearch
        var chromeAccess = app.settings.chromeBookmarkFolderAccess
        switch option {
        case .bookmarks:
            if await bookmarkState(next, chromeAccess) != .authorized {
                guard current(), let grant = await chooseFolder(browser, false), current() else { return }
                if browser == .chrome { chromeAccess = grant }
                else { next.folders[browser] = grant }
                guard await bookmarkState(next, chromeAccess) == .authorized else { return }
            }
        case .history:
            var state = await historyState(next, chromeAccess)
            if state != .authorized {
                guard current(), let grant = await chooseFolder(browser, true), current() else { return }
                next.historyFolders[browser] = grant
                state = await historyState(next, chromeAccess)
            }
            if browser == .safari, state == .denied, current(),
               await SystemPermissions.state(.fullDiskAccess) != .authorized {
                guard current(), await PermissionAuthorizationWindow.shared.requestFullDiskAccess(colorScheme: scheme),
                      current() else { return }
                state = await historyState(next, chromeAccess)
            }
            guard state == .authorized else {
                if current() { app.settingsToast.showError(L10n.text("无法读取历史记录", table: .plugins)) }
                return
            }
        case .tabs:
            guard running(browser) else {
                app.settingsToast.showError(L10n.format("请先打开 %@，再授权", table: .plugins, browser.name))
                return
            }
            if browser.mayIncludePrivateTabs {
                guard await confirmPrivateTabs(browser), current() else { return }
            }
            var permission = await automation(browser, false)
            guard current() else { return }
            if permission == .denied {
                // The nonactivating Launcher can become key without activating Asky.
                let center = NotificationCenter.default
                let returns = center.publisher(for: NSApplication.didBecomeActiveNotification)
                    .merge(with: center.publisher(for: NSWindow.didBecomeKeyNotification)
                        .filter { $0.object is LauncherPanel })
                    .values
                do { try openAutomationSettings() }
                catch {
                    app.settingsToast.showError(L10n.text("操作未完成", table: .plugins))
                    return
                }
                for await _ in returns { break }
                guard current() else { return }
                permission = await automation(browser, false)
            } else if permission == .notDetermined {
                permission = await automation(browser, true)
            }
            guard permission == .authorized else { return }
        }
        guard current() else { return }
        // Commit the selection and its verified grant only after all prompts have succeeded.
        next[keyPath: option.selection].insert(browser)
        if chromeAccess != app.settings.chromeBookmarkFolderAccess { app.settings.chromeBookmarkFolderAccess = chromeAccess }
        app.browserSearch = next
        if option == .bookmarks { await app.refreshChromeBookmarkAccess() }
        if option == .history { await app.refreshBrowserHistoryAccess() }
    }

    @concurrent private func bookmarkState(_ settings: BrowserSearchSettings, _ access: Data?) async -> ChromeBookmarkService.AccessState {
        settings.bookmarkAccess(for: browser, chromeAccess: access)
    }

    @concurrent private func historyState(_ settings: BrowserSearchSettings, _ access: Data?) async -> BrowserHistoryService.AccessState {
        settings.historyAccess(for: browser, chromeAccess: access)
    }

    private static func confirmTabs(_ browser: SearchBrowser) async -> Bool {
        let alert = AppDialog.make()
        alert.messageText = L10n.format("开启 %@ 标签页搜索？", table: .plugins, browser.name)
        alert.informativeText = L10n.format("%@ 可能会将无痕浏览中的标签页一并提供给 Asky。标签页信息仅用于本机搜索，不会保存到历史记录或提供给 AI", table: .plugins, browser.name)
        alert.addButton(withTitle: L10n.text("开启", table: .launcher))
        alert.addButton(withTitle: L10n.text("取消")).keyEquivalent = "\u{1b}"
        return await AppDialog.present(alert) == .alertFirstButtonReturn
    }
}
