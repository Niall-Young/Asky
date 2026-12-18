import AppKit
import SwiftUI
import Resources
import Carbon.HIToolbox
import ToolService
import Contracts
import Router

@main
@MainActor
enum AskyMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        _ = delegate
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel!
    private var launcher: LauncherController!
    private var launcherModel: LauncherModel!
    private var agentWindow: AgentWindowController!
    private var clipboard: ClipboardMonitor!
    private var clipboardHotKey: HotKey?
    private var quickActionHotKeys: [String: HotKey] = [:]
    private let pluginBackground = PluginBackground()
    private var pluginHotKeys: [String: HotKey] = [:]
    private var snippetHotKeys: [String: HotKey] = [:]
    private var snippetExpander: SnippetExpansionService?
    private var menuSearchHotKey: HotKey?
    private var panelHotKeys: [PanelCommand: HotKey] = [:]
    private var reminders: ProactiveReminders!
    private var hotKey: HotKey?
    private var windowSearchHotKey: HotKey?
    private var newAgentHotKey: HotKey?
    private var windowCommandHotKeys: [WindowTilingCommandID: HotKey] = [:]
    private var windowRoomHotKeys: [UUID: HotKey] = [:]
    private var applicationHotKeys: [String: HotKey] = [:]
    private var settingsPageHotKeys: [String: HotKey] = [:]
    private var systemSettingHotKeys: [SystemSettingID: HotKey] = [:]
    private var activeWindowRoomRestoreTask: Task<Void, Never>?
    private var lastWindowAccessibilityPromptAt: ContinuousClock.Instant?
    private var hotKeysPausedForRecording = false
    private var statusItem: NSStatusItem?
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
                reference.addButton(withTitle: "Delete").hasDestructiveAction = true
                reference.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
                NSApp.activate()
                _ = await AppDialog.present(reference, for: previewWindow)
                let previews: [(String, CallerOrigin)] = [
                    ("cli_lark_cli", .agent(sessionID: "preview")),
                    ("calendar_update_event", .agent(sessionID: "preview")),
                    ("messages_prepare_draft", .agent(sessionID: "preview")),
                    ("notes_append", .mcp(instanceID: "preview"))
                ]
                for (tool, origin) in previews {
                    let decision = await confirmations.present(ConfirmationRequest(
                        requestID: UUID().uuidString, tool: tool,
                        target: tool == "cli_lark_cli" ? #"lark-cli wiki spaces node-create --data '{"title":"示例"}'"#
                            : tool == "calendar_update_event" ? "日程「产品评审」"
                            : tool == "messages_prepare_draft" ? "小李" : "备忘录「项目想法」",
                        changes: tool == "cli_lark_cli" ? ["工作目录：~"]
                            : tool == "calendar_update_event" ? ["地点：3 号会议室 → 5 号会议室"]
                            : tool == "messages_prepare_draft" ? ["草稿：我周末来看你。"]
                            : ["追加：下周先完成登录页面。"],
                        note: "这是预览，点击确认不会执行真实操作",
                        argumentsDigest: "preview", origin: origin,
                        title: tool == "cli_lark_cli" ? "运行 lark-cli" : nil))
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
        do { model = try AppModel() } catch {
            let alert = AppDialog.make()
            alert.messageText = NSLocalizedString("Asky 无法打开本地数据", comment: "")
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
            return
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
        launcher = LauncherController(model: launcherModel)
        launcher.onOpenSettings = { [weak self] in self?.openSettings() }
        launcherModel.onOpenNewChat = { [weak self] in self?.openNewAgentConversation() }
        agentWindow = AgentWindowController(model: AgentModel(app: model), presentation: windowPresentation)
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
        launcher.clipboard.onAskAIHandoff = { [weak self] handoff in
            self?.launcher.hide()
            self?.agentWindow.show(handoff: handoff)
        }

        model.onHotKeyChange = { [weak self] code, modifiers in self?.registerHotKey(code: code, modifiers: modifiers) ?? false }
        _ = registerHotKey(code: model.preferences.hotKeyCode, modifiers: model.preferences.hotKeyModifiers)
        model.onWindowSearchHotKeyChange = { [weak self] code, modifiers in self?.registerWindowSearchHotKey(code: code, modifiers: modifiers) ?? false }
        _ = registerWindowSearchHotKey(code: model.preferences.windowSearchHotKeyCode, modifiers: model.preferences.windowSearchHotKeyModifiers)

        model.onClipboardHotKeyChange = { [weak self] code, modifiers in self?.registerClipboardHotKey(code: code, modifiers: modifiers) ?? false }
        _ = registerClipboardHotKey(code: model.preferences.clipboardHotKeyCode, modifiers: model.preferences.clipboardHotKeyModifiers)
        model.onAgentHotKeyChange = { [weak self] code, modifiers in self?.registerAgentHotKey(code: code, modifiers: modifiers) ?? false }
        _ = registerAgentHotKey(code: model.preferences.agentHotKeyCode, modifiers: model.preferences.agentHotKeyModifiers)
        model.onMenuSearchHotKeyChange = { [weak self] code, modifiers in
            self?.registerMenuSearchHotKey(code: code, modifiers: modifiers) ?? false
        }
        model.onMenuSearchHotKeyClear = { [weak self] in
            self?.menuSearchHotKey?.unregister()
            self?.menuSearchHotKey = nil
        }
        model.onMenuSearchHotKeySync = { [weak self] in self?.syncMenuSearchHotKey() }
        syncMenuSearchHotKey()
        model.onPanelHotKeyChange = { [weak self] panel, code, modifiers in
            self?.registerPanelHotKey(panel, code: code, modifiers: modifiers) ?? false
        }
        model.onPanelHotKeyClear = { [weak self] panel in
            self?.panelHotKeys.removeValue(forKey: panel)?.unregister()
        }
        model.onChromeConfigurationChange = { [weak self] in
            guard let self else { return }
            launcherModel.chromeConfigurationChanged()
        }
        model.onPanelHotKeysSync = { [weak self] in self?.syncPanelHotKeys() }
        syncPanelHotKeys()
        model.onWindowCommandHotKeyChange = { [weak self] command, code, modifiers in
            self?.registerWindowCommandHotKey(command, code: code, modifiers: modifiers) ?? false
        }
        model.onWindowCommandHotKeysSync = { [weak self] in self?.syncWindowCommandHotKeys() }
        syncWindowCommandHotKeys()
        model.onWindowRoomHotKeyChange = { [weak self] roomID, code, modifiers in
            self?.registerWindowRoomHotKey(roomID, code: code, modifiers: modifiers) ?? false
        }
        model.onHotKeyProbe = { [weak self] code, modifiers in
            self?.probeHotKeyAvailable(code: code, modifiers: modifiers) ?? false
        }
        model.onWindowRoomHotKeysSync = { [weak self] in self?.syncWindowRoomHotKeys() }
        model.onRestoreWindowRoom = { [weak self] room in
            self?.restoreWindowRoom(room)
        }
        syncWindowRoomHotKeys()
        // Resetting a local binding can free a key without going through the recorder.
        model.onLocalShortcutChange = { [weak self] in
            guard let self, !self.hotKeysPausedForRecording else { return }
            if self.menuSearchHotKey == nil, self.model.preferences.menuSearchHotKey != nil { self.syncMenuSearchHotKey() }
            self.syncPanelHotKeys()
            if !self.model.windowCommandHotKeyErrors.isEmpty { self.syncWindowCommandHotKeys() }
            if !self.model.windowRoomHotKeyErrors.isEmpty { self.syncWindowRoomHotKeys() }
            if !self.model.quickActionHotKeyErrors.isEmpty { self.syncQuickActionHotKeys() }
            self.syncPluginHotKeys()
            if !self.model.snippetHotKeyErrors.isEmpty, self.model.systemPlugins.active(.snippets) { self.syncSnippetHotKeys() }
            if !self.model.applicationHotKeyErrors.isEmpty { self.syncApplicationHotKeys() }
            if !self.model.settingsPageHotKeyErrors.isEmpty { self.syncSettingsPageHotKeys() }
            if !self.model.systemSettingHotKeyErrors.isEmpty { self.syncSystemSettingHotKeys() }
        }
        model.onHotKeyRecordingChange = { [weak self] recording in self?.setHotKeysPausedForRecording(recording) }
        installStatusItem()
        model.onMenuBarIconVisibilityChange = { [weak self] visible in
            self?.statusItem?.isVisible = visible
        }
        clipboard = ClipboardMonitor(app: model)
        clipboard.start()
        model.onPluginHotKeysChange = { [weak self] in self?.syncPluginHotKeys() }
        syncPluginHotKeys()
        syncPluginBackground()
        model.onSystemPluginsChange = { [weak self] in
            guard let self else { return }
            launcherModel.rebuildProviders()
            syncPluginBackground()
            if !model.systemPlugins.active(.windows) {
                activeWindowRoomRestoreTask?.cancel()
                activeWindowRoomRestoreTask = nil
            }
            launcherModel.systemActionProbeTask?.cancel()
            launcherModel.systemActionStates = [:]
            syncPanelHotKeys()
            if (launcherModel.filter == .colorHistory && !model.systemPlugins.active(.colorPicker))
                || (launcherModel.filter == .snippets && !model.systemPlugins.active(.snippets))
                || (launcherModel.filter == .windowManagement && !model.systemPlugins.active(.windows))
                || (launcherModel.filter == .systemActions && !model.systemPlugins.active(.systemActions)) {
                launcherModel.setFilter(.all, query: "")
            } else if launcher.isVisible, launcherModel.pluginUI == nil {
                launcherModel.update()
            }
        }
        model.onEditSnippet = { [weak self] snippet in
            guard let self, self.launcherModel.activeForm == nil, self.model.systemPlugins.active(.snippets) else { return }
            self.launcherModel.editSnippet(snippet, direct: true)
            self.launcher.show()
        }
        model.onEditQuickAction = { [weak self] action in
            guard let self, self.launcherModel.activeForm == nil else { return }
            self.launcherModel.activeForm = .quickAction(QuickActionForm(action))
            self.launcher.show()
        }
        model.onQuickActionsChange = { [weak self] in
            guard let self else { return }
            self.model.quickActionRunner.dismiss()
            self.syncQuickActionHotKeys()
            if self.launcher.isVisible { self.launcherModel.update() }
        }
        self.syncQuickActionHotKeys()
        model.onApplicationHotKeysSync = { [weak self] in self?.syncApplicationHotKeys() }
        model.onSettingsPageHotKeysSync = { [weak self] in self?.syncSettingsPageHotKeys() }
        syncSettingsPageHotKeys()
        model.onSystemSettingHotKeysSync = { [weak self] in self?.syncSystemSettingHotKeys() }
        model.onSystemSettingsEnabledChange = { [weak self] in
            guard let self else { return }
            if self.launcherModel.filter == .systemSettings && !self.model.preferences.systemSettingsEnabled {
                self.launcherModel.setFilter(.all, query: "")
            } else if self.launcher.isVisible {
                self.launcherModel.update()
            }
        }
        syncSystemSettingHotKeys()
        model.onLauncherVisibilityChange = { [weak self] in
            guard let self else { return }
            self.launcherModel.apps.setHiddenPaths(self.model.preferences.hiddenApplicationPaths)
            self.launcherModel.shortcuts.setHiddenNames(self.model.preferences.hiddenShortcutNames)
            if self.launcher.isVisible { self.launcherModel.update() }
        }
        self.syncApplicationHotKeys()
        model.onSnippetsConfigChange = { [weak self] in self?.syncSnippetExpander() }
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
        model.onRebuildFileIndex = { [weak self] in
            guard let files = self?.launcherModel.files else { return }
            Task.detached(priority: .userInitiated) { files.rebuildIndex() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let files = self?.launcherModel.files else { return }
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
        if CommandLine.arguments.contains("--test-clipboard") {
            launcher.clipboard.suppressAutoDismiss = true
            launcher.showClipboard(query: ProcessInfo.processInfo.environment["ASKY_CLIPBOARD_TEST_QUERY"] ?? "")
        }
        #endif
        Task {
            await model.start()
            reminders.start()
        }
        let queuedURLs = pendingExternalURLs.markReadyAndDrain()
        if !queuedURLs.isEmpty {
            Task { @MainActor [weak self] in
                self?.handleExternalURLs(queuedURLs)
            }
        }
    }

    private func handleMemoryPressure(critical: Bool) {
        launcher.hide()
        ClipboardAccess.purgeAllCaches()
        ToolService.purgeIconCaches()
        ChatEmojiGlyphCache.shared.purge()
        ChatMathRenderer.purgeCache()
        ChatLinkCard.purgeImageCache()
        GeneratedFilePreviewCache.shared.purge()
        if critical {
            ChatMarkdownCaches.purge()
            Task { await ChatImageService.shared.purgeDataCache() }
        }
        if !agentWindow.isVisible {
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
        !launcher.isVisible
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

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard model != nil else { return true }
        WindowDiagnostics.shared.record("app-reopen", window: settingsWindow?.window, extra: [
            ("hasVisible", flag ? "1" : "0"),
            ("settingsVisible", settingsWindow?.isVisible == true ? "1" : "0"),
        ])
        if let settingsWindow, settingsWindow.isOpen {
            settingsWindow.show(presentation: windowPresentation)
        } else {
            openLauncher()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if DEBUG
        if CommandLine.arguments.contains("--diagnose-launcher") { return .terminateNow }
        #endif
        guard let model else { return .terminateNow }
        return termination.request { [self] in
            settingsWindow?.close()
            appearanceObserver?.stop()
            appearanceObserver = nil
            clipboard?.stop()
            unregisterQuickActionHotKeys()
            unregisterApplicationHotKeys()
            unregisterSettingsPageHotKeys()
            model.quickActionRunner.dismiss()
            unregisterSnippetHotKeys()
            snippetExpander?.stop()
            launcher?.hide()
            clipboardHotKey?.unregister()
            menuSearchHotKey?.unregister()
            unregisterPanelHotKeys()
            reminders?.stop()
            newAgentHotKey?.unregister()
            windowSearchHotKey?.unregister()
            unregisterAllWindowCommandHotKeys()
            unregisterSystemSettingHotKeys()
            hotKey?.unregister()
            model.confirmations.rejectAll()
            // Pi and its process group must be gone before the app exits (no orphans).
            await model.shutdown()
        }
    }

    private func setHotKeysPausedForRecording(_ paused: Bool) {
        guard hotKeysPausedForRecording != paused else { return }
        hotKeysPausedForRecording = paused
        if paused { syncPluginHotKeys() }
        if paused {
            unregisterQuickActionHotKeys()
            unregisterApplicationHotKeys()
            unregisterSettingsPageHotKeys()
            unregisterSystemSettingHotKeys()
            unregisterSnippetHotKeys()
            snippetExpander?.setPaused(true)
            hotKey?.unregister()
            hotKey = nil
            windowSearchHotKey?.unregister()
            windowSearchHotKey = nil
            clipboardHotKey?.unregister()
            clipboardHotKey = nil
            newAgentHotKey?.unregister()
            newAgentHotKey = nil
            menuSearchHotKey?.unregister()
            menuSearchHotKey = nil
            unregisterPanelHotKeys()
            unregisterAllWindowCommandHotKeys()
            unregisterAllWindowRoomHotKeys()
        } else {
            let p = model.preferences
            _ = registerHotKey(code: p.hotKeyCode, modifiers: p.hotKeyModifiers)
            _ = registerWindowSearchHotKey(code: p.windowSearchHotKeyCode, modifiers: p.windowSearchHotKeyModifiers)
            _ = registerClipboardHotKey(code: p.clipboardHotKeyCode, modifiers: p.clipboardHotKeyModifiers)
            _ = registerAgentHotKey(code: p.agentHotKeyCode, modifiers: p.agentHotKeyModifiers)
            syncMenuSearchHotKey()
            syncPanelHotKeys()
            syncWindowCommandHotKeys()
            snippetExpander?.setPaused(false)
            syncSnippetExpander()
            syncPluginHotKeys()
            syncQuickActionHotKeys()
            syncApplicationHotKeys()
            syncSettingsPageHotKeys()
            syncSystemSettingHotKeys()
            syncWindowRoomHotKeys()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        snippetExpander?.refreshPermissionState()
    }

    private func unregisterQuickActionHotKeys() {
        for key in quickActionHotKeys.values { key.unregister() }
        quickActionHotKeys.removeAll()
    }

    private func unregisterApplicationHotKeys() {
        for key in applicationHotKeys.values { key.unregister() }
        applicationHotKeys.removeAll()
    }

    private func unregisterSettingsPageHotKeys() {
        for key in settingsPageHotKeys.values { key.unregister() }
        settingsPageHotKeys.removeAll()
    }

    private func unregisterSystemSettingHotKeys() {
        for key in systemSettingHotKeys.values { key.unregister() }
        systemSettingHotKeys.removeAll()
    }

    private func syncSystemSettingHotKeys() {
        unregisterSystemSettingHotKeys()
        model.systemSettingHotKeyErrors = [:]
        guard !hotKeysPausedForRecording, model.preferences.systemSettingsEnabled else { return }
        for (raw, shortcut) in model.preferences.systemSettingHotKeys.sorted(by: { $0.key < $1.key }) {
            guard let id = SystemSettingID(rawValue: raw), shortcut.code <= 127, !shortcut.modifierFlags.isEmpty else { continue }
            if let conflict = model.shortcutCoordinator.localConflictMessage(code: shortcut.code, modifiers: shortcut.modifiers) {
                model.systemSettingHotKeyErrors[id] = conflict
                continue
            }
            do {
                systemSettingHotKeys[id] = try HotKey(keyCode: shortcut.code, modifiers: shortcut.modifiers) { [weak self] in
                    guard let self, !self.hotKeysPausedForRecording, self.launcherModel.activeForm == nil,
                          self.model.preferences.systemSettingsEnabled else { return }
                    if self.launcher.isVisible {
                        self.launcher.hide()
                    }
                    if !ToolService.openSystemSetting(id) {
                        WindowRoomHUD.shared.show(L10n.text("无法打开此系统设置项", table: .systemSettings), kind: .error)
                    }
                }
            } catch {
                model.systemSettingHotKeyErrors[id] = L10n.text("组合键已被占用，请换一个")
            }
        }
    }

    private func syncSettingsPageHotKeys() {
        unregisterSettingsPageHotKeys()
        model.settingsPageHotKeyErrors = [:]
        guard !hotKeysPausedForRecording else { return }
        for (id, shortcut) in model.preferences.settingsPageHotKeys.sorted(by: { $0.key < $1.key }) {
            guard let tab = SettingsTab(rawValue: id), shortcut.code <= 127, !shortcut.modifierFlags.isEmpty else { continue }
            if let conflict = model.shortcutCoordinator.localConflictMessage(code: shortcut.code, modifiers: shortcut.modifiers) {
                model.settingsPageHotKeyErrors[id] = conflict
                continue
            }
            do {
                settingsPageHotKeys[id] = try HotKey(keyCode: shortcut.code, modifiers: shortcut.modifiers) { [weak self] in
                    guard let self, !self.hotKeysPausedForRecording, self.launcherModel.activeForm == nil else { return }
                    self.launcher.hide()
                    SettingsPageCommands.open(tab, in: self.model)
                }
            } catch {
                model.settingsPageHotKeyErrors[id] = L10n.text("组合键已被占用，请换一个")
            }
        }
    }

    private func syncApplicationHotKeys() {
        unregisterApplicationHotKeys()
        model.applicationHotKeyErrors = [:]
        guard !hotKeysPausedForRecording else { return }
        for (path, shortcut) in model.preferences.applicationHotKeys.sorted(by: { $0.key < $1.key }) {
            guard !model.preferences.isApplicationHidden(path: path) else { continue }
            guard shortcut.code <= 127, !shortcut.modifierFlags.isEmpty else { continue }
            if let conflict = model.shortcutCoordinator.localConflictMessage(code: shortcut.code, modifiers: shortcut.modifiers) {
                model.applicationHotKeyErrors[path] = conflict
                continue
            }
            do {
                applicationHotKeys[path] = try HotKey(keyCode: shortcut.code, modifiers: shortcut.modifiers) { [weak self] in
                    guard let self, !self.hotKeysPausedForRecording, self.launcherModel.activeForm == nil else { return }
                    guard !self.model.preferences.isApplicationHidden(path: path) else { return }
                    if self.launcher.isVisible {
                        self.launcher.hide()
                    }
                    let url = URL(fileURLWithPath: path)
                    Task { @MainActor in
                        try? await ToolService.toggleOrLaunchApplication(at: url)
                    }
                }
            } catch {
                model.applicationHotKeyErrors[path] = L10n.text("组合键已被占用，请换一个")
            }
        }
    }

    private func syncQuickActionHotKeys() {
        unregisterQuickActionHotKeys()
        model.quickActionHotKeyErrors = [:]
        let settings = model.preferences.quickActions
        guard !hotKeysPausedForRecording, settings.enabled else { return }
        for item in settings.actions where item.enabled && item.isValid {
            guard let key = item.shortcut, key.code <= 127, !key.modifierFlags.isEmpty else { continue }
            let id = item.id
            if let conflict = model.shortcutCoordinator.localConflictMessage(code: key.code, modifiers: key.modifiers) {
                model.quickActionHotKeyErrors[id] = conflict
                continue
            }
            do {
                quickActionHotKeys[id] = try HotKey(keyCode: key.code, modifiers: key.modifiers) { [weak self] in
                    guard let self, !self.hotKeysPausedForRecording, self.launcherModel.activeForm == nil else { return }
                    self.model.quickActionRunner.dismiss()
                    let target = self.launcher.isVisible ? self.launcherModel.snippetPasteTarget : ClipboardPasteTarget.capture()
                    self.launcherModel.runQuickAction(id: id, target: target)
                }
            } catch {
                model.quickActionHotKeyErrors[id] = L10n.text("组合键已被占用，请换一个")
            }
        }
    }

    private func syncPluginBackground() {
        pluginBackground.sync(model: launcherModel, plugins: model.systemPlugins.uiPlugins) { [weak self] entry in
            guard let self, self.launcherModel.activeForm == nil, !self.launcherModel.isConfirmingPluginCommand else { return }
            self.launcher.show()
            self.launcherModel.setFilter(.all, query: "")
            self.launcherModel.enterPlugin(entry, text: "")
        }
    }

    private func syncPluginHotKeys() {
        for key in pluginHotKeys.values { key.unregister() }
        pluginHotKeys.removeAll()
        model.pluginHotKeyErrors.removeAll()
        guard !hotKeysPausedForRecording else { return }
        for entry in model.systemPlugins.uiPlugins.flatMap(\.availableCommands) {
            let id = entry.id
            guard let shortcut = model.preferences.pluginHotKeys[id], shortcut.code <= 127, shortcut.modifiers != 0 else { continue }
            if let conflict = model.shortcutCoordinator.localConflictMessage(code: shortcut.code, modifiers: shortcut.modifiers)
                ?? model.shortcutCoordinator.conflictMessage(for: .pluginCommand(id), code: shortcut.code, modifiers: shortcut.modifiers) {
                model.pluginHotKeyErrors[id] = conflict
                continue
            }
            do {
                pluginHotKeys[id] = try HotKey(keyCode: shortcut.code, modifiers: shortcut.modifiers) { [weak self] in
                    guard let self, !self.hotKeysPausedForRecording, self.launcherModel.activeForm == nil,
                          !self.launcherModel.isConfirmingPluginCommand,
                          self.model.systemPlugins.uiPlugins.contains(where: { $0.availableCommands.contains(entry) }) else { return }
                    if entry.command.mode != .noView {
                        self.launcher.show()
                        self.launcherModel.setFilter(.all, query: "")
                    }
                    self.launcherModel.enterPlugin(entry, text: "")
                }
            } catch {
                model.pluginHotKeyErrors[id] = L10n.text("组合键已被占用，请换一个")
            }
        }
    }

    private func unregisterSnippetHotKeys() {
        for key in snippetHotKeys.values { key.unregister() }
        snippetHotKeys.removeAll()
    }

    private func syncSnippetHotKeys() {
        unregisterSnippetHotKeys()
        model.snippetHotKeyErrors = [:]
        guard !hotKeysPausedForRecording else { return }
        for snippet in model.snippets where snippet.enabled {
            let id = snippet.id
            guard let shortcut = model.preferences.snippetHotKeys[id], shortcut.code <= 127,
                  shortcut.modifiers != 0 else { continue }
            if let conflict = model.shortcutCoordinator.localConflictMessage(code: shortcut.code, modifiers: shortcut.modifiers) {
                model.snippetHotKeyErrors[id] = conflict
                continue
            }
            do {
                snippetHotKeys[id] = try HotKey(keyCode: shortcut.code, modifiers: shortcut.modifiers) { [weak self] in
                    guard let self, !self.hotKeysPausedForRecording, self.launcherModel.activeForm == nil,
                          self.model.systemPlugins.active(.snippets),
                          let item = self.model.snippets.first(where: { $0.id == id && $0.enabled }) else { return }
                    if !self.launcher.isVisible {
                        self.launcherModel.capturePasteTarget(ClipboardPasteTarget.capture())
                    }
                    self.launcherModel.runSnippet(item, direct: !self.launcher.isVisible)
                    if self.launcherModel.snippetForm != nil { self.launcher.show() }
                }
            } catch {
                model.snippetHotKeyErrors[id] = L10n.text("组合键已被占用，请换一个")
            }
        }
    }

    private func syncSnippetExpander() {
        guard let model else { return }
        guard model.systemPlugins.active(.snippets), let rules = model.systemPlugins.snippets else {
            unregisterSnippetHotKeys()
            snippetExpander?.stop()
            snippetExpander = nil
            return
        }
        syncSnippetHotKeys()
        if snippetExpander == nil {
            let expander = SnippetExpansionService()
            expander.shouldSkipFrontmostContext = { [weak self] in
                self?.launcher.isVisible == true ||
                    (NSApp.isActive && self?.settingsWindow?.isVisible == true)
            }
            expander.makeContext = { [weak self] snippet, library in
                self?.model.snippetContext(snippet, library: library) ?? SnippetRenderContext()
            }
            expander.requestArguments = { [weak self] name, arguments, submit in
                guard let self, !self.launcher.isVisible else { return }
                self.launcher.show()
                self.launcherModel.snippetForm = SnippetForm(name: name, arguments: arguments, direct: true, completion: submit)
            }
            expander.setPaused(hotKeysPausedForRecording)
            snippetExpander = expander
        }
        snippetExpander?.configure(
            enabled: model.preferences.snippetAutoExpandEnabled,
            snippets: model.snippets,
            excludedBundleIDs: model.settings.clipboardExcludedApps,
            formats: rules.formats
        )
    }

    private func resyncAfterConfigurationImport() {
        guard let model else { return }
        unregisterQuickActionHotKeys()
        unregisterApplicationHotKeys()
        unregisterSettingsPageHotKeys()
        unregisterSystemSettingHotKeys()
        // Unregister first so swapped hotkeys never collide with our own prior registrations.
        hotKey?.unregister()
        hotKey = nil
        windowSearchHotKey?.unregister()
        windowSearchHotKey = nil
        clipboardHotKey?.unregister()
        clipboardHotKey = nil
        newAgentHotKey?.unregister()
        newAgentHotKey = nil
        menuSearchHotKey?.unregister()
        menuSearchHotKey = nil
        unregisterPanelHotKeys()
        unregisterAllWindowCommandHotKeys()
        unregisterAllWindowRoomHotKeys()
        if !hotKeysPausedForRecording {
            let p = model.preferences
            _ = registerHotKey(code: p.hotKeyCode, modifiers: p.hotKeyModifiers)
            _ = registerWindowSearchHotKey(code: p.windowSearchHotKeyCode, modifiers: p.windowSearchHotKeyModifiers)
            _ = registerClipboardHotKey(code: p.clipboardHotKeyCode, modifiers: p.clipboardHotKeyModifiers)
            _ = registerAgentHotKey(code: p.agentHotKeyCode, modifiers: p.agentHotKeyModifiers)
            syncMenuSearchHotKey()
            syncPanelHotKeys()
            syncWindowCommandHotKeys()
            syncWindowRoomHotKeys()
        }
        syncSnippetExpander()
        syncQuickActionHotKeys()
        syncApplicationHotKeys()
        syncSettingsPageHotKeys()
        syncSystemSettingHotKeys()
        AppAppearance.apply(model.preferences.appearance)
        settingsWindow?.refreshAppearanceIfLoaded()
        reminders?.schedule()
    }

    private func registerHotKeySlot(
        slot: ReferenceWritableKeyPath<AppDelegate, HotKey?>,
        status: ReferenceWritableKeyPath<AppModel, String>,
        previousCode: UInt32,
        previousModifiers: UInt32,
        code: UInt32,
        modifiers: UInt32,
        inUseMessage: String,
        failedFormat: String? = nil,
        restoreAlways: Bool = false,
        action: @escaping () -> Void
    ) -> Bool {
        self[keyPath: slot]?.unregister()
        if code == LauncherActionShortcut.unassignedGlobal.code {
            self[keyPath: slot] = nil
            model[keyPath: status] = ""
            return true
        }
        do {
            let registered = try HotKey(keyCode: code, modifiers: modifiers, action: action)
            if hotKeysPausedForRecording {
                registered.unregister()
                self[keyPath: slot] = nil
            } else {
                self[keyPath: slot] = registered
            }
            model[keyPath: status] = NSLocalizedString("已注册", comment: "")
            return true
        } catch HotKey.Failure.alreadyInUse where failedFormat != nil {
            if !hotKeysPausedForRecording {
                model[keyPath: status] = inUseMessage
            }
        } catch {
            if !hotKeysPausedForRecording {
                model[keyPath: status] = failedFormat.map { String(format: $0, String(describing: error)) } ?? inUseMessage
            }
        }
        if !hotKeysPausedForRecording {
            if previousCode != LauncherActionShortcut.unassignedGlobal.code,
               restoreAlways || code != previousCode || modifiers != previousModifiers {
                self[keyPath: slot] = try? HotKey(keyCode: previousCode, modifiers: previousModifiers, action: action)
            } else {
                self[keyPath: slot] = nil
            }
        }
        return false
    }

    private func registerHotKey(code: UInt32, modifiers: UInt32) -> Bool {
        let p = model.preferences
        return registerHotKeySlot(
            slot: \.hotKey, status: \.hotKeyStatus,
            previousCode: p.hotKeyCode, previousModifiers: p.hotKeyModifiers,
            code: code, modifiers: modifiers,
            inUseMessage: NSLocalizedString("组合键已被占用或无法注册，请选择其他快捷键。", comment: ""),
            restoreAlways: true
        ) { [weak self] in
            self?.launcher.toggle()
        }
    }

    private func registerWindowSearchHotKey(code: UInt32, modifiers: UInt32) -> Bool {
        let p = model.preferences
        return registerHotKeySlot(
            slot: \.windowSearchHotKey, status: \.windowSearchHotKeyStatus,
            previousCode: p.windowSearchHotKeyCode, previousModifiers: p.windowSearchHotKeyModifiers,
            code: code, modifiers: modifiers,
            inUseMessage: NSLocalizedString("组合键已被占用，请选择其他快捷键，或从菜单栏打开搜索窗口。", comment: ""),
            failedFormat: NSLocalizedString("快捷键注册失败：%@。请选择其他快捷键，或从菜单栏打开搜索窗口。", comment: "")
        ) { [weak self] in
            self?.launcher.toggleWindowSearch()
        }
    }

    private func registerClipboardHotKey(code: UInt32, modifiers: UInt32) -> Bool {
        let p = model.preferences
        return registerHotKeySlot(
            slot: \.clipboardHotKey, status: \.clipboardHotKeyStatus,
            previousCode: p.clipboardHotKeyCode, previousModifiers: p.clipboardHotKeyModifiers,
            code: code, modifiers: modifiers,
            inUseMessage: NSLocalizedString("组合键已被占用，请选择其他快捷键，或从菜单栏打开剪贴板。", comment: ""),
            failedFormat: NSLocalizedString("快捷键注册失败：%@。请选择其他快捷键，或从菜单栏打开剪贴板。", comment: "")
        ) { [weak self] in
            self?.launcher.toggleClipboard()
        }
    }

    private func registerAgentHotKey(code: UInt32, modifiers: UInt32) -> Bool {
        let p = model.preferences
        return registerHotKeySlot(
            slot: \.newAgentHotKey, status: \.agentHotKeyStatus,
            previousCode: p.agentHotKeyCode, previousModifiers: p.agentHotKeyModifiers,
            code: code, modifiers: modifiers,
            inUseMessage: NSLocalizedString("组合键已被占用，请选择其他快捷键，或从菜单栏打开 AI 对话。", comment: ""),
            failedFormat: NSLocalizedString("快捷键注册失败：%@。请选择其他快捷键，或从菜单栏打开 AI 对话。", comment: "")
        ) { [weak self] in
            self?.openNewAgentConversation()
        }
    }

    private func syncMenuSearchHotKey() {
        menuSearchHotKey?.unregister()
        menuSearchHotKey = nil
        guard !hotKeysPausedForRecording,
              model.isSearchCommandEnabled("menuItems"),
              let shortcut = model.preferences.menuSearchHotKey else {
            model.menuSearchHotKeyStatus = ""
            return
        }
        if let conflict = model.shortcutCoordinator.localConflictMessage(code: shortcut.code, modifiers: shortcut.modifiers) {
            model.menuSearchHotKeyStatus = conflict
            return
        }
        do {
            menuSearchHotKey = try HotKey(keyCode: shortcut.code, modifiers: shortcut.modifiers) { [weak self] in
                self?.openMenuSearch()
            }
            model.menuSearchHotKeyStatus = NSLocalizedString("已注册", comment: "")
        } catch HotKey.Failure.alreadyInUse {
            model.menuSearchHotKeyStatus = NSLocalizedString("组合键已被占用，请选择其他快捷键", comment: "")
        } catch {
            model.menuSearchHotKeyStatus = String(
                format: NSLocalizedString("快捷键注册失败：%@", comment: ""),
                String(describing: error)
            )
        }
    }

    private func registerMenuSearchHotKey(code: UInt32, modifiers: UInt32) -> Bool {
        if !model.isSearchCommandEnabled("menuItems") || hotKeysPausedForRecording {
            do {
                let probe = try HotKey(keyCode: code, modifiers: modifiers, action: {})
                probe.unregister()
                model.menuSearchHotKeyStatus = ""
                return true
            } catch {
                return false
            }
        }
        menuSearchHotKey?.unregister()
        menuSearchHotKey = nil
        do {
            menuSearchHotKey = try HotKey(keyCode: code, modifiers: modifiers) { [weak self] in
                self?.openMenuSearch()
            }
            model.menuSearchHotKeyStatus = NSLocalizedString("已注册", comment: "")
            return true
        } catch {
            if let existing = model.preferences.menuSearchHotKey {
                menuSearchHotKey = try? HotKey(keyCode: existing.code, modifiers: existing.modifiers) { [weak self] in
                    self?.openMenuSearch()
                }
            }
            model.menuSearchHotKeyStatus = NSLocalizedString("组合键已被占用，请选择其他快捷键", comment: "")
            return false
        }
    }

    private func unregisterPanelHotKeys() {
        for (_, hk) in panelHotKeys {
            hk.unregister()
        }
        panelHotKeys.removeAll()
    }

    private func openPanel(_ panel: PanelCommand) {
        guard panel.isAvailable(in: model), launcherModel.activeForm == nil else { return }
        guard !launcherModel.isConfirmingPluginCommand else { return }
        switch panel {
        case .command, .systemAction:
            let kind: AskyCommandLink.Kind = panel.systemPlugin == .systemActions ? .systemAction : .command
            Task { @MainActor in
                let command = await commandDispatcher.resolve(AskyCommandLink(kind, panel.id))
                guard launcherModel.activeForm == nil, !launcherModel.isConfirmingPluginCommand,
                      panel.isAvailable(in: model) else { return }
                command?.run()
            }
        case .terminal:
            launcher.showSearch(query: model.settings.terminalCommandKeyword + " ")
        case .shortcutAlias(_, let name):
            launcherModel.runShortcut(name)
        case .quicklink(let id):
            guard let item = model.preferences.quicklinks.first(where: { $0.id == id }) else { return }
            launcher.showSearch(query: "")
            if item.supportsQuery { launcherModel.enterQuicklink(item, text: "") }
            else { launcherModel.openQuicklink(item, query: "") }
        case .snippetCreate:
            let target = launcher.isVisible ? launcherModel.snippetPasteTarget : ClipboardPasteTarget.capture()
            launcherModel.editSnippet(nil, text: target.selectedText(), direct: true)
            launcher.showSearch(query: "")
        case .snippetManage:
            launcherModel.manageSnippets()
        default:
            launcher.togglePluginFilter(panel.filter)
        }
    }

    private func syncPanelHotKeys() {
        unregisterPanelHotKeys()
        model.panelHotKeyStatuses.removeAll()
        for panel in PanelCommand.bindings(in: model.preferences) {
            guard !hotKeysPausedForRecording,
                  let shortcut = panel.hotKey(in: model.preferences),
                  panel.isAvailable(in: model) else { continue }
            if let conflict = model.shortcutCoordinator.localConflictMessage(code: shortcut.code, modifiers: shortcut.modifiers)
                ?? model.shortcutCoordinator.conflictMessage(
                    for: .panel(panel),
                    code: shortcut.code,
                    modifiers: shortcut.modifiers
                ) {
                model.panelHotKeyStatuses[panel] = conflict
                continue
            }
            do {
                panelHotKeys[panel] = try HotKey(keyCode: shortcut.code, modifiers: shortcut.modifiers) { [weak self] in
                    self?.openPanel(panel)
                }
                model.panelHotKeyStatuses[panel] = NSLocalizedString("已注册", comment: "")
            } catch HotKey.Failure.alreadyInUse {
                model.panelHotKeyStatuses[panel] = NSLocalizedString("组合键已被占用，请选择其他快捷键", comment: "")
            } catch {
                model.panelHotKeyStatuses[panel] = String(
                    format: NSLocalizedString("快捷键注册失败：%@", comment: ""),
                    String(describing: error)
                )
            }
        }
    }

    private func registerPanelHotKey(_ panel: PanelCommand, code: UInt32, modifiers: UInt32) -> Bool {
        if !panel.isAvailable(in: model) || hotKeysPausedForRecording {
            do {
                let probe = try HotKey(keyCode: code, modifiers: modifiers, action: {})
                probe.unregister()
                model.panelHotKeyStatuses.removeValue(forKey: panel)
                return true
            } catch {
                return false
            }
        }
        panelHotKeys.removeValue(forKey: panel)?.unregister()
        do {
            panelHotKeys[panel] = try HotKey(keyCode: code, modifiers: modifiers) { [weak self] in
                self?.openPanel(panel)
            }
            model.panelHotKeyStatuses[panel] = NSLocalizedString("已注册", comment: "")
            return true
        } catch {
            if let existing = panel.hotKey(in: model.preferences) {
                panelHotKeys[panel] = try? HotKey(keyCode: existing.code, modifiers: existing.modifiers) { [weak self] in
                    self?.openPanel(panel)
                }
            }
            model.panelHotKeyStatuses[panel] = NSLocalizedString("组合键已被占用，请选择其他快捷键", comment: "")
            return false
        }
    }

    // MARK: Window Management HotKeys

    private func unregisterAllWindowCommandHotKeys() {
        for (_, hk) in windowCommandHotKeys {
            hk.unregister()
        }
        windowCommandHotKeys.removeAll()
    }

    private func syncWindowCommandHotKeys() {
        unregisterAllWindowCommandHotKeys()
        model.windowCommandHotKeyErrors = [:]
        guard !hotKeysPausedForRecording, model.systemPlugins.active(.windows) else { return }
        for command in WindowTilingCommandID.allCases {
            guard let shortcut = model.preferences.windowHotKey(for: command) else { continue }
            if let conflict = model.shortcutCoordinator.localConflictMessage(code: shortcut.code, modifiers: shortcut.modifiers) {
                model.windowCommandHotKeyErrors[command] = conflict
                continue
            }
            do {
                windowCommandHotKeys[command] = try HotKey(keyCode: shortcut.code, modifiers: shortcut.modifiers) { [weak self] in
                    self?.handleWindowCommandHotKey(command)
                }
            } catch {
                model.windowCommandHotKeyErrors[command] = NSLocalizedString("组合键已被其他应用占用", comment: "")
            }
        }
    }

    private func registerWindowCommandHotKey(_ command: WindowTilingCommandID, code: UInt32, modifiers: UInt32) -> Bool {
        if !model.systemPlugins.active(.windows) || hotKeysPausedForRecording {
            // Validate registration against system hotkeys even while paused, then immediately release.
            do {
                let probe = try HotKey(keyCode: code, modifiers: modifiers, action: {})
                probe.unregister()
                model.windowCommandHotKeyErrors.removeValue(forKey: command)
                return true
            } catch {
                return false
            }
        }
        windowCommandHotKeys[command]?.unregister()
        windowCommandHotKeys.removeValue(forKey: command)
        do {
            windowCommandHotKeys[command] = try HotKey(keyCode: code, modifiers: modifiers) { [weak self] in
                self?.handleWindowCommandHotKey(command)
            }
            model.windowCommandHotKeyErrors.removeValue(forKey: command)
            return true
        } catch {
            // Restore previous registration if any.
            if let existing = model.preferences.windowHotKey(for: command) {
                windowCommandHotKeys[command] = try? HotKey(keyCode: existing.code, modifiers: existing.modifiers) { [weak self] in
                    self?.handleWindowCommandHotKey(command)
                }
            }
            return false
        }
    }

    private func handleWindowCommandHotKey(_ command: WindowTilingCommandID) {
        guard model.systemPlugins.active(.windows) else { return }
        let options = model.preferences.windowTilingOptions
        // When Window Search is open with a selected window, tile that exact window.
        if launcher.isVisible, launcherModel.tileSelectedSearchWindow(command) {
            return
        }
        // When Launcher is open in normal mode, hide it and tile the window behind it.
        if launcher.isVisible {
            let target = launcherModel.behindLauncherTarget
            launcher.hide()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                do {
                    try await ToolService.applyWindowTilingCommand(
                        command,
                        options: options,
                        ownWindow: target.ownWindow,
                        externalPID: target.externalPID
                    )
                } catch WindowSearchError.accessibility {
                    await self?.presentWindowAccessibilityAlertIfNeeded()
                } catch {
                    // Ignore when no movable/resizable target window is available.
                }
            }
            return
        }
        Task { @MainActor [weak self] in
            do {
                try await ToolService.applyWindowTilingCommandToFrontmost(command, options: options)
            } catch WindowSearchError.accessibility {
                await self?.presentWindowAccessibilityAlertIfNeeded()
            } catch {
                // Ignore when no movable/resizable target window is available.
            }
        }
    }

    // MARK: Window Room HotKeys & Restoration

    private func probeHotKeyAvailable(code: UInt32, modifiers: UInt32) -> Bool {
        do {
            let probe = try HotKey(keyCode: code, modifiers: modifiers, action: {})
            probe.unregister()
            return true
        } catch {
            return false
        }
    }

    private func unregisterAllWindowRoomHotKeys() {
        for (_, hk) in windowRoomHotKeys {
            hk.unregister()
        }
        windowRoomHotKeys.removeAll()
    }

    private func syncWindowRoomHotKeys() {
        unregisterAllWindowRoomHotKeys()
        model.windowRoomHotKeyErrors = [:]
        guard !hotKeysPausedForRecording, model.systemPlugins.active(.windows) else { return }
        for room in model.preferences.windowRooms {
            guard let shortcut = room.hotKey else { continue }
            let roomID = room.id
            if let conflict = model.shortcutCoordinator.localConflictMessage(code: shortcut.code, modifiers: shortcut.modifiers) {
                model.windowRoomHotKeyErrors[roomID] = conflict
                continue
            }
            do {
                windowRoomHotKeys[roomID] = try HotKey(keyCode: shortcut.code, modifiers: shortcut.modifiers) { [weak self] in
                    self?.handleWindowRoomHotKey(roomID)
                }
            } catch {
                model.windowRoomHotKeyErrors[roomID] = NSLocalizedString("组合键已被其他应用占用", comment: "")
            }
        }
    }

    private func registerWindowRoomHotKey(_ roomID: UUID, code: UInt32, modifiers: UInt32) -> Bool {
        if !model.systemPlugins.active(.windows) || hotKeysPausedForRecording {
            guard probeHotKeyAvailable(code: code, modifiers: modifiers) else { return false }
            model.windowRoomHotKeyErrors.removeValue(forKey: roomID)
            return true
        }
        windowRoomHotKeys[roomID]?.unregister()
        windowRoomHotKeys.removeValue(forKey: roomID)
        do {
            windowRoomHotKeys[roomID] = try HotKey(keyCode: code, modifiers: modifiers) { [weak self] in
                self?.handleWindowRoomHotKey(roomID)
            }
            model.windowRoomHotKeyErrors.removeValue(forKey: roomID)
            return true
        } catch {
            if let existing = model.preferences.windowRoomHotKey(for: roomID) {
                windowRoomHotKeys[roomID] = try? HotKey(keyCode: existing.code, modifiers: existing.modifiers) { [weak self] in
                    self?.handleWindowRoomHotKey(roomID)
                }
            }
            return false
        }
    }

    private func handleWindowRoomHotKey(_ roomID: UUID) {
        guard model.systemPlugins.active(.windows),
              let room = model.preferences.windowRoom(id: roomID) else { return }
        restoreWindowRoom(room)
    }

    private func restoreWindowRoom(_ room: WindowRoom) {
        guard model.systemPlugins.active(.windows) else { return }
        let options = model.preferences.windowTilingOptions
        if launcher.isVisible {
            launcher.hide()
        }
        activeWindowRoomRestoreTask?.cancel()
        activeWindowRoomRestoreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            do {
                let report = try await ToolService.restoreWindowRoom(room, options: options)
                guard !Task.isCancelled else { return }
                let message = WindowRoomHUD.summaryMessage(for: report)
                WindowRoomHUD.shared.show(
                    message,
                    kind: report.hasWarnings ? .warning : .success,
                    duration: WindowRoomHUD.summaryDuration
                )
            } catch WindowSearchError.accessibility {
                await self.presentWindowAccessibilityAlertIfNeeded()
            } catch is CancellationError {
                return
            } catch {
                WindowRoomHUD.shared.show(
                    String(format: NSLocalizedString("无法恢复场景「%@」", comment: ""), room.name),
                    kind: .error
                )
            }
        }
    }

    private func presentWindowAccessibilityAlertIfNeeded() async {
        let now = ContinuousClock.now
        if let last = lastWindowAccessibilityPromptAt, last.duration(to: now) < .seconds(3) { return }
        lastWindowAccessibilityPromptAt = now
        let alert = AppDialog.make()
        alert.messageText = NSLocalizedString("窗口操作需要辅助功能权限，请在系统设置中允许 Asky", comment: "")
        alert.addButton(withTitle: NSLocalizedString("前往系统权限", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("好", comment: "")).keyEquivalent = "\u{1b}"
        NSApp.activate()
        if await AppDialog.present(alert) == .alertFirstButtonReturn {
            model.openSettings(.permissions)
        }
    }

    // MARK: Menu bar

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(named: "StatusIcon")
        icon?.size = NSSize(width: 18, height: 18)
        icon?.isTemplate = true
        icon?.accessibilityDescription = "Asky"
        item.button?.image = icon
        item.button?.setAccessibilityLabel("Asky")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.isVisible = model.preferences.showMenuBarIcon
        statusItem = item
    }

    /// Rebuilt on every open so check marks and shortcuts always mirror the current settings.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        menu.removeAllItems()
        add(menu, "打开启动器", #selector(openLauncher), shortcut: model.preferences.launcherHotKey)
        add(menu, "搜索窗口", #selector(openWindowSearch), shortcut: model.preferences.windowSearchHotKey)
        add(menu, "剪贴板历史", #selector(openClipboard), shortcut: model.preferences.clipboardHotKey)
        add(menu, "AI 对话", #selector(openAgent), shortcut: model.preferences.agentHotKey)
        menu.addItem(.separator())
        add(menu, "记录剪贴板历史", #selector(toggleClipboardRecording), on: model.settings.clipboardEnabled)
        add(menu, "允许 AI 搜索公开网页", #selector(toggleWebSearch), on: model.settings.webSearchEnabled != false)
        add(menu, "主动提醒", #selector(toggleProactiveReminders), on: model.settings.proactiveReminders)
        let approval = submenu(menu, "AI 审批模式")
        let mode = model.settings.approvalMode ?? .autoReview
        for (option, title) in [(ApprovalMode.autoReview, "自动审批"), (.fullAccess, "完全访问")] {
            add(approval, title, #selector(selectApprovalMode(_:)), on: mode == option).representedObject = option.rawValue
        }
        let appearance = submenu(menu, "外观")
        for (value, title) in [("system", "跟随系统"), ("light", "浅色"), ("dark", "深色")] {
            add(appearance, title, #selector(selectAppearance(_:)), on: model.preferences.appearance == value).representedObject = value
        }
        add(menu, "登录时启动", #selector(toggleLaunchAtLogin), on: ToolService.launchAtLoginEnabled)
        #if DEBUG
        add(menu, "预览提醒卡片", #selector(previewReminderBanner))
        #endif
        menu.addItem(.separator())
        add(menu, "设置…", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: NSLocalizedString("退出 Asky", comment: ""), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        hideAutomaticImage(quit)
    }

    /// macOS 27 auto-attaches SF Symbols to items whose (English) titles it recognizes, e.g. "Settings…".
    private func hideAutomaticImage(_ item: NSMenuItem) {
        if #available(macOS 27.0, *) { item.preferredImageVisibility = .hidden }
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "",
                     modifiers: NSEvent.ModifierFlags? = nil, on: Bool? = nil) -> NSMenuItem {
        let item = menu.addItem(withTitle: NSLocalizedString(title, comment: ""), action: action, keyEquivalent: key)
        if let modifiers { item.keyEquivalentModifierMask = modifiers }
        item.target = self
        if let on { item.state = on ? .on : .off }
        hideAutomaticImage(item)
        return item
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, shortcut: LauncherActionShortcut) -> NSMenuItem {
        let key = shortcut.menuKeyEquivalent
        return add(menu, title, action, key: key, modifiers: key.isEmpty ? [] : shortcut.modifierFlags)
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
    @objc private func previewReminderBanner() { ReminderBannerCenter.shared.showPreview() }
    #endif
    @objc private func selectApprovalMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = ApprovalMode(rawValue: raw) else { return }
        model.settings.approvalMode = mode
    }
    @objc private func selectAppearance(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        model.preferences.appearance = value
    }
    @objc private func toggleLaunchAtLogin() {
        do {
            let status = try ToolService.setLaunchAtLogin(!ToolService.launchAtLoginEnabled)
            if status == .requiresApproval { ToolService.openLoginItemSettings() }
        } catch {
            let alert = AppDialog.make()
            alert.messageText = NSLocalizedString("无法更改登录时启动", comment: "")
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            Task { @MainActor in await AppDialog.present(alert) }
        }
    }

    @objc private func openLauncher() {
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
            performExternalURLRoute(route)
        } else if let error = lastRejection {
            presentExternalURLRejection(error)
        }
    }

    private var commandDispatcher: CommandLinkDispatcher {
        CommandLinkDispatcher(app: model, model: launcherModel, launcher: launcher,
                              performWindowCommand: handleWindowCommandHotKey)
    }

    private func performExternalURLRoute(_ route: AskyURLRoute) {
        guard !handlingCommandLink else { return }
        switch route {
        case .command(let link):
            handlingCommandLink = true
            Task { @MainActor in
                defer { handlingCommandLink = false }
                await commandDispatcher.open(link)
            }

        case .search(let query):
            launcher.showSearch(query: query)

        case .clipboard(let query):
            launcher.showClipboard(query: query)

        case .windows(let query):
            launcher.showWindowSearch(query: query)

        case .chat(let prompt, let startNewConversation):
            launcher.hide()
            agentWindow.showPrefilling(prompt: prompt, startNewConversation: startNewConversation)

        case .settings(let tab):
            launcher.hide()
            if let tab {
                model.openSettings(.tab(tab.settingsTab))
            } else {
                openSettings()
            }

        case .colorPicker:
            guard model.isSearchCommandEnabled("colorPicker") else { return }
            let wasVisible = launcher.isVisible
            launcher.hide()
            launcherModel.pickScreenColor(afterHiding: wasVisible)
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

private extension AskyURLSettingsTab {
    var settingsTab: SettingsTab {
        switch self {
        case .general: .general
        case .search: .search
        case .commands: .commands
        case .apps: .apps
        case .builtIn: .builtIn
        case .systemActions: .systemActions
        case .systemSettings: .systemSettings
        case .quicklinks: .quicklinks
        case .shortcutAliases: .shortcutAliases
        case .snippets: .snippets
        case .windows: .windows
        case .calculator: .calculator
        case .mcp: .mcp
        case .backup: .backup
        case .clipboard: .clipboard
        case .terminal: .terminal
        case .extensions: .extensions
        case .shortcuts: .shortcuts
        case .quickActions: .quickActions
        case .model: .model
        case .agent: .agent
        case .dataAndMCP: .dataAndMCP
        case .permissions: .permissions
        case .about: .about
        }
    }
}
