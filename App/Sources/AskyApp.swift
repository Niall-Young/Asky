import AppKit
import UserNotifications
import SwiftUI
import Resources
import Carbon.HIToolbox
import ToolService
import LocalStore
import Contracts
import Router
import ScreenshotCore

#if !ASKY_STATUS_MENU_TEST
@main
#endif
@MainActor
enum AskyMain {
    static func main() {
        #if DEBUG
        // Reject a diagnostic launched outside the isolated runner before AppKit
        // can persist anything to the real Debug defaults domain.
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--test-") || $0.hasPrefix("--diagnose-") || $0 == "--offscreen" }),
           !LocalStore.hasIsolatedHome {
            NSLog("Asky tests require an isolated HOME and CFFIXED_USER_HOME")
            return
        }
        #endif
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        _ = delegate
    }
}

/// Build once. During tracking AppKit only needs changed checkmarks and key equivalents.
@MainActor
final class StatusMenu: NSMenu {
    private var updates: [() -> Void] = []

    func bind(_ item: NSMenuItem, checked: @escaping () -> Bool) {
        updates.append {
            let state: NSControl.StateValue = checked() ? .on : .off
            if item.state != state { item.state = state }
        }
    }

    func bind(_ item: NSMenuItem, shortcut: @escaping () -> LauncherActionShortcut?) {
        var previous: LauncherActionShortcut?
        updates.append {
            let current = shortcut()
            guard current != previous else { return }
            previous = current
            let key = current?.menuKeyEquivalent ?? ""
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = key.isEmpty ? [] : current?.modifierFlags ?? []
        }
    }

    func refresh() {
        for update in updates { update() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel!
    private var launcher: LauncherController!
    private var operationHost: AppLauncherOperations?
    private var launcherModel: LauncherModel!
    private var agentWindow: AgentWindowController!
    private var notepadWindow: NotepadWindowController!
    private var screenshotCoordinator: ScreenshotCoordinator!
    private var systemActionsMenuBar: SystemActionsMenuBarController!
    private var replyNotifications: AgentReplyNotifications?
    private var clipboard: ClipboardMonitor!
    private var lastActivationRefresh: ContinuousClock.Instant?
    private let pluginBackground = PluginBackground()
    private var snippetExpander: SnippetExpansionService?
    private var reminders: ProactiveReminders!
    private let windowDragSnap = WindowDragSnapMonitor()
    private var activeWindowRoomRestoreTask: Task<OpenRouteOutcome, Never>?
    private var statusItem: NSStatusItem?
    private lazy var notepadMenu = makeNotepadStatusMenu(model: model)
    private lazy var systemActionsMenu = makeSystemActionsStatusMenu()
    private var notepadStatusItem: NSStatusItem?
    private var systemActionsStatusItem: NSStatusItem?
    private var onboardingWindow: OnboardingWindowController?
    private var settingsWindow: SettingsWindowController!
    private var pressure: MemoryPressureMonitor?
    private var appearanceObserver: AppAppearanceObserver?
    private let termination = ApplicationTermination()
    private let dockVisibility = DockVisibilityController()
    private let windowPresentation = WindowPresentation.shared
    private var handlingCommandLink = false
    private var pendingExternalURLs = AskyPendingURLBuffer()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDialogPresenter.installIfNeeded()
        #if DEBUG
        if CommandLine.arguments.contains("--diagnose-launcher") {
            runLauncherPresentationDiagnostic()
            return
        }
        if CommandLine.arguments.contains("--test-banner") || CommandLine.arguments.contains("--test-notification") {
            // Preview only: no app data, permissions, scheduler or AI runtime are started.
            ReminderBannerCenter.shared.showPreview()
            return
        }
        if CommandLine.arguments.contains("--test-confirmations") {
            // Exercise the real shared UI without starting the model or executing tools.
            NSApp.setActivationPolicy(.regular)
            let previewWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
                                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
            previewWindow.isReleasedWhenClosed = false
            previewWindow.title = "Asky"
            previewWindow.center()
            previewWindow.makeKeyAndOrderFront(nil)
            let confirmations = ConfirmationCenter()
            Task { @MainActor in
                defer { previewWindow.close() }
                let reference = AppDialog.make()
                reference.messageText = "Save this message as a draft?"
                reference.informativeText = "This message has not been sent and contains unsaved changes. You can save it as a draft to work on later."
                reference.addButton(withTitle: "Save")
                reference.addButton(withTitle: "Delete")
                reference.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
                NSApp.activate()
                _ = await AppDialog.present(reference, for: previewWindow)
                let previews: [(String, CallerOrigin)] = [
                    ("skill_run", .agent(sessionID: "preview")),
                    ("calendar_update_event", .agent(sessionID: "preview")),
                    ("messages_prepare_draft", .agent(sessionID: "preview")),
                    ("notes_append", .mcp(instanceID: "preview"))
                ]
                for (tool, origin) in previews {
                    let decision = await confirmations.present(ConfirmationRequest(
                        requestID: UUID().uuidString, tool: tool,
                        target: tool == "skill_run" ? #"lark-cli wiki spaces node-create --data '{"title":"示例"}'"#
                            : tool == "calendar_update_event" ? "日程「产品评审」"
                            : tool == "messages_prepare_draft" ? "小李" : "备忘录「项目想法」",
                        changes: tool == "skill_run" ? ["工作目录：~"]
                            : tool == "calendar_update_event" ? ["地点：3 号会议室 → 5 号会议室"]
                            : tool == "messages_prepare_draft" ? ["草稿：我周末来看你。"]
                            : ["追加：下周先完成登录页面。"],
                        note: "这是预览，点击确认不会执行真实操作",
                        argumentsDigest: "preview", origin: origin,
                        title: tool == "skill_run" ? "运行 lark-cli" : nil))
                    print("confirmation-preview \(tool): \(decision.rawValue)")
                }
                for title in ["安装可信插件", "安装新版本？", "图片下载失败"] {
                    let alert = AppDialog.make()
                    alert.messageText = NSLocalizedString(title, comment: "")
                    alert.informativeText = "样式预览：不会安装、更新或下载"
                    alert.addButton(withTitle: NSLocalizedString("好", comment: ""))
                    NSApp.activate()
                    _ = await AppDialog.present(alert)
                }
                NSApp.terminate(nil)
            }
            return
        }
        #endif
        guard !AppInstallationPrompt.handleLaunchIfNeeded() else { return }
        let firstLaunch = OnboardingLaunch.pending()
        do { model = try AppModel() } catch {
            if LocalStore.isCorruptionError(error),
               let recovered = Self.handleCorruptedDatabaseLaunch(error: error) {
                model = recovered
            } else {
                let alert = AppContentAlert.detailed(details: ["\(error)"])
                alert.messageText = NSLocalizedString("Asky 无法打开本地数据", comment: "")
                _ = AppDialogPresenter.shared.runStartupAlert(alert)
                NSApp.terminate(nil)
                return
            }
        }
        ContentPreviewWindow.shared.bindShortcuts(to: model)
        ContentPreviewWindow.quick.bindShortcuts(to: model)
        WindowDiagnostics.shared.configure(root: model.store.root)
        WindowDiagnostics.shared.record("app-launch", extra: [
            ("dock", model.preferences.showDockIcon ? "1" : "0"),
            ("menuBar", model.preferences.showMenuBarIcon ? "1" : "0"),
            ("loginInit", model.preferences.hasInitializedLoginItem ? "1" : "0"),
        ])
        do { try model.initializeLaunchAtLogin() }
        catch { NSLog("Unable to initialize launch at login: %@", error.localizedDescription) }
        LaunchAtLoginModel.shared.refresh()
        AppAppearance.apply(model.preferences.appearance)
        appearanceObserver = AppAppearanceObserver { [weak self] in
            guard let self else { return }
            AppAppearance.apply(self.model.preferences.appearance)
            self.settingsWindow?.refreshAppearanceIfLoaded()
        }
        model.onOpenSettings = { [weak self] in self?.openSettings() }
        settingsWindow = SettingsWindowController(app: model)
        settingsWindow.onOpenChange = { [weak self] open in
            self?.dockVisibility.settingsOpen = open
        }
        dockVisibility.onDowngradeToAccessory = { [weak self] in
            self?.windowPresentation.notePolicyDowngradeToAccessory()
        }
        dockVisibility.showDockIcon = model.preferences.showDockIcon
        model.onDockIconVisibilityChange = { [weak self] visible in
            self?.dockVisibility.showDockIcon = visible
        }
        EditMenu.install()
        launcherModel = LauncherModel(app: model)
        notepadWindow = NotepadWindowController(app: model)
        model.notepadModel.onAddToChat = { [weak self] text in
            guard let self else { return }
            let draft = agentWindow.model.draft
            notepadWindow.hide()
            agentWindow.showPrefilling(prompt: draft.isEmpty ? text : draft + "\n\n" + text)
        }
        launcherModel.onOpenNotepad = { [weak self] command in self?.openNotepad(command) }
        launcherModel.onOpenNotepadNote = { [weak self] id in self?.notepadWindow.showNote(id: id) }
        launcher = LauncherController(model: launcherModel)
        launcher.onOpenSettings = { [weak self] in self?.openSettings() }
        #if DEBUG
        StorybookWindow.shared.onWillOpen = { [weak self] in self?.launcher.hide() }
        StorybookWindow.shared.onOpenChange = { [weak self] open in
            self?.dockVisibility.storybookOpen = open
        }
        #endif
        launcherModel.onOpenNewChat = { [weak self] in self?.openNewAgentConversation() }
        agentWindow = AgentWindowController(model: AgentModel(app: model), presentation: windowPresentation)
        clipboard = ClipboardMonitor(app: model)
        screenshotCoordinator = ScreenshotCoordinator(
            app: model,
            agentWindow: agentWindow,
            clipboard: clipboard,
            resolveTargetExternalApp: { [weak self] preferredPID in
                self?.resolveExternalAppForWindowCapture(preferredExternalPID: preferredPID)
            }
        ) { [weak self] in
            self?.launcher.hide()
        }
        model.toolHostBox.captureHost = screenshotCoordinator
        operationHost = AppLauncherOperations(dispatcher: commandDispatcher, agent: agentWindow.model, capture: screenshotCoordinator)
        model.toolHostBox.operationHost = operationHost
        launcherModel.onExecuteScreenshot = { [weak self] command, afterHiding, preferredExternalPID in
            self?.screenshotCoordinator.execute(
                command,
                afterHidingLauncher: afterHiding,
                preferredExternalPID: preferredExternalPID
            )
        }
        agentWindow.model.resolveLinkableExternalApp = { [weak self] in
            self?.windowPresentation.linkableExternalApplication
        }
        agentWindow.model.onLinkExternalAppWindow = { [weak self] app in
            self?.screenshotCoordinator.linkExternalAppWindow(app)
        }
        let notifications = AgentReplyNotifications(shouldNotify: { [weak self] in
            guard let self, self.model.settings.agentReplyNotifications == true else { return false }
            return !self.agentWindow.isFocused
        }, openReply: { [weak self] id in
            self?.openAgent()
            self?.agentWindow.model.revealNotifiedReply(id)
        })
        replyNotifications = notifications
        UNUserNotificationCenter.current().delegate = notifications
        agentWindow.model.onReplyCompleted = { [weak notifications] id in
            notifications?.post(replyID: id)
        }
        launcherModel.ownSearchWindows = { [weak self] in
            guard let self else { return [] }
            return [self.agentWindow.window, self.settingsWindow.window].compactMap { window in
                guard let window else { return nil }
                return LauncherWindowSnapshot.OwnWindow(
                    window, application: "Asky",
                    title: window.title.isEmpty ? L10n.text("Asky 设置") : window.title
                ) { [presentation = self.windowPresentation] target in
                    presentation.show(target, level: target.level)
                }
            }
        }
        model.onModelAuthenticationStarted = { [weak self] in
            self?.agentWindow.prepareForAuthentication()
        }
        model.onModelAuthenticationFinished = { [weak self] in
            self?.agentWindow.restoreAfterAuthentication()
        }
        launcherModel.onAskAI = { [weak self] prompt in
            self?.launcher.hide()
            self?.agentWindow.show(prompt: prompt)
        }
        launcherModel.onAskAIHandoff = { [weak self] handoff in
            self?.launcher.hide()
            self?.agentWindow.show(handoff: handoff)
        }
        launcher.clipboard.onPinImage = { [weak self] itemID in
            Task { _ = await self?.screenshotCoordinator.pinClipboardImage(historyID: itemID) }
        }
        launcher.clipboard.onAskAIHandoff = { [weak self] handoff in
            self?.launcher.hide()
            self?.agentWindow.show(handoff: handoff)
        }

        model.voiceInputController.onPermissionPrompt = { [weak self] in
            self?.model.hotKeyManager?.releaseVoicePress()
        }
        model.hotKeyManager = HotKeyManager(app: model, performRelease: { [weak self] id in
            if id == .global(.voiceInput) { self?.model.voiceInputController.release() }
        }) { [weak self] in self?.performHotKey($0) }
        model.hotKeyManager?.syncAll()
        model.onBrowserCommandChange = { [weak self] in
            self?.launcherModel.chromeConfigurationChanged(commandsOnly: true)
        }
        model.onChromeConfigurationChange = { [weak self] in
            guard let self else { return }
            launcherModel.chromeConfigurationChanged()
        }
        model.onRestoreWindowRoom = { [weak self] room in
            self?.restoreWindowRoom(room)
        }
        model.onHotKeyRecordingChange = { [weak self] recording in
            self?.model.hotKeyManager?.setPaused(recording)
            self?.snippetExpander?.setPaused(recording)
        }
        installStatusItem()
        installNotepadStatusItem()
        installSystemActionsStatusItem()
        model.onMenuBarIconVisibilityChange = { [weak self] visible in
            self?.statusItem?.isVisible = visible
        }
        model.onNotepadMenuBarIconVisibilityChange = { [weak self] visible in
            self?.notepadStatusItem?.isVisible = visible
        }
        model.onSystemActionsMenuBarIconVisibilityChange = { [weak self] visible in
            self?.systemActionsStatusItem?.isVisible = visible
            if !visible { self?.systemActionsMenuBar?.hide() }
        }
        model.onWindowDragSnapChange = { [weak self] in
            guard let self else { return }
            windowDragSnap.configure(model.preferences)
        }
        windowDragSnap.configure(model.preferences)
        clipboard.start()
        syncPluginBackground()
        model.onLauncherFeaturesChange = { [weak self] in
            guard let self else { return }
            launcherModel.rebuildProviders()
            syncPluginBackground()
            if !model.preferences.windowManagementEnabled {
                activeWindowRoomRestoreTask?.cancel()
                activeWindowRoomRestoreTask = nil
            }
            if !model.preferences.contactsEnabled, case .contact = launcherModel.activeForm { launcherModel.closeForm() }
            if !model.preferences.snippetsEnabled, launcherModel.snippetForm != nil { launcherModel.snippetForm = nil }
            if !model.preferences.notepadEnabled { notepadWindow.hide(force: true) }
            if !model.preferences.screenshotEnabled { screenshotCoordinator.dismissTransientUI() }
            if !model.preferences.systemActionsEnabled {
                systemActionsMenuBar?.hide()
                launcherModel.systemActionProbeTask?.cancel()
                launcherModel.nowPlayingTransportTask?.cancel()
                launcherModel.nowPlayingProbeTask?.cancel()
                launcherModel.nowPlayingSnapshot = nil
                launcherModel.systemActionStates = [:]
            }
            if (launcherModel.filter == .files && !model.isSearchCommandEnabled("files"))
                || (launcherModel.storedInputState.terminal && !model.isSearchCommandEnabled("terminal"))
                || (launcherModel.filter == .colorHistory && !model.preferences.colorPickerEnabled)
                || (launcherModel.filter == .contacts && !model.preferences.contactsEnabled)
                || (launcherModel.filter == .snippets && !model.preferences.snippetsEnabled)
                || (launcherModel.filter == .notepadSearch && !model.preferences.notepadEnabled)
                || (launcherModel.filter == .windowManagement && !model.preferences.windowManagementEnabled)
                || (launcherModel.filter == .systemActions && !model.preferences.systemActionsEnabled)
                || (launcherModel.filter == .plugins && !model.preferences.pluginsEnabled) {
                launcherModel.setFilter(.all, query: "")
            } else if launcher.isVisible, launcherModel.pluginUI == nil {
                launcherModel.update()
            }
            if !model.preferences.pluginsEnabled {
                launcherModel.pluginTask?.cancel()
                launcherModel.pluginRunID = nil
                launcherModel.pluginScope = nil
                launcherModel.pluginText = ""
            }
        }
        model.onLauncherPopToRootBehaviorChange = { [weak self] in
            self?.launcher.refreshPopToRootSchedule()
        }
        model.onOpenLauncherForm = { [weak self] form in
            guard let self else { return }
            self.launcher.expireSuspendedSessionIfNeeded()
            if case .calendar(let incoming) = form, let incomingID = incoming.draftSourceID,
               case .calendar(let existing) = self.launcherModel.activeForm, existing.draftSourceID == incomingID {
                self.launcher.showCommand()
                return
            }
            guard !self.launcherModel.isConfirmingPluginCommand else { return }
            if case .calendar(let existing) = self.launcherModel.activeForm, existing.saving { return }
            if !self.launcher.isVisible {
                self.launcher.discardSuspendedSession()
            }
            if self.launcherModel.activeForm != nil {
                if case .calendar(let incoming) = form, incoming.draftSourceID != nil {
                    self.launcherModel.closeActionsMenu()
                    self.launcherModel.activeForm = nil
                } else {
                    return
                }
            }
            if case .contact = form, !self.model.preferences.contactsEnabled { return }
            if case .snippet = form, !self.model.preferences.snippetsEnabled { return }
            self.launcherModel.closeActionsMenu()
            self.launcherModel.activeForm = form
            self.launcher.showCommand()
        }
        model.onQuickActionsChange = { [weak self] in
            guard let self else { return }
            self.model.quickActionRunner.dismiss()
            if self.launcher.isVisible { self.launcherModel.update() }
        }
        model.onSystemSettingsEnabledChange = { [weak self] in
            guard let self else { return }
            if self.launcherModel.filter == .systemSettings && !self.model.preferences.systemSettingsEnabled {
                self.launcherModel.setFilter(.all, query: "")
            } else if self.launcher.isVisible {
                self.launcherModel.update()
            }
        }
        model.onLauncherVisibilityChange = { [weak self] in
            guard let self else { return }
            self.launcherModel.apps.setHiddenPaths(self.model.preferences.hiddenApplicationPaths)
            self.launcherModel.shortcuts.setHiddenNames(self.model.preferences.hiddenShortcutNames)
            if self.launcher.isVisible { self.launcherModel.update() }
        }
        model.onSnippetsConfigChange = { [weak self] in self?.syncSnippetExpander() }
        model.onOpenRouteFromTool = { [weak self] rawURL in
            guard let self, case .success(let route) = AskyURLRoute.parse(
                rawURL, terminalKeyword: self.model.settings.terminalCommandKeyword
            ) else { return .notFound }
            return await self.performExternalURLRoute(route)
        }
        model.onOpenChatFromTool = { [weak self] prompt, _, startNew in
            guard let self else { return false }
            self.launcher.hide()
            self.agentWindow.showPrefilling(prompt: prompt, startNewConversation: startNew)
            return self.agentWindow.isVisible
        }
        model.toolHostBox.setFileIndex(launcherModel.files.localIndex)
        model.onSearchAppsFromTool = { [weak self] query, limit in
            guard let self else { return [] }
            let results = await self.launcherModel.apps.search(query, limit: limit)
            return results.map { item in
                [
                    "kind": "app",
                    "id": .string(item.target.identifier),
                    "title": .string(item.title),
                    "subtitle": .string(item.subtitle),
                ]
            }
        }
        NotificationCenter.default.addObserver(forName: .askySnippetsDidChangeFromTool, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.notifySnippetsChangedFromTool()
                if self?.launcher.isVisible == true {
                    self?.launcherModel.update()
                }
            }
        }
        syncSnippetExpander()
        reminders = ProactiveReminders(app: model)
        model.onSettingsChange = { [weak self] in
            self?.reminders.schedule()
            if let files = self?.launcherModel.files {
                Task.detached(priority: .utility) { files.refreshIndex() }
            }
        }
        let files = launcherModel.files
        files.localIndex.onBuildStatusChanged = { [weak model, weak index = files.localIndex] in
            Task { @MainActor in
                guard let index else { return }
                model?.fileIndexStatus = index.buildStatus
                if !index.buildStatus.isIndexing { model?.fileIndexRevision &+= 1 }
            }
        }
        model.fileIndex = files.localIndex
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: nil) { [weak files] _ in
                files?.refreshIndex()
            }
        }
        model.fileIndexStatus = files.localIndex.buildStatus
        model.onRebuildFileIndex = { files.rebuildIndex() }
        model.onCancelFileIndex = { files.cancelRebuild() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let files = self.launcherModel?.files else { return }
                let now = ContinuousClock.now
                if let lastActivationRefresh = self.lastActivationRefresh, now - lastActivationRefresh < .seconds(30) { return }
                self.lastActivationRefresh = now
                Task.detached(priority: .utility) { files.refreshIndex() }
            }
        }
        model.onConfigurationImported = { [weak self] in self?.resyncAfterConfigurationImport() }
        model.updater.isQuiet = { [weak self] in self?.isQuietForUpdate ?? false }
        ToolService.removeStaleAppUpdates()
        pressure = MemoryPressureMonitor { [weak self] critical in
            Task { @MainActor in self?.handleMemoryPressure(critical: critical) }
        }
        #if DEBUG
        StorybookWindow.shared.restore()
        if CommandLine.arguments.contains("--test-clipboard") {
            launcher.clipboard.suppressAutoDismiss = true
            launcher.showClipboard(query: ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_TEST_QUERY"] ?? "")
        }
        #endif
        Task {
            await model.start()
            model.cloudSync.start()
            reminders.start()
        }
        if let firstLaunch { showOnboarding(firstLaunch) }
        let queuedURLs = pendingExternalURLs.markReadyAndDrain()
        if !queuedURLs.isEmpty {
            Task { @MainActor [weak self] in
                self?.handleExternalURLs(queuedURLs)
            }
        }
    }

    private static func handleCorruptedDatabaseLaunch(error: Error) -> AppModel? {
        let alert = AppContentAlert.detailed(
            message: L10n.text("为避免数据丢失，Asky 会将损坏的旧数据库完整备份到 CorruptedBackups 文件夹后再重建启动"),
            details: [error.localizedDescription])
        alert.alertStyle = .critical
        alert.messageText = L10n.text("Asky 本地数据库可能已损坏")
        alert.addDeliberateButton(L10n.text("备份旧数据并重建启动"), risk: .destructive)
        alert.addButton(withTitle: L10n.text("在访达中打开数据文件夹"))
        alert.addButton(withTitle: L10n.text("退出"))
        switch AppDialogPresenter.shared.runStartupAlert(alert) {
        case .alertFirstButtonReturn:
            do {
                let recovered = try LocalStore.quarantineAndRecreate(root: LocalStore.defaultRoot)
                NSLog("Recovered corrupted database; backup moved to %@", recovered.backupDirectory.path)
                return try AppModel()
            } catch {
                let failure = AppContentAlert.detailed(details: ["\(error)"])
                failure.alertStyle = .critical
                failure.messageText = L10n.text("Asky 无法打开本地数据")
                _ = AppDialogPresenter.shared.runStartupAlert(failure)
                return nil
            }
        case .alertSecondButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting([LocalStore.defaultRoot])
            return nil
        default:
            return nil
        }
    }

    func handleMemoryPressure(critical: Bool) {
        launcher?.hide()
        notepadWindow?.releaseIfHidden()
        ClipboardAccess.purgeAllCaches()
        ToolService.purgeIconCaches()
        ChatEmojiGlyphCache.shared.purge()
        ChatMathRenderer.purgeCache()
        ChatLinkCard.purgeImageCache()
        GeneratedFilePreviewCache.shared.purge()
        LauncherActionAppIconCache.purge()
        ScreenshotBackdropStore.shared.purge()
        PreviewGradients.purge()
        ShareCardBackdropCache.shared.purge()
        if critical {
            ChatMarkdownCaches.purge()
            Task { await ChatImageService.shared.purgeDataCache() }
        }
        if let agentWindow, !agentWindow.isVisible {
            agentWindow.releaseIfIdle()
        }
    }

    #if DEBUG
    /// Isolated renderer cold start: no live providers, permissions, updater or agent startup.
    private func runLauncherPresentationDiagnostic() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--diagnostic-root"), args.indices.contains(index + 1),
              args[index + 1].hasPrefix("/") else {
            NSLog("--diagnose-launcher requires an absolute --diagnostic-root")
            NSApp.terminate(nil)
            return
        }
        do {
            LauncherPresentationTrace.start()
            LauncherPresentationTrace.record("process-ready")
            model = try AppModel(root: URL(filePath: args[index + 1]))
            NSApp.appearance = NSAppearance(named: args.contains("--diagnostic-dark") ? .darkAqua : .aqua)
            launcherModel = LauncherModel(app: model, searchProviders: [])
            launcher = LauncherController(model: launcherModel)
            // Recording must not stop when another app owns focus during a test run.
            launcher.onOpenSettings = {}
            let displayID = args.firstIndex(of: "--diagnostic-screen").flatMap { index in
                args.indices.contains(index + 1) ? UInt32(args[index + 1]) : nil
            }
            let screen = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == displayID
            }
            Task { @MainActor in
                self.launcher.show(on: screen)
                try? await Task.sleep(for: .milliseconds(350))
                self.launcher.hide()
                try? await Task.sleep(for: .milliseconds(100))
                self.launcher.show(on: screen)
                try? await Task.sleep(for: .milliseconds(350))
                self.launcher.hide()
                NSApp.terminate(nil)
            }
        } catch {
            NSLog("Launcher diagnostic failed: %@", error.localizedDescription)
            NSApp.terminate(nil)
        }
    }
    #endif

    /// Silent relaunch only when nothing is open, running or waiting for the user.
    private var isQuietForUpdate: Bool {
        #if DEBUG
        if dockVisibility.storybookOpen { return false }
        #endif
        if onboardingWindow?.isOpen == true { return false }
        return !launcher.isVisible
            && !agentWindow.isVisible && !agentWindow.model.isRunning
            && !model.quickActionRunner.isActive
            && settingsWindow?.isVisible != true
            && model.confirmations.queue.isEmpty
            && !ContentPreviewWindow.shared.isVisible && !ContentPreviewWindow.quick.isVisible
            && PermissionAuthorizationWindow.shared.window?.isVisible != true
            && !model.terminal.isRunning && !model.isMCPBusy
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let readyURLs = pendingExternalURLs.receive(urls)
        guard !readyURLs.isEmpty else { return }
        handleExternalURLs(readyURLs)
    }

    #if ASKY_STATUS_MENU_TEST
    func configureReopenTest(model: AppModel, launcher: LauncherController, settings: SettingsWindowController) {
        self.model = model
        self.launcher = launcher
        settingsWindow = settings
    }
    var onReopenRequest: ((NSWindow?) -> Void)?
    #endif

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard model != nil else { return true }
        if sender.isHidden { _ = WindowPresentation.prepareForPresentation() }
        let target = windowPresentation.reopenTarget(in: sender)
        WindowDiagnostics.shared.record("app-reopen", window: target, extra: [
            ("hasVisible", flag ? "1" : "0"),
            ("settingsVisible", settingsWindow?.isVisible == true ? "1" : "0"),
            ("agentVisible", agentWindow?.isVisible == true ? "1" : "0"),
        ])
        if let target {
            windowPresentation.reopenWindow {
                launcher.hide(preservingState: true)
                if let onboardingWindow, target.delegate === onboardingWindow {
                    onboardingWindow.show(presentation: windowPresentation)
                } else if target === settingsWindow?.window {
                    settingsWindow.show(presentation: windowPresentation)
                } else {
                    windowPresentation.show(target, level: target.level)
                }
                #if ASKY_STATUS_MENU_TEST
                onReopenRequest?(target)
                #endif
            }
            return false
        }
        windowPresentation.reopenNonActivatingSurface { [weak self] in
            self?.openLauncher()
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if DEBUG
        if CommandLine.arguments.contains("--diagnose-launcher") { return .terminateNow }
        #endif
        guard let model else { return .terminateNow }
        return termination.request(prepare: { [self] in
            pluginBackground.stop()
            model.cloudSync.stop()
            model.stopForTermination()
            settingsWindow?.close()
            appearanceObserver?.stop()
            appearanceObserver = nil
            windowDragSnap.stop()
            clipboard?.stop()
            model.hotKeyManager?.unregisterAll()
            model.hotKeyManager = nil
            activeWindowRoomRestoreTask?.cancel()
            activeWindowRoomRestoreTask = nil
            pressure = nil // MemoryPressureMonitor cancels the dispatch source in deinit.
            model.quickActionRunner.dismiss()
            snippetExpander?.stop()
            notepadWindow?.hide(force: true)
            screenshotCoordinator?.dismissTransientUI()
            model.notepadModel.flushPendingSave(wait: true)
            launcher?.hide()
            reminders?.stop()
            model.confirmations.rejectAll()
        }) {
            async let commands: Void = ToolService.shutdownCommandProcesses()
            await model.shutdown()
            await commands
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if model != nil { LaunchAtLoginModel.shared.refresh() }
        snippetExpander?.refreshPermissionState()
        model?.cloudSync.handleAppDidBecomeActive()
        Task { [weak self] in await self?.model?.refreshBrowserHistoryAccess() }
    }

    private func performHotKey(_ id: ShortcutBindingID) {
        WindowDiagnostics.shared.record("hotkey-fired", extra: [("binding", id.diagnosticName)])
        switch id {
        case .global(.launcher):
            if onboardingWindow?.handleLauncherHotKey() == true { return }
            launcher.toggle()
        case .global(.windowSearch): launcher.toggleWindowSearch()
        case .global(.clipboard): launcher.toggleClipboard()
        case .global(.agent): openNewAgentConversation()
        case .global(.voiceInput): model.pressVoiceShortcut(in: agentWindow)
        case .menuSearch: openMenuSearch()
        case .panel(let panel): openPanel(panel)
        case .windowCommand(let command): handleWindowCommandHotKey(command)
        case .windowRoom(let room): handleWindowRoomHotKey(room)
        case .systemSetting(let pane):
            guard launcherModel.activeForm == nil, model.preferences.systemSettingsEnabled,
                  model.preferences.isSystemSettingEnabled(pane) else { return }
            if launcher.isVisible { launcher.hide() }
            if !ToolService.openSystemSetting(pane) {
                WindowRoomHUD.shared.show(L10n.text("无法打开此系统设置项", table: .systemSettings), kind: .error)
            }
        case .settingsPage(let raw):
            guard launcherModel.activeForm == nil, let tab = SettingsTab(rawValue: raw),
                  model.preferences.isSettingsPageCommandVisible(tab) else { return }
            launcher.hide()
            SettingsPageCommands.open(tab, in: model)
        case .applicationHotKey(let path):
            guard launcherModel.activeForm == nil, !model.preferences.isApplicationHidden(path: path) else { return }
            if launcher.isVisible { launcher.hide() }
            let mode = model.preferences.applicationHotKeyMode
            Task {
                let url = URL(filePath: path)
                do {
                    try await ToolService.toggleOrLaunchApplication(at: url, mode: mode)
                } catch is CancellationError {
                    return
                } catch {
                    WindowRoomHUD.shared.show(L10n.format("无法打开应用“%@”", url.deletingPathExtension().lastPathComponent), kind: .error)
                }
            }
        case .quickAction(let id):
            guard launcherModel.activeForm == nil else { return }
            model.quickActionRunner.dismiss()
            let target = launcher.isVisible ? launcherModel.snippetPasteTarget : ClipboardPasteTarget.capture()
            launcherModel.runQuickAction(id: id, target: target)
        case .pluginCommand(let id):
            guard launcherModel.activeForm == nil, !launcherModel.isConfirmingPluginCommand,
                  model.preferences.pluginsEnabled,
                  let entry = model.uiPlugins.lazy.flatMap(\.availableCommands).first(where: { $0.id == id }) else { return }
            if entry.command.mode != .noView {
                launcher.showCommand()
                launcherModel.setFilter(.all, query: "")
            }
            launcherModel.enterPlugin(entry, text: "")
        case .snippet(let id):
            guard launcherModel.activeForm == nil, model.preferences.snippetsEnabled,
                  let item = model.snippets.first(where: { $0.id == id && $0.enabled }) else { return }
            if !launcher.isVisible { launcherModel.capturePasteTarget(ClipboardPasteTarget.capture()) }
            launcherModel.runSnippet(item, direct: !launcher.isVisible)
            if launcherModel.snippetForm != nil { launcher.showCommand() }
        case .local: break
        }
    }

    private func syncPluginBackground() {
        let plugins = model.preferences.pluginsEnabled ? model.uiPlugins : []
        pluginBackground.sync(model: launcherModel, plugins: plugins) { [weak self] entry in
            guard let self, self.model.preferences.pluginsEnabled,
                  self.launcherModel.activeForm == nil, !self.launcherModel.isConfirmingPluginCommand else { return }
            self.launcher.showCommand()
            self.launcherModel.setFilter(.all, query: "")
            self.launcherModel.enterPlugin(entry, text: "")
        }
    }

    private func syncSnippetExpander() {
        guard let model else { return }
        guard model.preferences.snippetsEnabled else {
            snippetExpander?.stop()
            snippetExpander = nil
            return
        }
        if snippetExpander == nil {
            let expander = SnippetExpansionService()
            expander.shouldSkipFrontmostContext = { [weak self] in
                if NSApp.isActive && self?.onboardingWindow?.isOpen == true { return true }
                return self?.launcher.isVisible == true ||
                    (NSApp.isActive && self?.settingsWindow?.isVisible == true)
            }
            expander.makeContext = { [weak self] snippet, library in
                self?.model.snippetContext(snippet, library: library) ?? SnippetRenderContext()
            }
            expander.requestArguments = { [weak self] name, arguments, submit in
                guard let self, !self.launcher.isVisible else { return }
                self.launcher.showCommand()
                self.launcherModel.snippetForm = SnippetForm(name: name, arguments: arguments, direct: true, completion: submit)
            }
            expander.setPaused(model.hotKeyManager?.isPaused == true)
            snippetExpander = expander
        }
        snippetExpander?.configure(
            enabled: model.preferences.snippetAutoExpandEnabled,
            snippets: model.snippets,
            excludedBundleIDs: model.settings.clipboardExcludedApps,
            formats: SnippetRenderContext().formats
        )
    }

    private func resyncAfterConfigurationImport() {
        guard let model else { return }
        AppAppearance.apply(model.preferences.appearance)
        settingsWindow?.refreshAppearanceIfLoaded()
        reminders?.schedule()
        model.cloudSync.notifyLocalChange(.snippets)
        model.cloudSync.notifyLocalChange(.settings)
    }

    private func resolveExternalAppForWindowCapture(preferredExternalPID: pid_t?) -> NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let fallbackPreferredPID = preferredExternalPID
            ?? launcherModel.behindLauncherExternalPID
            ?? windowPresentation.linkableExternalApplication?.processIdentifier
        let primaryMaxY = ScreenshotCaptureEngine.primaryScreenMaxY(from: NSScreen.screens)
        let candidates = ScreenshotCaptureEngine.currentWindowCandidates(
            primaryMaxY: primaryMaxY,
            excludingPIDs: [ownPID],
            excludingWindowIDs: []
        )
        if let targetPID = ScreenshotTargetWindowResolver.resolveTargetPID(
            ownPID: ownPID,
            frontmostPID: frontmostPID,
            preferredExternalPID: fallbackPreferredPID,
            candidates: candidates
        ), let running = NSRunningApplication(processIdentifier: targetPID), !running.isTerminated {
            return running
        }
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           !frontmost.isTerminated,
           frontmost.processIdentifier != ownPID {
            return frontmost
        }
        if let preferredPID = fallbackPreferredPID,
           preferredPID != ownPID,
           let running = NSRunningApplication(processIdentifier: preferredPID),
           !running.isTerminated {
            return running
        }
        return windowPresentation.linkableExternalApplication
    }

    private func openPanel(_ panel: PanelCommand) {
        if case .command(let id, _) = panel,
           let screenshotCommand = ScreenshotCommand(rawValue: id) {
            screenshotCoordinator.execute(screenshotCommand, afterHidingLauncher: false)
            return
        }
        guard panel.isAvailable(in: model), launcherModel.activeForm == nil else { return }
        guard !launcherModel.isConfirmingPluginCommand else { return }
        switch panel {
        case .command, .systemAction:
            if case .command(let id, _) = panel, id == NotepadCommand.search.rawValue {
                launcher.toggleLauncherFilter(.notepadSearch)
                return
            }
            let kind: AskyCommandLink.Kind = if case .systemAction = panel { .systemAction } else { .command }
            Task { @MainActor in
                let command = await commandDispatcher.resolve(AskyCommandLink(kind, panel.id))
                guard launcherModel.activeForm == nil, !launcherModel.isConfirmingPluginCommand,
                      panel.isAvailable(in: model) else { return }
                await command?.run()
            }
        case .terminal:
            launcher.showCommand(query: model.settings.terminalCommandKeyword + " ")
        case .shortcutAlias(_, let name):
            launcherModel.runShortcut(name)
        case .quicklink(let id):
            guard let item = model.preferences.activeQuicklinks.first(where: { $0.id == id }) else { return }
            launcher.showCommand(query: "")
            if item.supportsQuery { launcherModel.enterQuicklink(item, text: "") }
            else { launcherModel.openQuicklink(item, query: "") }
        case .contactsCreate:
            launcher.showCommand(query: "")
            launcherModel.createContact(direct: false)
        case .contactsManage:
            launcherModel.manageContacts()
        case .snippetCreate:
            let target = launcher.isVisible ? launcherModel.snippetPasteTarget : ClipboardPasteTarget.capture()
            launcherModel.editSnippet(nil, text: target.selectedText(), direct: false)
            launcher.showCommand(query: "")
        case .snippetManage:
            launcherModel.manageSnippets()
        case .notepad:
            notepadWindow.toggle()
        default:
            launcher.toggleLauncherFilter(panel.filter)
        }
    }

    private func openNotepad(_ command: NotepadCommand) {
        guard model.preferences.notepadEnabled else { return }
        switch command {
        case .open: notepadWindow.show()
        case .create: notepadWindow.showNewNote()
        case .search: launcher.showLauncherFilter(.notepadSearch)
        }
    }

    // MARK: Window Management HotKeys

    private func handleWindowCommandHotKey(_ command: WindowTilingCommandID) {
        guard model.preferences.windowManagementEnabled else { return }
        if launcher.isVisible, launcherModel.tileSelectedSearchWindow(command) { return }
        Task { _ = await performWindowCommand(command) }
    }

    private func performWindowCommand(_ command: WindowTilingCommandID) async -> OpenRouteOutcome {
        guard model.preferences.windowManagementEnabled else { return .featureDisabled(.windowManagement) }
        let options = model.preferences.windowTilingOptions
        do {
            if launcher.isVisible, launcherModel.filter == .windows, let result = launcherModel.selectedActionResult,
               result.target.kind == "application-window", let snapshot = launcherModel.windowSnapshot {
                try await ToolService.applyWindowTilingCommand(command, options: options,
                    forWindowID: result.target.identifier, in: snapshot)
                launcher.hide()
            } else if launcher.isVisible {
                let target = launcherModel.behindLauncherTarget
                launcher.hide()
                try await Task.sleep(for: .milliseconds(50))
                guard model.preferences.windowManagementEnabled else { return .featureDisabled(.windowManagement) }
                if let block = ToolAccess.denial(for: .windowManagement) { return block }
                try await ToolService.applyWindowTilingCommand(command, options: options,
                    ownWindow: target.ownWindow, externalPID: target.externalPID)
            } else {
                try await ToolService.applyWindowTilingCommandToFrontmost(command, options: options)
            }
            return .completed
        } catch WindowSearchError.accessibility {
            await presentWindowAccessibilityAlertIfNeeded()
            return .permissionDenied("accessibility")
        } catch WindowSpaceError.accessibility {
            await presentWindowAccessibilityAlertIfNeeded()
            return .permissionDenied("accessibility")
        } catch let error as WindowSpaceError {
            let message = L10n.text(error.messageKey)
            WindowRoomHUD.shared.show(message, kind: .error)
            return .failed(message)
        } catch is CancellationError {
            return .cancelled
        } catch {
            if command.movesWindowAcrossSpaces {
                let message = L10n.text("没有可调整的窗口")
                WindowRoomHUD.shared.show(message, kind: .error)
                return .failed(message)
            }
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Window Room HotKeys & Restoration

    private func handleWindowRoomHotKey(_ roomID: UUID) {
        guard model.preferences.windowManagementEnabled,
              let room = model.preferences.enabledWindowRoom(id: roomID) else { return }
        restoreWindowRoom(room)
    }

    @discardableResult
    private func restoreWindowRoom(_ room: WindowRoom) -> Task<OpenRouteOutcome, Never>? {
        guard model.preferences.windowManagementEnabled, model.preferences.enabledWindowRoom(id: room.id) != nil else { return nil }
        let options = model.preferences.windowTilingOptions
        if launcher.isVisible {
            launcher.hide()
        }
        activeWindowRoomRestoreTask?.cancel()
        activeWindowRoomRestoreTask = Task { @MainActor [weak self] in
            guard let self else { return .cancelled }
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return .cancelled }
            do {
                guard self.model.preferences.windowManagementEnabled else { return .featureDisabled(.windowManagement) }
                if let block = ToolAccess.denial(for: .windowManagement) { return block }
                guard self.model.preferences.enabledWindowRoom(id: room.id) == room else { return .cancelled }
                let report = try await WindowRoomHUD.shared.restore(room, options: options)
                return report.hasWarnings ? .failed(WindowRoomHUD.summaryMessage(for: report)) : .completed
            } catch WindowSearchError.accessibility {
                guard !Task.isCancelled else { return .cancelled }
                await self.presentWindowAccessibilityAlertIfNeeded()
                return .permissionDenied("accessibility")
            } catch is CancellationError {
                return .cancelled
            } catch {
                guard !Task.isCancelled else { return .cancelled }
                WindowRoomHUD.shared.show(
                    String(format: NSLocalizedString("无法恢复场景「%@」", comment: ""), room.name),
                    kind: .error
                )
                return .failed(error.localizedDescription)
            }
        }
        return activeWindowRoomRestoreTask
    }

    private func presentWindowAccessibilityAlertIfNeeded() async {
        await AccessibilityAlertPresenter.present(for: model)
    }

    // MARK: Menu bar

    static let statusPressEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(named: "StatusIcon")
        icon?.size = NSSize(width: 18, height: 18)
        icon?.isTemplate = true
        icon?.accessibilityDescription = "Asky"
        item.button?.image = icon
        item.button?.setAccessibilityLabel("Asky")
        let menu = makeStatusMenu(model: model)
        item.menu = menu
        // Warm AppKit's first key-equivalent layout before the first press.
        _ = menu.size
        item.isVisible = model.preferences.showMenuBarIcon
        statusItem = item
    }

    private func installNotepadStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(named: "NotepadStatusIcon")
        icon?.size = NSSize(width: 18, height: 18)
        icon?.isTemplate = true
        let label = L10n.text("记事本")
        icon?.accessibilityDescription = label
        item.button?.image = icon
        item.button?.toolTip = label
        item.button?.setAccessibilityLabel(label)
        item.button?.target = self
        item.button?.action = #selector(handleNotepadStatusItemClick(_:))
        item.button?.sendAction(on: Self.statusPressEvents)
        _ = notepadMenu.size
        item.isVisible = model.isNotepadMenuBarIconVisible
        notepadStatusItem = item
    }

    private func installSystemActionsStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(named: "SystemActionsStatusIcon")
        icon?.size = NSSize(width: 18, height: 18)
        icon?.isTemplate = true
        let label = L10n.text("系统动作")
        icon?.accessibilityDescription = label
        item.button?.image = icon
        item.button?.toolTip = label
        item.button?.setAccessibilityLabel(label)
        item.button?.target = self
        item.button?.action = #selector(handleSystemActionsStatusItemClick(_:))
        item.button?.sendAction(on: Self.statusPressEvents)
        _ = systemActionsMenu.size
        item.isVisible = model.isSystemActionsMenuBarIconVisible
        systemActionsStatusItem = item
        systemActionsMenuBar = SystemActionsMenuBarController(
            app: model,
            statusItemProvider: { [weak self] in self?.systemActionsStatusItem },
            onOpenLauncherSystemActions: { [weak self] in
                guard let self, self.model.preferences.systemActionsEnabled else { return }
                self.launcher.showLauncherFilter(.systemActions)
            }
        )
    }

    @objc private func handleSystemActionsStatusItemClick(_ sender: NSStatusBarButton) {
        guard model.preferences.systemActionsEnabled else { return }
        if Self.opensStatusMenu(NSApp.currentEvent) {
            systemActionsMenuBar.hide()
            presentStatusMenu(systemActionsMenu, for: systemActionsStatusItem, from: sender)
            return
        }
        systemActionsMenuBar.toggle()
    }

    static func opensStatusMenu(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        return event.type == .rightMouseDown || event.modifierFlags.contains(.control)
    }

    private func presentStatusMenu(_ menu: NSMenu, for item: NSStatusItem?, from button: NSStatusBarButton) {
        guard let item else { return }
        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }

    func makeSystemActionsStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        add(menu, "打开开关面板", #selector(openSystemActionsPanelFromStatusBar), table: .systemActions)
        add(menu, "在启动器中搜索系统动作", #selector(openSystemActionsSearchFromStatusBar), table: .systemActions)
        menu.addItem(.separator())
        add(menu, "自定义开关项…", #selector(openSystemActionsSettingsFromStatusBar), table: .systemActions)
        add(menu, "隐藏菜单栏图标", #selector(hideSystemActionsStatusItem), table: .systemActions)
        return menu
    }

    @objc private func openSystemActionsPanelFromStatusBar() {
        systemActionsMenuBar.show()
    }

    @objc private func openSystemActionsSearchFromStatusBar() {
        guard model.preferences.systemActionsEnabled else { return }
        launcher.showLauncherFilter(.systemActions)
    }

    @objc private func openSystemActionsSettingsFromStatusBar() {
        model.openSettings(.extensionModule(.systemActions, highlightID: "system-actions-menubar-items"))
    }

    @objc private func hideSystemActionsStatusItem() {
        model.preferences.showSystemActionsMenuBarIcon = false
    }

    @objc private func handleNotepadStatusItemClick(_ sender: NSStatusBarButton) {
        guard model.preferences.notepadEnabled else { return }
        if Self.opensStatusMenu(NSApp.currentEvent) {
            presentStatusMenu(notepadMenu, for: notepadStatusItem, from: sender)
            return
        }
        notepadWindow.toggle()
    }

    func makeNotepadStatusMenu(model: AppModel) -> StatusMenu {
        let menu = StatusMenu()
        menu.delegate = self
        menu.bind(add(menu, "打开记事本", #selector(openNotepadFromStatusBar)), shortcut: { model.preferences.notepadHotKey })
        add(menu, "新建笔记", #selector(createNoteFromStatusBar))
        add(menu, "搜索笔记", #selector(searchNotesFromStatusBar))
        menu.addItem(.separator())
        add(menu, "设置…", #selector(openNotepadSettingsFromStatusBar))
        add(menu, "隐藏菜单栏图标", #selector(hideNotepadStatusItem), table: .notepad)
        menu.refresh()
        return menu
    }

    @objc private func openNotepadFromStatusBar() {
        notepadWindow.show()
    }

    @objc private func createNoteFromStatusBar() {
        notepadWindow.showNewNote()
    }

    @objc private func searchNotesFromStatusBar() {
        openNotepad(.search)
    }

    @objc private func openNotepadSettingsFromStatusBar() {
        model.openSettings(.extensionModule(.notepad))
    }

    @objc private func hideNotepadStatusItem() {
        model.preferences.showNotepadMenuBarIcon = false
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === notepadStatusItem?.menu {
            notepadStatusItem?.menu = nil
        }
        if menu === systemActionsStatusItem?.menu {
            systemActionsStatusItem?.menu = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        (menu as? StatusMenu)?.refresh()
    }

    func makeStatusMenu(model: AppModel, login: LaunchAtLoginModel = .shared) -> StatusMenu {
        let menu = StatusMenu()
        menu.delegate = self
        menu.bind(add(menu, "打开启动器", #selector(openLauncher)), shortcut: { model.preferences.launcherHotKey })
        menu.bind(add(menu, "搜索窗口", #selector(openWindowSearch)), shortcut: { model.preferences.windowSearchHotKey })
        menu.bind(add(menu, "剪贴板历史", #selector(openClipboard)), shortcut: { model.preferences.clipboardHotKey })
        menu.bind(add(menu, "AI 对话", #selector(openAgent)), shortcut: { model.preferences.agentHotKey })
        menu.addItem(.separator())
        menu.bind(add(menu, "记录剪贴板历史", #selector(toggleClipboardRecording)), checked: { model.settings.clipboardEnabled })
        menu.bind(add(menu, "允许 AI 搜索公开网页", #selector(toggleWebSearch)), checked: { model.settings.webSearchEnabled != false })
        menu.bind(add(menu, "主动提醒", #selector(toggleProactiveReminders)), checked: { model.settings.proactiveReminders })
        let approval = submenu(menu, "AI 审批模式")
        for (option, title) in [(ApprovalMode.autoReview, "自动审批"), (.fullAccess, "完全访问")] {
            let item = add(approval, title, #selector(selectApprovalMode(_:)))
            item.representedObject = option.rawValue
            menu.bind(item, checked: { (model.settings.approvalMode ?? .autoReview) == option })
        }
        let appearance = submenu(menu, "外观")
        for (value, title) in [("system", "跟随系统"), ("light", "浅色"), ("dark", "深色")] {
            let item = add(appearance, title, #selector(selectAppearance(_:)))
            item.representedObject = value
            menu.bind(item, checked: { model.preferences.appearance == value })
        }
        menu.bind(add(menu, "登录时启动", #selector(toggleLaunchAtLogin(_:))), checked: { login.isEnabled })
        #if DEBUG
        add(menu, "Design System (设计系统画廊)", #selector(openDesignSystemStorybook))
        add(menu, "预览提醒卡片", #selector(previewReminderBanner))
        add(menu, "预览欢迎引导", #selector(previewOnboarding), table: .onboarding)
        menu.bind(add(menu, "预览未应用推荐快捷键横幅", #selector(toggleShortcutBannerPreview)),
                  checked: { model.settingsRouter.shortcutBannerPreview == .active })
        let quickBU = add(menu, "预览 QuickBU 运营横幅", #selector(toggleQuickBUPreview(_:)))
        quickBU.representedObject = model.quickBUSetup
        menu.bind(quickBU, checked: { model.quickBUSetup.previewBanner })
        #endif
        menu.addItem(.separator())
        add(menu, "设置…", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: NSLocalizedString("退出 Asky", comment: ""), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        hideAutomaticImage(quit)
        menu.refresh()
        return menu
    }

    /// macOS 27 auto-attaches SF Symbols to items whose (English) titles it recognizes, e.g. "Settings…".
    private func hideAutomaticImage(_ item: NSMenuItem) {
        if #available(macOS 27.0, *) { item.preferredImageVisibility = .hidden }
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "",
                     table: AppStringsTable = .localizable) -> NSMenuItem {
        let item = menu.addItem(withTitle: L10n.text(title, table: table), action: action, keyEquivalent: key)
        item.target = self
        hideAutomaticImage(item)
        return item
    }

    private func submenu(_ menu: NSMenu, _ title: String) -> NSMenu {
        let item = menu.addItem(withTitle: NSLocalizedString(title, comment: ""), action: nil, keyEquivalent: "")
        hideAutomaticImage(item)
        let sub = NSMenu()
        item.submenu = sub
        return sub
    }

    @objc private func toggleClipboardRecording() { model.settings.clipboardEnabled.toggle() }
    @objc private func toggleWebSearch() { model.settings.webSearchEnabled = model.settings.webSearchEnabled == false }
    @objc private func toggleProactiveReminders() { model.settings.proactiveReminders.toggle() }
    #if DEBUG
    @objc private func openDesignSystemStorybook() { StorybookWindow.shared.openGallery() }

    @objc private func toggleQuickBUPreview(_ sender: NSMenuItem) {
        (sender.representedObject as? QuickBUSetup)?.previewBanner.toggle()
    }

    @objc private func previewReminderBanner() { ReminderBannerCenter.shared.showPreview() }

    @objc private func previewOnboarding() { showOnboarding(nil) }

    @objc private func toggleShortcutBannerPreview() {
        let router = model.settingsRouter
        if router.shortcutBannerPreview == .active {
            router.shortcutBannerPreview = .off
        } else {
            router.shortcutBannerPreview = .active
            model.openSettings(.tab(.shortcuts, highlightID: "apply-recommended-shortcuts"))
        }
    }
    #endif

    private func showOnboarding(_ firstLaunch: OnboardingLaunch?) {
        launcher.hide()
        if onboardingWindow?.isOpen != true {
            onboardingWindow = OnboardingWindowController(app: model, launcher: launcher, firstLaunch: firstLaunch)
        }
        onboardingWindow?.show(presentation: windowPresentation)
    }

    @objc private func selectApprovalMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = ApprovalMode(rawValue: raw) else { return }
        model.settings.approvalMode = mode
    }
    @objc private func selectAppearance(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        model.preferences.appearance = value
    }
    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        LaunchAtLoginModel.shared.setEnabled(sender.state != .on) { status, error in
            guard let error else {
                if status == .requiresApproval { ToolService.openLoginItemSettings() }
                return
            }
            let alert = AppContentAlert.detailed(details: [error])
            alert.messageText = NSLocalizedString("无法更改登录时启动", comment: "")
            NSApp.activate()
            Task { @MainActor in await AppDialog.present(alert) }
        }
    }

    @objc private func openLauncher() {
        #if ASKY_STATUS_MENU_TEST
        onReopenRequest?(nil)
        #endif
        launcher.showSearch()
    }
    @objc private func openWindowSearch() { launcher.showWindowSearch() }
    @objc private func openMenuSearch() { launcher.toggleMenuSearch() }
    @objc private func openClipboard() { launcher.showClipboard() }
    @objc private func openAgent() {
        launcher.hide()
        agentWindow.show()
    }

    private func openNewAgentConversation() {
        launcher.hide()
        agentWindow.showNewConversation()
    }

    @objc private func openSettings() {
        launcher.hide()
        settingsWindow.show(presentation: windowPresentation)
    }

    // MARK: External URL Scheme (`asky://`)

    private func handleExternalURLs(_ urls: [URL]) {
        guard model != nil else { return }
        let terminalKeyword = model.settings.terminalCommandKeyword
        var lastValidRoute: AskyURLRoute?
        var lastRejection: AskyURLRouteError?
        for url in urls {
            #if DEBUG
            if StorybookWindow.handles(url) {
                openDesignSystemStorybook()
                continue
            }
            #endif
            switch AskyURLRoute.parse(url, terminalKeyword: terminalKeyword) {
            case .success(let route):
                lastValidRoute = route
            case .failure(.unsupportedScheme):
                continue
            case .failure(let error):
                lastRejection = error
            }
        }
        if let route = lastValidRoute {
            Task { @MainActor in
                let outcome = await performExternalURLRoute(route)
                if !outcome.succeeded && outcome != .pending && outcome != .cancelled {
                    WindowRoomHUD.shared.show(L10n.text("指令不可用或已停用"), kind: .warning)
                }
            }
        } else if let error = lastRejection {
            presentExternalURLRejection(error)
        }
    }

    private var commandDispatcher: CommandLinkDispatcher {
        CommandLinkDispatcher(app: model, model: launcherModel, launcher: launcher,
                              openNotepad: { [notepadWindow] command in
                                  await notepadWindow?.openFromRoute(create: command == .create) ?? .notFound
                              },
                              runScreenshot: { [screenshotCoordinator] command in
                                  await screenshotCoordinator?.executeFromRoute(command) ?? .notFound
                              },
                              settingsVisible: { [weak self] in self?.settingsWindow.isVisible == true },
                              chatVisible: { [weak self] in self?.agentWindow.isVisible == true },
                              restoreRoom: { [weak self] room in
                                  guard let task = self?.restoreWindowRoom(room) else { return .cancelled }
                                  return await task.value
                              },
                              performWindowCommand: performWindowCommand)
    }

    private func performExternalURLRoute(_ route: AskyURLRoute) async -> OpenRouteOutcome {
        guard !handlingCommandLink else { return .busy }
        handlingCommandLink = true
        defer { handlingCommandLink = false }
        let commandDispatcher = self.commandDispatcher
        if let block = commandDispatcher.denial(route) { return block }
        if launcherModel.activeForm != nil || launcherModel.isConfirmingPluginCommand || launcherModel.isConfirmingAction {
            return .busy
        }
        switch route {
        case .note(let id):
            return await notepadWindow.openFromRoute(id: id)
        case .command(let link):
            return await commandDispatcher.open(link)
        case .search(let query):
            launcher.showSearch(query: query)
            return commandDispatcher.shown(launcher.isVisible && !launcher.isClipboardActive)
        case .clipboard(let query):
            launcher.showClipboard(query: query)
            return commandDispatcher.shown(launcher.isVisible && launcher.isClipboardActive)
        case .windows(let query):
            if let block = await commandDispatcher.permissionDenial(.init(.command, "windows")) { return block }
            if let block = commandDispatcher.denial(route) { return block }
            launcher.showWindowSearch(query: query)
            return commandDispatcher.shown(launcher.isVisible && launcherModel.isWindowSearch)
        case .chat(let prompt, let startNewConversation):
            launcher.hide()
            agentWindow.showPrefilling(prompt: prompt, startNewConversation: startNewConversation)
            return commandDispatcher.shown(agentWindow.isVisible)
        case .settings(let tab):
            launcher.hide()
            if let tab { model.openSettings(.tab(tab.settingsTab)) }
            else { openSettings() }
            return commandDispatcher.shown(settingsWindow.isVisible)
        case .colorPicker:
            return await commandDispatcher.open(AskyCommandLink(.command, "colorPicker"))
        }
    }

    private func presentExternalURLRejection(_ error: AskyURLRouteError) {
        NSLog("Ignored external Asky URL: %@", String(describing: error))
        let message: String
        switch error {
        case .forbiddenTerminalCommand:
            message = L10n.text("出于安全原因，外部链接不能直接执行终端命令")
        case .queryTooLong:
            message = L10n.text("外部链接参数过长，已安全忽略")
        default:
            message = L10n.text("无法识别该 Asky 链接")
        }
        WindowRoomHUD.shared.show(message, kind: .warning)
    }
}
