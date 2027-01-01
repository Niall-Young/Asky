import Adapters
import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import Foundation
import LocalStore
import ScreenshotCore
import SwiftUI
import ToolService

@main @MainActor
enum ConfigurationBackupRegression {
    private struct SimulatedCommitError: Error {}

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(
                domain: "ConfigurationBackupRegression",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try require(Keychain().isIsolated, "Backup regression requires isolated credentials")
                try await run()
                try require(!application.isActive && Keychain.systemOperationCount == 0, "Backup regression isolation failed")
                print("PASS backup isActive=false Keychain.systemOperationCount=0")
                print("ConfigurationBackup native regression passed")
                exit(0)
            } catch {
                fputs("ConfigurationBackup regression failed: \(error)\n", stderr)
                exit(1)
            }
        }
        application.run()
    }

    private static func checkScreenshotSaveDirectory() throws {
        var settings = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        try require(settings.resolvedScreenshotSaveDirectory.path == URL.downloadsDirectory.path,
                    "Missing screenshot directory must default to Downloads")
        settings.screenshotSaveDirectoryPath = ""
        try require(settings.resolvedScreenshotSaveDirectory.path == URL.downloadsDirectory.path,
                    "Empty screenshot directory must default to Downloads")
        settings.screenshotSaveDirectoryPath = URL.desktopDirectory.path
        let data = try JSONEncoder().encode(settings)
        settings = try JSONDecoder().decode(SettingsPreferences.self, from: data)
        try require(settings.resolvedScreenshotSaveDirectory.path == URL.desktopDirectory.path,
                    "Explicit Desktop selection must survive a round trip")
        settings.screenshotSaveDirectoryPath = nil
        try require(settings.resolvedScreenshotSaveDirectory.path == URL.downloadsDirectory.path,
                    "Resetting the screenshot directory must restore Downloads")
    }

    private static func checkScreenshotPreviewMigration(_ commands: Data) throws {
        var root = try JSONSerialization.jsonObject(with: commands) as! [String: Any]
        var prefs = root["preferences"] as! [String: Any]
        let style = prefs.removeValue(forKey: "screenshotBeautifySettings") as? [String: Any]
        try require(style?["isEnabled"] as? Bool == false && style?["padding"] as? Double == 87,
                    "Commands must include the last style without enabling beautification")
        try require(prefs.removeValue(forKey: "screenshotPreviewPosition") as? String == "bottomLeft",
                    "Commands must include the default preview corner")
        for enabled in [false, true] {
            prefs["screenshotShowPreviewOverlay"] = enabled
            root["preferences"] = prefs
            let migrated = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: root))
            try require(migrated.preferences.screenshotBeautifySettings == .init(), "Legacy beautify defaults")
            try require(migrated.preferences.screenshotPreviewPosition == (enabled ? .bottomLeft : .off)
                        && migrated.preferences.screenshotShowPreviewOverlay == enabled, "Legacy preview switch migration")
        }
        prefs["screenshotPreviewPosition"] = "off"
        root["preferences"] = prefs
        var settings = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: root)).preferences
        try require(!settings.screenshotShowPreviewOverlay, "Explicit corner must override the legacy switch")
        for position in ScreenshotPreviewPosition.allCases {
            settings.screenshotPreviewPosition = position
            let data = try JSONEncoder().encode(settings)
            let encoded = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let restored = try JSONDecoder().decode(SettingsPreferences.self, from: data)
            try require(settings.screenshotShowPreviewOverlay == position.isEnabled
                        && encoded["screenshotShowPreviewOverlay"] as? Bool == position.isEnabled
                        && restored == settings, "Preview corner and legacy switch must round-trip together")
        }
    }

    private static func checkBuiltInMigration(_ root: URL) throws {
        let sources: Set<DataSourceID> = [.snippets, .windowManagement, .systemActions, .chrome]
        let freshRoot = root.appending(path: "fresh")
        let fresh = try AppModel(root: freshRoot)
        let optionalCommands = ["notepad", "notepad-create", "notepad-search", "windowManagement", "systemActions", "systemSettings"]
        try require(optionalCommands.allSatisfy { !fresh.isCommandAvailable($0) }
                    && fresh.preferences.activeSources(in: sources) == [.snippets, .chrome]
                    && fresh.preferences.colorPickerEnabled && !fresh.preferences.snippetAutoExpandEnabled, "New installation defaults")
        fresh.preferences.notepadEnabled = true
        fresh.preferences.windowManagementEnabled = true
        fresh.preferences.systemActionsEnabled = true
        fresh.preferences.systemSettingsEnabled = true
        let optedIn = try AppModel(root: freshRoot)
        try require(optionalCommands.allSatisfy { optedIn.isCommandAvailable($0) }
                    && optedIn.preferences.activeSources(in: sources) == sources, "Explicit feature choices must survive restart")
        try require(!optedIn.isNotepadMenuBarIconVisible && !optedIn.isSystemActionsMenuBarIconVisible,
                    "Enabling features must leave their menu bar icons off by default")
        let old = root.appending(path: "existing")
        let store = try LocalStore(root: old)
        var prefs = SettingsPreferences()
        prefs.windowRooms = [WindowRoom(name: "Work")]
        prefs.systemActionAliases = ["lock-screen": "myLock"]
        prefs.snippetLayoutSettings["show_preview"] = "false"
        store.setCodableSetting(SettingsPreferences.key, prefs)
        func record(_ id: String, enabled: Bool, version: Int = 3) throws -> InstalledPlugin {
            var manifest: [String: JSONValue] = ["id": .string(id), "name": "Fixture", "version": "1",
                "apiVersion": .number(Double(version)), "entry": "rules.json", "tools": []]
            if id == "asky-snippets" && version == 4 { manifest["binding"] = "snippets" }
            return InstalledPlugin(manifest: try JSONDecoder().decode(PluginManifest.self, from: JSONValue.object(manifest).canonicalData()),
                repository: old.path, commit: "fixture", enabled: enabled, configuration: [:])
        }
        let retained = try record("custom", enabled: true, version: 4)
        let records = try [record("asky-snippets", enabled: true, version: 4),
                           record("asky-window-management", enabled: false), record("asky-chrome", enabled: false),
                           record("asky-color-picker", enabled: true), retained]
        store.setCodableSetting("plugins.installed", records)
        let app = try AppModel(root: old)
        try require(store.codableSetting("plugins.installed", as: [InstalledPlugin].self) == [retained],
                    "Migration must retire only former built-ins")
        try require(app.preferences.activeSources(in: sources) == [.snippets]
                    && app.preferences.activeSources(in: [.systemActions]).isEmpty,
                    "Built-in and data source switches must both allow access")
        try require(app.preferences.colorPickerEnabled && !app.preferences.browserSearchEnabled, "Direct upgrade switches")
        try require(!app.preferences.snippetPreviewEnabled && app.preferences.windowRooms == prefs.windowRooms
                    && app.preferences.systemActionAliases == prefs.systemActionAliases, "Migration lost user settings")
        app.preferences.snippetsEnabled = false
        app.preferences.windowManagementEnabled = true
        let reopened = try AppModel(root: old)
        try require(reopened.preferences.activeSources(in: sources) == [.windowManagement],
                    "Restart must preserve edits after migration")

        let intermediate = root.appending(path: "already-migrated")
        let previous = try LocalStore(root: intermediate)
        previous.setSetting("migration.builtInFeatures.v1", "1")
        prefs.windowManagementEnabled = true
        prefs.systemActionsEnabled = false
        prefs.screenColorFormat = .rgba
        prefs.commandKeywords["bookmark"] = "mybm"
        prefs.disabledSearchCommands.insert("tabs")
        prefs.searchCommandHotKeys = ["colorPicker": .init(code: 1, modifiers: 4608, label: "⌃⇧ S")]
        previous.setCodableSetting(SettingsPreferences.key, prefs)
        previous.setCodableSetting("plugins.installed", try [record("asky-chrome", enabled: true), retained])
        let upgraded = try AppModel(root: intermediate)
        try require(upgraded.preferences.snippetsEnabled && upgraded.preferences.windowManagementEnabled
                    && !upgraded.preferences.systemActionsEnabled, "Upgrade reran the previous migration")
        try require(!upgraded.preferences.colorPickerEnabled && upgraded.preferences.browserSearchEnabled
                    && upgraded.preferences.screenColorFormat == .rgba && upgraded.commandKeyword("bookmark") == "mybm"
                    && upgraded.preferences.disabledSearchCommands.contains("tabs")
                    && upgraded.preferences.searchCommandHotKeys == prefs.searchCommandHotKeys, "Lost search settings")
        try require(previous.codableSetting("plugins.installed", as: [InstalledPlugin].self) == [retained],
                    "Existing third-party plugins must survive upgrade")
        upgraded.preferences.browserSearchEnabled = false
        upgraded.preferences.colorPickerEnabled = true
        let restart = try AppModel(root: intermediate)
        try require(!restart.preferences.browserSearchEnabled && restart.preferences.colorPickerEnabled,
                    "Restart overwrote search switches")
        fresh.preferences.screenshotBeautifySettings = .init(isEnabled: true, backdrop: .artisticWallpaper(.oceanWave),
                                                             padding: 87, wallpaperBlur: 5, position: .bottomRight)
        let commands = try ConfigurationBackupService.exportData(from: fresh, sections: [.commands])
        try checkScreenshotPreviewMigration(commands)
        var oldCommands = try JSONSerialization.jsonObject(with: commands) as! [String: Any]
        oldCommands.removeValue(forKey: "includesSearchFeatureSwitches")
        var oldPrefs = oldCommands["preferences"] as! [String: Any]
        oldPrefs.removeValue(forKey: "browserSearchEnabled")
        oldPrefs.removeValue(forKey: "colorPickerEnabled")
        oldCommands["preferences"] = oldPrefs
        let oldBackup = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: oldCommands))
        try ConfigurationBackupService.applyImport(oldBackup, mode: .replace, into: restart)
        try require(!restart.preferences.browserSearchEnabled, "Old command backup enabled browser search")
        try ConfigurationBackupService.applyImport(ConfigurationBackupCodec.decodeAndValidate(commands), mode: .replace, into: restart)
        try require(restart.preferences.browserSearchEnabled && restart.preferences.colorPickerEnabled, "Command import")
        try require(restart.preferences.screenshotBeautifySettings == fresh.preferences.screenshotBeautifySettings.preferredStyle,
                    "Command import must restore the beautify recipe")

        let data = try ConfigurationBackupService.exportData(from: fresh, sections: [.snippets])
        var legacy = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        legacy.removeValue(forKey: "includesBuiltInSwitches")
        var values = legacy["preferences"] as! [String: Any]
        values.removeValue(forKey: "snippetsEnabled")
        legacy["preferences"] = values
        let backup = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: legacy))
        try ConfigurationBackupService.applyImport(backup, mode: .replace, into: reopened)
        try require(!reopened.preferences.snippetsEnabled, "Legacy selective import changed snippet enablement")
        let oldFull = try ConfigurationBackupCodec.decodeAndValidate(Data(
            #"{"schemaVersion":1,"appSettings":{},"preferences":{"windowManagementEnabled":false,"systemActionsEnabled":true}}"#.utf8))
        try ConfigurationBackupService.applyImport(oldFull, mode: .merge, into: reopened)
        try require(reopened.preferences.windowManagementEnabled && !reopened.preferences.systemActionsEnabled
                    && !reopened.preferences.snippetsEnabled, "Legacy flags must not override current built-ins")
        try ConfigurationBackupService.applyImport(ConfigurationBackupCodec.decodeAndValidate(data), mode: .replace, into: reopened)
        try require(reopened.preferences.snippetsEnabled && !reopened.preferences.systemActionsEnabled, "New selective import")
    }

    private static func checkOnboardingPreview(_ preview: ConfigurationImportPreview) throws {
        let flow = OnboardingFlow()
        try require(flow.step == .welcome && flow.handle(.back) == .stay && flow.step == .welcome,
                    "Back must stay on the first step")
        let slide = OnboardingSlide(flow: flow)
        for step in [OnboardingFlow.Step.shortcut, .permissions, .ai, .ready] {
            let previous = flow.step
            try require(flow.handle(.launcherHotKey) == .stay, "Only the final step handles the launcher shortcut")
            try require(flow.handle(.next) == .stay && flow.step == step, "Wrong next step")
            try require(slide.offset(.willAppear) > 0 && slide.offset(.didDisappear) < 0 && slide.offset(.identity) == 0,
                        "Forward must enter from the right and leave on the left")
            try require(flow.handle(.back) == .stay && flow.step == previous, "Wrong previous step")
            try require(slide.offset(.willAppear) < 0 && slide.offset(.didDisappear) > 0 && slide.offset(.identity) == 0,
                        "Back must reverse both sliding layers")
            try require(flow.handle(.next) == .stay && flow.step == step,
                        "Continue should advance without requiring setup")
        }
        try require(flow.handle(.launcherHotKey) == .openLauncher && flow.handle(.next) == .openLauncher,
                    "Both actions should finish the tour")
        try require(OnboardingFlow().step == .welcome, "Reopening the preview should start a new tour")

        let visible = CGRect(x: 0, y: 108, width: 1470, height: 815)
        let bounds = CGRect(origin: .zero, size: OnboardingLayout.size)
        let window = OnboardingWindowController.initialFrame(size: bounds.size, visible: visible)
        try require(visible.contains(window) && window.midX == visible.midX && window.midY > visible.midY,
                    "Keep the welcome window above the center of the usable desktop")
        let compact = CGRect(x: -1024, y: -320, width: 1024, height: 540)
        try require(compact.contains(OnboardingWindowController.initialFrame(size: bounds.size, visible: compact)),
                    "The raised window must fit on a small secondary screen")

        try require(OnboardingLaunchFrame.inwardDistance(at: 0.16) > 0.8
                    && OnboardingLaunchFrame.inwardDistance(at: 0.32) > 0.5
                    && OnboardingLaunchFrame.inwardDistance(at: 0.64) == 0,
                    "The inward flight should be visible near the edges before gathering at the center")
        let gathered = OnboardingLaunchFrame(elapsed: 0.82)
        let expanding = OnboardingLaunchFrame(elapsed: 0.95)
        let landed = OnboardingLaunchFrame(elapsed: OnboardingLaunchFrame.duration)
        let center = CGPoint(x: 735 - window.minX, y: 478 - window.minY)
        let opening = gathered.opening(in: bounds, from: center)
        try require(opening.midX == center.x && opening.midY == center.y
                    && landed.opening(in: bounds, from: center) == bounds,
                    "The window should expand from the screen center into its raised frame")
        try require(gathered.solid == 1 && gathered.expansion == 0 && expanding.expansion > 0
                    && expanding.expansion < 1, "The mark must gather before the window expands")
        try require(landed.content == 1 && landed.expansion == 1 && landed.markScale == 1 && landed.lift == 1,
                    "The opening must end at the welcome page's final geometry")

        guard let art = OnboardingLaunchArt(screen: visible, window: window) else {
            throw NSError(domain: "Onboarding mark", code: 1)
        }
        try require(bounds.size == CGSize(width: 1200, height: 680) && landed.radius == 24
                    && art.landing.x + visible.midX - window.minX == 102
                    && window.maxY - visible.midY + art.landing.y == 196,
                    "The particle mark must land on the welcome logo without jumping")
        try require(expanding.markScale > 1 && expanding.background == 1 && expanding.content == 0
                    && gathered.compression < 1 && landed.solid == 1,
                    "Gather the mark before expanding the aperture and fading in the welcome page")
        print("PASS particle intake, compression, expansion and landing (102,196) 1200x680 radius 24")

        let host = NSHostingView(rootView: ConfigurationImportConfirmDialog(
            preview: preview, mode: .constant(.replace), selection: .constant(preview.backup.availableSections),
            listMaxHeight: OnboardingView.importListMaxHeight, onConfirm: {}, close: {}
        ))
        host.layoutSubtreeIfNeeded()
        try require(host.fittingSize.height <= 500, "Backup import must fit in the 520 pt preview window")
    }

    private static func checkBackupSelection() throws {
        // Script Commands retired in #180 / PR #199: the export picker must not offer it any more.
        try require(BackupSection.retired == [.scriptCommands], "retired sections must stay limited to Script Commands")
        try require(BackupSection.exportable == BackupSection.allCases.filter { $0 != .scriptCommands },
                    "the export picker must list every section except the retired ones, in allCases order")
        try require(BackupSection.exportableAll == BackupSection.all.subtracting(BackupSection.retired),
                    "select-all must cover exactly the exportable sections")
        try require(!BackupSection.exportable.contains(.scriptCommands) &&
                    BackupSection.exportable.count == BackupSection.allCases.count - BackupSection.retired.count,
                    "the export picker must drop exactly the retired sections and keep every other row")

        for available in [BackupSection.all, BackupSection.exportableAll, [.general, .models]] {
            var selected: Set<BackupSection> = [.general]
            let binding = Binding(get: { selected }, set: { selected = $0 })
            for expected in [available, [], available] {
                let link = SettingsDialogLink.backupSelectAll(selection: binding, available: available)
                try require(link.identifier == "backup-select-all" && link.title == L10n.text(expected.isEmpty ? "取消全选" : "全选"),
                            "The selection action must describe the next operation")
                link.action()
                try require(selected == expected, "Select all must only restore sections available in this backup")
            }
        }

        let width = SettingsMetrics.detailMinimumWidth - 2 * SettingsMetrics.contentHorizontalPadding
        let sizes = [BackupSection.all, [.general], []].map { selection in
            NSHostingView(rootView: BackupExportHeader(selection: .constant(selection), export: {})
                .settingsCardRow().frame(width: width)).fittingSize
        }
        try require(sizes.allSatisfy { $0 == sizes.first && $0.height <= 2 * SettingsMetrics.singleLineRowHeight },
                    "Changing selection must keep export actions in one stable header row")
    }

    private static func assertLoginToggle() async {
        let (writes, events) = AsyncStream<Bool>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let login = LaunchAtLoginModel(query: { .notRegistered }, write: { enabled in
            precondition(!Thread.isMainThread)
            events.yield(enabled)
            if !enabled { precondition(release.wait(timeout: .now() + 5) == .success) }
            return enabled ? .requiresApproval : .notRegistered
        })
        login.setEnabled(false) { _, _ in preconditionFailure("Superseded request") }
        precondition(!login.isEnabled)
        var iterator = writes.makeAsyncIterator()
        let first = await iterator.next()
        precondition(first == false)
        await withCheckedContinuation { done in
            login.setEnabled(true) { status, error in
                precondition(error == nil && status == .requiresApproval)
                done.resume()
            }
            login.refresh()
            precondition(login.isEnabled)
            release.signal()
        }
        let last = await iterator.next()
        precondition(last == true && login.pending == nil && login.status == .requiresApproval && !login.isEnabled)

        let denied = LaunchAtLoginModel(query: { .enabled }, write: { _ in throw CocoaError(.fileWriteNoPermission) })
        await withCheckedContinuation { done in
            denied.setEnabled(false) { actual, error in
                precondition(actual == .enabled && error != nil)
                done.resume()
            }
            precondition(!denied.isEnabled)
        }
        precondition(denied.pending == nil && denied.isEnabled)
    }

    private static func checkOnboardingRecorder(root: URL) throws {
        let app = try AppModel(root: root)
        let flow = OnboardingFlow()
        _ = flow.handle(.next)
        let frame = NSRect(origin: .zero, size: OnboardingLayout.size)
        let window = SettingsEditingWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView],
                                           backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.routesRecorderClicks = true
        defer { window.close() }
        let host = NSHostingView(rootView: OnboardingView(app: app, flow: flow, navigate: { _ in }, close: {}))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = frame
        let content = WindowSurface.solidContentView(host, cornerRadius: OnboardingView.radius)
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        var pauses: [Bool] = []
        app.onHotKeyRecordingChange = { pauses.append($0) }
        let original = app.preferences.launcherHotKey
        app.onHotKeyChange = { _, _ in false }
        let conflict = app.shortcutCoordinator.applyGlobal(.launcher, code: UInt32(kVK_F12),
                                                            modifiers: UInt32(controlKey | optionKey), label: "⌃⌥F12")
        try require(conflict != .accepted && app.preferences.launcherHotKey == original, "Reject occupied hotkeys")
        app.onHotKeyChange = { _, _ in true }
        let baseCount = content.subviews.count
        // Exercise both keycaps without ever ordering a window or registering a global key.
        for (x, code) in [(99.0, kVK_Escape), (228.0, kVK_F12)] {
            let point = NSPoint(x: x, y: frame.height - 310)
            let target = content.hitTest(point) as? HotKeyRecorderField
            try require(target?.acceptsFirstMouse(for: nil) == true, "Both keycaps accept the first click")
            guard let recorder = target else { return }
            let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                          clickCount: 1, pressure: 1)!
            window.sendEvent(click)
            try require(recorder.recording && window.firstResponder === recorder && recorder.popover == nil
                        && recorder.anchoredPopover?.destination.title == GlobalHotKeySlot.launcher.localizedTitle
                        && recorder.anchoredPopover?.canBecomeKey == false
                        && content.subviews.count == baseCount,
                        "The first mouse-down must open the Settings recorder")
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code == kVK_Escape ? [] : [.control, .option],
                                       timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "",
                                       charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
            window.sendEvent(key)
            try require(!window.isVisible && !recorder.recording && recorder.popover == nil
                        && recorder.anchoredPopover == nil && content.subviews.count == baseCount,
                        "Ending a recording must remove its feedback without opening a window")
            if code == kVK_Escape {
                try require(app.preferences.launcherHotKey == original, "Escape must keep the previous shortcut")
            }
        }
        try require(pauses == [true, false, true, false], "Recording must pause and restore global shortcuts")
        let saved = try AppModel(root: root).preferences.launcherHotKey
        try require(saved.code == UInt32(kVK_F12) && saved.modifiers == UInt32(controlKey | optionKey),
                    "The recorded launcher shortcut must survive reopening")
        guard let field = content.hitTest(NSPoint(x: 99, y: frame.height - 310)) as? HotKeyRecorderField,
              field.accessibilityPerformPress() else { throw NSError(domain: "Settings recorder", code: 1) }
        for (index, flags) in [NSEvent.ModifierFlags.option, [], .option, []].enumerated() {
            let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                timestamp: 2 + Double(index) * 0.08, windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Option))!
            window.sendEvent(event)
            if index == 1 {
                try require(field.anchoredPopover?.state.pendingDoubleTapModifier?.symbol == "⌥" && field.recording, "Pending second tap")
            }
        }
        try require(!field.recording && app.preferences.launcherHotKey.isDoubleTapModifier
                    && field.popover == nil && field.anchoredPopover == nil, "Settings recorder modifier double tap")
        print("PASS Settings recorder, conflict, cancellation, persistence and double tap")
    }

    private static func run() async throws {
        let baseTemp = FileManager.default.temporaryDirectory.appendingPathComponent("Asky-backup-\(UUID().uuidString)", isDirectory: true)
        let sourceRoot = baseTemp.appendingPathComponent("source", isDirectory: true)
        let targetRoot = baseTemp.appendingPathComponent("target", isDirectory: true)
        let mergeRoot = baseTemp.appendingPathComponent("merge", isDirectory: true)
        let minimalRoot = baseTemp.appendingPathComponent("minimal", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: baseTemp) }

        let skillsApp = try AppModel(root: baseTemp.appending(path: "skills"))
        let skillsData = try ConfigurationBackupService.exportData(from: skillsApp, sections: [.agent])
        var legacySkills = try JSONSerialization.jsonObject(with: skillsData) as! [String: Any]
        legacySkills["aiCapabilities"] = nil
        legacySkills["ai.capabilities"] = ["skillDirectories": ["~/Skills"], "disabledSkills": ["demo"],
                                  "clis": [["command": "echo", "policy": "direct"]]] as [String: Any]
        let restored = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: legacySkills))
        try ConfigurationBackupService.applyImport(restored, mode: .replace, into: skillsApp)
        let roundTrip = try ConfigurationBackupService.exportData(from: skillsApp, sections: [.agent])
        let skills = try ConfigurationBackupCodec.decodeAndValidate(roundTrip).aiCapabilities
        try require(skills == AICapabilitySettings(skillDirectories: ["~/Skills"], disabledSkills: ["demo"]),
                    "Legacy CLI data must not reset skill directories or disabled skills")
        try require(!String(decoding: roundTrip, as: UTF8.self).contains("\"clis\""), "Legacy grants leaked into export")
        legacySkills["ai.capabilities"] = nil
        let absent = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: legacySkills))
        try ConfigurationBackupService.applyImport(absent, mode: .replace, into: skillsApp)
        try require(ConfigurationBackupService.makeBackup(from: skillsApp).aiCapabilities == skills, "Missing skills cleared local settings")

        await assertLoginToggle()
        try checkBackupSelection()
        try checkOnboardingRecorder(root: baseTemp.appendingPathComponent("onboarding"))
        try checkScreenshotSaveDirectory()
        try checkBuiltInMigration(baseTemp)

        // 0. Default export filename format
        let fixedDate = ISO8601DateFormatter().date(from: "2026-12-11T10:00:00Z")!
        let defaultName = ConfigurationBackupCodec.defaultExportFileName(date: fixedDate)
        try require(defaultName.hasPrefix("Asky-Settings-2026-12-") && defaultName.hasSuffix(".json"),
                    "default export filename must match Asky-Settings-YYYY-MM-DD.json, got \(defaultName)")

        // 1. Populate rich source AppModel covering all portable settings & sensitive/machine-bound sentinels.
        let sourceApp = try AppModel(root: sourceRoot)
        let sourceBookmarkSentinel = Data("SOURCE-CHROME-BOOKMARK-BINARY-SECRET".utf8)
        let sourceBookmarkBase64 = sourceBookmarkSentinel.base64EncodedString()

        var srcSettings = AppSettings()
        srcSettings.enabledSources = [.calendar, .notes, .memory]
        srcSettings.fileScopes = ["/Users/example/Workspace", "/Users/example/Documents"]
        srcSettings.excludedDirectories = ["Library", ".git", "DerivedData"]
        srcSettings.notesFolders = [NotesFolder(account: "iCloud", folder: "Work", folderID: "folder-1")]
        srcSettings.chromeBookmarkFolderAccess = sourceBookmarkSentinel
        srcSettings.clipboardEnabled = false
        srcSettings.conversationRetention = .sevenDays
        srcSettings.clipboardRetention = .oneDay
        srcSettings.calculatorHistoryRetention = .ninetyDays
        srcSettings.clipboardExcludedApps = ["com.1password.1password", "com.example.secret"]
        srcSettings.terminalApplicationID = "com.googlecode.iterm2"
        srcSettings.terminalWorkingDirectory = "/Users/example/Workspace"
        srcSettings.terminalKeyword = "$"
        srcSettings.memoryExtractionPaused = true
        srcSettings.backgroundAI = true
        srcSettings.webSearchEnabled = false
        srcSettings.proactiveReminders = true
        srcSettings.agentReplyNotifications = true
        srcSettings.advisorReadsMessages = true
        srcSettings.messagesLookbackDays = 7
        srcSettings.approvalMode = .fullAccess
        srcSettings.agentPromptStyle = .rigorous
        srcSettings.agentCustomInstructions = "Prefer concise bullet points."
        srcSettings.generatedFilesDirectory = "~/Documents/AskyExports"
        sourceApp.settings = srcSettings

        var srcPrefs = SettingsPreferences()
        srcPrefs.folderBackspaceBehavior = .exitNavigation
        srcPrefs.launcherWindowMode = .expanded
        srcPrefs.launcherPopToRootBehavior = .tenMinutes
        srcPrefs.launcherInputSourceID = "com.apple.keylayout.ABC"
        srcPrefs.defaultCurrencyCode = "USD"
        srcPrefs.defaultTimeZoneIdentifier = "Asia/Tokyo"
        srcPrefs.useNumberGroupingSeparator = true
        srcPrefs.searchCommandHotKeys = ["applications": .init(code: 18, modifiers: 4608, label: "⌃⇧ 1")]
        srcPrefs.calculationHotKeys["currency"] = .init(code: 3, modifiers: 4608, label: "⌃⇧ F")
        srcPrefs.brandColor = BrandColor.blue.rawValue
        srcPrefs.agentAvatar = AgentAvatar.chubbyAstronaut.rawValue
        srcPrefs.appearance = "dark"
        srcPrefs.showMenuBarIcon = false
        srcPrefs.showDockIcon = true
        srcPrefs.hasInitializedLoginItem = true
        srcPrefs.liquidGlass = false
        srcPrefs.automaticUpdates = false
        srcPrefs.language = .english
        srcPrefs.hotKeyCode = UInt32(kVK_ANSI_K)
        srcPrefs.hotKeyModifiers = UInt32(cmdKey | shiftKey)
        srcPrefs.hotKeyLabel = "⇧⌘ K"
        srcPrefs.hiddenShortcutNames = ["Make QR Code"]
        srcPrefs.aliases = [
            LauncherAlias(alias: "", kind: "shortcut", target: "Make QR Code",
                          hotKey: .init(code: 31, modifiers: UInt32(controlKey | optionKey | shiftKey), label: "⌃⌥⇧ O")),
            LauncherAlias(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, alias: "sf", kind: "app", target: "/Applications/Safari.app"),
        ]
        srcPrefs.quicklinks = [
            Quicklink(
                id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
                name: "GitHub Search",
                template: "https://github.com/search?q={query}",
                keyword: "gh",
                iconSymbol: "bookmark",
                tag: "工作"
            ),
        ]
        srcPrefs.commandKeywords = ["go": "gg", "ai": "ask", "clipboard": ""]
        GlobalHotKeySlot.clipboard.write(.unassignedGlobal, into: &srcPrefs)
        srcPrefs.searchCommandHotKeys?["go"] = .init(code: 20, modifiers: 4608, label: "⌃⇧ 3")
        srcPrefs.searchCommandHotKeys?["ai"] = .init(code: 21, modifiers: 4608, label: "⌃⇧ 4")
        srcPrefs.quicklinkHotKeys = [srcPrefs.quicklinks[0].id.uuidString: .init(code: 23, modifiers: 4608, label: "⌃⇧ 5")]
        srcPrefs.pluginHotKeys = ["sample/launch": .init(code: 24, modifiers: 4608, label: "⌃⇧ =")]
        srcPrefs.snippetLayoutSettings = ["preview": "expanded"]
        srcPrefs.terminalHotKey = .init(code: 22, modifiers: 4608, label: "⌃⇧ 6")
        srcPrefs.systemActionHotKeys = [SystemActionID.darkMode.rawValue: .init(code: 26, modifiers: 4608, label: "⌃⇧ 7")]
        srcPrefs.disabledBuiltInCommands = ["bd", "wb"]
        srcPrefs.disabledRecords = [.quicklink(srcPrefs.quicklinks[0].id)]
        srcPrefs.settingsPageAliases = ["builtIn": "webcommands", "chrome": "browser"]
        srcPrefs.settingsPageHotKeys["builtIn"] = .init(code: 106, modifiers: 6912, label: "⌃⌥⇧⌘ F16")
        srcPrefs.disabledSearchCommands = ["tabs"]
        srcPrefs.windowManagementEnabled = true
        srcPrefs.windowManagementShowInLauncher = false
        srcPrefs.windowGap = 8
        srcPrefs.windowCycleMode = .sizes
        srcPrefs.windowWrapsDisplays = false
        srcPrefs.windowKeepsProportions = false
        srcPrefs.windowMoveCreatesSpace = false
        srcPrefs.windowCommandHotKeys = [
            WindowTilingCommandID.leftHalf.rawValue: LauncherActionShortcut(code: UInt32(kVK_LeftArrow), modifiers: UInt32(optionKey | controlKey), label: "⌃⌥ ←"),
        ]
        srcPrefs.disabledWindowCommands = [WindowTilingCommandID.rightHalf.rawValue]
        srcPrefs.windowCommandAliases = [WindowTilingCommandID.maximize.rawValue: "full"]
        srcPrefs.snippetAutoExpandEnabled = true
        let roomID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        srcPrefs.windowRooms = [
            WindowRoom(
                id: roomID,
                name: "Coding",
                iconSymbol: "laptopcomputer",
                items: [
                    WindowRoomItem(
                        bundleIdentifier: "com.apple.Terminal",
                        applicationName: "Terminal",
                        placement: .preset(.leftHalf)
                    ),
                ],
                hotKey: WindowShortcutSpec(code: UInt32(kVK_ANSI_1), modifiers: UInt32(optionKey | controlKey), label: "⌃⌥ 1")
            ),
        ]
        srcPrefs.systemActionsEnabled = false
        srcPrefs.showSystemActionsMenuBarIcon = true
        srcPrefs.systemActionsMenuBarItems = [SystemActionID.darkMode.rawValue, SystemActionID.keepAwake.rawValue]
        srcPrefs.disabledSystemActions = [SystemActionID.emptyTrash.rawValue]
        srcPrefs.systemActionAliases = [SystemActionID.darkMode.rawValue: "dm"]
        let script = ScriptCommand(title: "Example", script: "print(42)", interpreter: .python,
                                   outputMode: .previewPanel, argumentPlaceholder: "URL", workingDirectory: "/tmp",
                                   isEnabled: false, createdAt: fixedDate, updatedAt: fixedDate)
        try sourceApp.scriptStore.upsert(script)
        sourceApp.reloadScriptCommands()
        srcPrefs.scriptAliases[script.id.uuidString] = "example"
        srcPrefs.scriptHotKeys[script.id.uuidString] = .init(code: 35, modifiers: 6656, label: "⌃⌥⇧ P")
        sourceApp.preferences = srcPrefs
        sourceApp.webSearchBrowserID = "org.example.Browser"
        let customClient = MCPInstance(name: "Work alias", enabled: true, readOnly: false, sources: [.notepad],
                                 appPath: "/Applications/Example.app", bundleIdentifier: "org.example.Client")
        try MCPInstanceStore(sourceApp.store).save(customClient, credentialHash: "never-export-this")
        sourceApp.store.setCodableSetting(AICapabilityManager.settingsKey,
            AICapabilitySettings(skillDirectories: ["~/Skills"], disabledSkills: ["demo"]))

        let snippet1 = Snippet(
            id: "snip-1",
            name: "Signature",
            content: "Best regards,\nNiall ({date:yyyy-MM-dd})",
            keyword: ";sig",
            enabled: true,
            createdAt: fixedDate,
            updatedAt: fixedDate
        )
        sourceApp.upsertSnippet(snippet1)

        let profile1 = ModelProfile(
            id: "prof-openai",
            provider: "openai",
            configuration: ModelConfiguration(
                baseURL: URL(string: "https://user:supersecret@api.openai.com/v1?api_key=supersecret#supersecret")!,
                modelName: "gpt-4.1",
                credentialRef: "model-api-key.prof-openai",
                capabilities: ModelCapabilities(text: .available, image: .available, tools: .available),
                reasoningEffort: .medium
            ),
            selectedModels: ["gpt-4.1", "future-model"]
        )
        let profile2 = ModelProfile(
            id: "prof-claude",
            provider: "anthropic",
            configuration: ModelConfiguration(
                baseURL: URL(string: "https://api.anthropic.com/v1")!,
                modelName: "claude-sonnet-4",
                credentialRef: "model-api-key",
                capabilities: ModelCapabilities(text: .available, image: .unavailable, tools: .available),
                reasoningEffort: .high
            )
        )
        sourceApp.modelProfileCatalog = ModelProfileCatalog(profiles: [profile1, profile2], activeID: profile1.id)

        // 2. Export JSON and assert schema, readability, zero Keychain secrets, and zero bookmark leakage.
        let exportedData = try ConfigurationBackupService.exportData(from: sourceApp, exportedAt: fixedDate, appVersion: "1.2.3")
        let exportedText = String(decoding: exportedData, as: UTF8.self)
        try require(exportedText.contains("\"schemaVersion\" : 1"), "exported JSON must include schemaVersion: 1")
        try require(exportedText.contains("\"appVersion\" : \"1.2.3\""), "exported JSON must include appVersion")
        try require(exportedText.contains("\"exportedAt\" : \"2026-12-11T10:00:00Z\""), "exported JSON must include ISO8601 exportedAt")
        try require(!exportedText.contains("chromeBookmarkFolderAccess"), "chromeBookmarkFolderAccess key must never be exported")
        try require(!exportedText.contains(sourceBookmarkBase64), "chromeBookmarkFolderAccess bytes must never be exported")
        try require(!exportedText.contains("credentialRef"), "credentialRef must never be exported")
        try require(!exportedText.contains("model-api-key"), "Keychain account token must never be exported")
        try require(!exportedText.contains("supersecret"), "URL credentials must be stripped on export")
        try require(exportedText.contains("https://api.openai.com/v1"), "sanitized baseURL must be preserved")

        try require(!exportedText.contains("never-export-this"), "MCP credential leaked")

        // 2b. The export picker never writes retired Script Commands, while a complete export
        // (rollback snapshot) still carries them so locally kept legacy data can be restored.
        let pickerData = try ConfigurationBackupService.exportData(from: sourceApp, exportedAt: fixedDate,
                                                                  appVersion: "1.2.3", sections: BackupSection.exportableAll)
        let pickerRoot = try JSONSerialization.jsonObject(with: pickerData) as! [String: Any]
        try require(pickerRoot["scriptCommands"] == nil, "the export picker must not write retired script commands")
        try require(!((pickerRoot["preferences"] as! [String: Any]).keys.contains("scriptAliases")) &&
                    !((pickerRoot["preferences"] as! [String: Any]).keys.contains("scriptHotKeys")),
                    "retired script bindings leaked into the picker export")
        try require((pickerRoot["sections"] as! [String]).sorted() == BackupSection.exportable.map(\.rawValue).sorted(),
                    "the picker export must declare exactly the exportable sections")
        let pickerBackup = try ConfigurationBackupCodec.decodeAndValidate(pickerData)
        try require(pickerBackup.availableSections == BackupSection.exportableAll, "picker export sections must round-trip")
        try require(!ConfigurationBackupService.buildSummary(for: pickerBackup).contains { $0.id == .scriptCommands },
                    "the import preview of a picker export must not list retired Script Commands")
        try require(exportedText.contains("\"scriptCommands\""), "a complete export must still carry script commands for rollback")
        let fresh = try AppModel(root: baseTemp.appending(path: "new-store"))
        let fullPreview = try ConfigurationBackupService.previewImport(from: exportedData, sourceFileName: "all.json", currentApp: fresh)
        try ConfigurationBackupService.applyImport(fullPreview.backup, mode: .replace, into: fresh,
                                                    selection: Set(fullPreview.summaryItems.map(\.id)))
        func verifyNewFields(_ app: AppModel) throws {
            let snapshot = ConfigurationBackupService.makeBackup(from: app)
            try require(snapshot.webSearchBrowserID == "org.example.Browser" && WebSearchBrowser.selection(in: app.store) == snapshot.webSearchBrowserID,
                        "lost browser selection")
            try require(snapshot.scriptCommands == fullPreview.backup.scriptCommands && snapshot.scriptCommands?.count == 1 &&
                        snapshot.preferences.scriptAliases == srcPrefs.scriptAliases && snapshot.preferences.scriptHotKeys == srcPrefs.scriptHotKeys,
                        "lost script or bindings")
            try require(snapshot.preferences.disabledBuiltInCommands == srcPrefs.disabledBuiltInCommands &&
                        snapshot.preferences.disabledRecords == srcPrefs.disabledRecords &&
                        snapshot.preferences.commandKeywords == srcPrefs.commandKeywords &&
                        snapshot.preferences.searchCommandHotKeys == srcPrefs.searchCommandHotKeys, "lost web commands")
            try require(snapshot.aiCapabilities == skills, "lost skills")
            let clients = MCPInstanceStore(app.store).all()
            try require(clients.count == 1 && clients[0].readOnly && !clients[0].enabled && clients[0].sources.isEmpty &&
                        snapshot.mcpApplications == [BackupMCPApplication(customClient)!], "incorrect MCP application or access")
        }
        try verifyNewFields(try AppModel(root: fresh.store.root))
        var legacy = try JSONSerialization.jsonObject(with: exportedData) as! [String: Any]
        legacy.removeValue(forKey: "webSearchBrowserID")
        legacy.removeValue(forKey: "mcpApplications")
        let oldFile = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: legacy))
        try ConfigurationBackupService.applyImport(oldFile, mode: .replace, into: fresh)
        try verifyNewFields(fresh)

        // 3. Preview & replace-import into target AppModel with its own local bookmark + legacy credentialRef.
        let targetApp = try AppModel(root: targetRoot)
        try targetApp.keychain.set("target-only", account: "model-api-key")
        let localBookmarkSentinel = Data("TARGET-LOCAL-BOOKMARK-DO-NOT-CLEAR".utf8)
        targetApp.settings.chromeBookmarkFolderAccess = localBookmarkSentinel
        targetApp.settings.mcpEnabled = false
        targetApp.settings.mcpCapabilities = [.notepad]
        targetApp.preferences.hasInitializedLoginItem = false
        targetApp.modelProfileCatalog = ModelProfileCatalog(
            profiles: [
                ModelProfile(
                    id: "prof-claude",
                    provider: "anthropic",
                    configuration: ModelConfiguration(
                        baseURL: URL(string: "https://old.example.com/v1")!,
                        modelName: "old-claude",
                        credentialRef: "model-api-key"
                    )
                ),
            ],
            activeID: "prof-claude"
        )

        var importedHookFired = 0
        var snippetsHookFired = 0
        var settingsHookFired = 0
        var menuBarVisibilityEvents: [Bool] = []
        var dockVisibilityEvents: [Bool] = []
        targetApp.onConfigurationImported = { importedHookFired += 1 }
        targetApp.onSnippetsConfigChange = { snippetsHookFired += 1 }
        targetApp.onSettingsChange = { settingsHookFired += 1 }
        targetApp.onMenuBarIconVisibilityChange = { menuBarVisibilityEvents.append($0) }
        targetApp.onDockIconVisibilityChange = { dockVisibilityEvents.append($0) }

        let preview = try ConfigurationBackupService.previewImport(
            from: exportedData,
            sourceFileName: "Asky-Settings-2026-12-11.json",
            currentApp: targetApp
        )
        try require(preview.summaryItems.count == BackupSection.all.count, "preview must list all configuration categories")
        try require(preview.languageWillChange, "preview must detect language change from system to english")
        try checkOnboardingPreview(preview)

        let rollback = await ConfigurationBackupService.prepareRollback(from: targetApp)
        try require(rollback != nil, "Background rollback encoding failed")
        let replaceResult = try ConfigurationBackupService.applyImport(preview.backup, mode: .replace, into: targetApp,
                                                                       preparedRollback: rollback)
        try require(replaceResult.mode == .replace, "result must report replace mode")
        try require(replaceResult.languageChanged, "result must report language change")
        try require(replaceResult.rollbackSnapshotURL != nil, "rollback snapshot file must be created")
        if let snapshotURL = replaceResult.rollbackSnapshotURL {
            let snapshotText = try String(contentsOf: snapshotURL, encoding: .utf8)
            try require(!snapshotText.contains(localBookmarkSentinel.base64EncodedString()),
                        "rollback snapshot must not leak local bookmark bytes")
            try require(!snapshotText.contains("model-api-key"),
                        "rollback snapshot must not leak credentialRef")
        }

        try require(importedHookFired == 1, "onConfigurationImported must fire once")
        try require(snippetsHookFired >= 1, "onSnippetsConfigChange must fire")
        try require(settingsHookFired >= 1, "onSettingsChange must fire")
        try require(menuBarVisibilityEvents.last == false, "menu bar visibility hook must update")
        try require(dockVisibilityEvents.last == true, "dock visibility hook must update")
        try require(BrandTheme.shared.color == .blue, "brand color runtime theme must update immediately")

        // Verify local machine-bound data preserved while portable fields round-tripped identically.
        try require(targetApp.settings.chromeBookmarkFolderAccess == localBookmarkSentinel,
                    "local chromeBookmarkFolderAccess must be preserved on import")
        try require(targetApp.preferences.hasInitializedLoginItem == false,
                    "local hasInitializedLoginItem must be preserved on import")
        try require(targetApp.settings.mcpEnabled == false && targetApp.settings.mcpCapabilities == [.notepad],
                    "Importing a backup during setup must preserve local MCP access")
        try require(targetApp.settings.enabledSources == srcSettings.enabledSources, "enabledSources mismatch")
        try require(targetApp.settings.terminalKeyword == "$", "terminalKeyword mismatch")
        try require(targetApp.settings.agentPromptStyle == .rigorous, "agentPromptStyle mismatch")
        try require(targetApp.settings.agentReplyNotifications == true, "reply notification preference mismatch")
        try require(targetApp.settings.agentCustomInstructions == "Prefer concise bullet points.", "custom instructions mismatch")
        try require(targetApp.preferences.appearance == "dark", "appearance mismatch")
        try require(targetApp.agentAvatar.preset == .chubbyAstronaut, "agentAvatar mismatch")
        try require(targetApp.preferences.launcherWindowMode == .expanded, "launcherWindowMode mismatch")
        try require(targetApp.preferences.launcherPopToRootBehavior == .tenMinutes, "launcherPopToRootBehavior mismatch")
        try require(targetApp.preferences.hotKeyCode == srcPrefs.hotKeyCode && targetApp.preferences.hotKeyLabel == "⇧⌘ K", "hotkey mismatch")
        try require(targetApp.preferences.hiddenShortcutNames == srcPrefs.hiddenShortcutNames, "shortcut visibility mismatch")
        try require(targetApp.preferences.aliases == srcPrefs.aliases, "aliases mismatch")
        try require(targetApp.preferences.quicklinks == srcPrefs.quicklinks, "quicklinks mismatch")
        try require(targetApp.preferences.windowRooms == srcPrefs.windowRooms, "windowRooms mismatch")
        try require(!targetApp.preferences.windowMoveCreatesSpace, "windowMoveCreatesSpace mismatch")
        try require(targetApp.preferences.systemActionsEnabled == false
                    && targetApp.preferences.showSystemActionsMenuBarIcon == true
                    && targetApp.preferences.systemActionsMenuBarItems == srcPrefs.systemActionsMenuBarItems
                    && targetApp.preferences.systemActionAliases == srcPrefs.systemActionAliases, "system actions mismatch")
        try require(targetApp.snippets.count == 1 && targetApp.snippets[0].name == "Signature" && targetApp.snippets[0].keyword == ";sig", "snippets mismatch")
        try require(targetApp.modelProfileCatalog.profiles.count == 2, "model profiles count mismatch")
        try require(targetApp.modelProfileCatalog.activeID == "prof-openai", "active model profile ID mismatch")
        let importedClaude = targetApp.modelProfileCatalog.profiles.first { $0.id == "prof-claude" }
        let preservedCredential = try targetApp.keychain.read(account: "model-api-key")
        try require(preservedCredential == "target-only" && !fresh.keychain.contains(account: "model-api-key"), "Credential crossed stores")
        try require(importedClaude?.configuration.credentialRef == "model-api-key",
                    "existing local credentialRef must be preserved for matching profile ID")
        let importedOpenAI = targetApp.modelProfileCatalog.profiles.first { $0.id == "prof-openai" }
        try require(importedOpenAI?.selectedModels == profile1.selectedModels, "selected API models lost on import")
        try require(importedOpenAI?.configuration.credentialRef == ModelSettings.keyAccount(forProfileID: "prof-openai"),
                    "new imported profile must bind to deterministic Keychain account ref")

        // Verify persistence across AppModel restart.
        let reopenedTarget = try AppModel(root: targetRoot)
        try require(reopenedTarget.settings.chromeBookmarkFolderAccess == localBookmarkSentinel, "bookmark must persist across restart")
        try require(reopenedTarget.settings.calculatorHistoryRetention == .ninetyDays, "calculator retention must persist across restart")
        try require(reopenedTarget.preferences.clipboardHotKey == .unassignedGlobal && reopenedTarget.commandKeyword("clipboard").isEmpty,
                    "Explicitly cleared shortcuts and command keywords must survive backup and restart")
        try require(reopenedTarget.preferences.launcherInputSourceID == srcPrefs.launcherInputSourceID,
                    "launcher input source must persist after import and restart")
        try require(reopenedTarget.preferences.quicklinkHotKeys == srcPrefs.quicklinkHotKeys, "quicklink shortcuts mismatch")
        try require(reopenedTarget.preferences.pluginHotKeys == srcPrefs.pluginHotKeys, "plugin shortcut mismatch")
        try require(reopenedTarget.preferences.terminalHotKey == srcPrefs.terminalHotKey, "terminal shortcut mismatch")
        try require(reopenedTarget.preferences.systemActionHotKeys == srcPrefs.systemActionHotKeys, "system action shortcuts mismatch")
        try require(reopenedTarget.preferences.settingsPageAliases == srcPrefs.settingsPageAliases &&
                    reopenedTarget.preferences.settingsPageHotKeys == srcPrefs.settingsPageHotKeys &&
                    reopenedTarget.preferences.disabledBuiltInCommands == srcPrefs.disabledBuiltInCommands &&
                    reopenedTarget.commandKeyword("go") == "gg", "Web commands and legacy settings bindings must round-trip")
        try require(reopenedTarget.preferences.searchCommandHotKeys == srcPrefs.searchCommandHotKeys, "search shortcuts must persist across restart")
        try require(reopenedTarget.preferences.calculationHotKeys == srcPrefs.calculationHotKeys, "currency shortcut must persist across restart")
        try require(reopenedTarget.preferences.quicklinks == srcPrefs.quicklinks, "quicklinks must persist across restart")
        try require(reopenedTarget.preferences.windowRooms == srcPrefs.windowRooms, "rooms must persist across restart")
        try require(reopenedTarget.snippets.count == 1 && reopenedTarget.snippets[0].id == "snip-1", "snippets must persist across restart")
        try require(reopenedTarget.modelProfileCatalog.activeID == "prof-openai", "model profiles must persist across restart")
        try require(reopenedTarget.agentAvatar.preset == .chubbyAstronaut, "agentAvatar must persist across restart")

        // 4. Legacy action settings are ignored and imported bookmarks never overwrite local access.
        var craftedDict = try JSONSerialization.jsonObject(with: exportedData) as! [String: Any]
        var legacyPreferences = craftedDict["preferences"] as! [String: Any]
        legacyPreferences.removeValue(forKey: "launcherInputSourceID")
        legacyPreferences["quickActionsHotKey"] = ["code": 12, "modifiers": 256, "label": "⌘ Q"]
        legacyPreferences["customQuickActions"] = [["id": "custom-qa-1", "title": "Translate"]]
        legacyPreferences["commandKeywords"] = srcPrefs.commandKeywords.merging(["quickActions": "qa"]) { _, new in new }
        legacyPreferences["disabledSearchCommands"] = Array(srcPrefs.disabledSearchCommands.union(["quickActions"]))
        craftedDict["preferences"] = legacyPreferences
        var craftedAppSettings = craftedDict["appSettings"] as! [String: Any]
        craftedAppSettings["chromeBookmarkFolderAccess"] = Data("ATTACKER-BOOKMARK".utf8).base64EncodedString()
        craftedDict["appSettings"] = craftedAppSettings
        let craftedData = try JSONSerialization.data(withJSONObject: craftedDict)
        let craftedBackup = try ConfigurationBackupCodec.decodeAndValidate(craftedData)
        try require(craftedBackup.preferences.launcherInputSourceID == nil, "legacy backups must default to no switching")
        try require(craftedBackup.preferences.commandKeywords == srcPrefs.commandKeywords &&
                    craftedBackup.preferences.disabledSearchCommands == srcPrefs.disabledSearchCommands,
                    "legacy import must discard only the retired command")
        _ = try ConfigurationBackupService.applyImport(craftedBackup, mode: .replace, into: reopenedTarget)
        try require(reopenedTarget.settings.chromeBookmarkFolderAccess == localBookmarkSentinel,
                    "injected chromeBookmarkFolderAccess in JSON must be ignored")

        // 5. Merge mode keeps local-only items while merging incoming items and resolving snippet keyword collisions.
        let mergeApp = try AppModel(root: mergeRoot)
        let localQuicklink = Quicklink(name: "Local Link", template: "https://local.example.com", keyword: "loc")
        let localRoom = WindowRoom(name: "Local Room", items: [])
        let localKey = LauncherActionShortcut(code: 25, modifiers: 4608, label: "⌃⇧ 9")
        let optionalSlots: [WritableKeyPath<SettingsPreferences, LauncherActionShortcut?>] = [
            \.menuSearchHotKey, \.snippetsHotKey, \.snippetCreateHotKey, \.snippetManageHotKey,
            \.windowManagementHotKey, \.systemActionsHotKey, \.systemSettingsHotKey
        ]
        let disabledSets: [WritableKeyPath<SettingsPreferences, Set<String>>] = [
            \.disabledBuiltInCommands, \.disabledSearchCommands, \.disabledWindowCommands, \.disabledSystemActions,
            \.disabledSystemSettings, \.disabledSettingsPageCommands
        ]
        for slot in optionalSlots { mergeApp.preferences[keyPath: slot] = localKey }
        for slot in disabledSets { mergeApp.preferences[keyPath: slot].insert("local") }
        mergeApp.preferences.pluginHotKeys = ["sample/local": localKey, "sample/launch": localKey]
        mergeApp.preferences.snippetLayoutSettings = ["local": "saved", "preview": "compact"]
        mergeApp.preferences.searchCommandHotKeys = ["files": .init(code: 19, modifiers: 4608, label: "⌃⇧ 2")]
        mergeApp.preferences.calculationHotKeys["conversion"] = .init(code: 32, modifiers: 4608, label: "⌃⇧ U")
        mergeApp.preferences.quicklinks = [localQuicklink]
        mergeApp.preferences.disabledRecords = [.quicklink(localQuicklink.id)]
        mergeApp.preferences.windowRooms = [localRoom]
        mergeApp.upsertSnippet(Snippet(id: "local-snip", name: "Local Sig", content: "Local", keyword: ";sig"))
        mergeApp.modelProfileCatalog = ModelProfileCatalog(
            profiles: [
                ModelProfile(
                    id: "local-prof",
                    provider: "custom",
                    configuration: ModelConfiguration(
                        baseURL: URL(string: "https://local.llm.example.com/v1")!,
                        modelName: "local-model",
                        credentialRef: "model-api-key.local-prof"
                    )
                ),
            ],
            activeID: "local-prof"
        )

        _ = try ConfigurationBackupService.applyImport(preview.backup, mode: .merge, into: mergeApp)
        try require(Set((mergeApp.preferences.searchCommandHotKeys ?? [:]).keys) == ["applications", "files", "go", "ai"], "preserve search shortcuts on merge")
        try require(Set(mergeApp.preferences.calculationHotKeys.keys) == ["currency", "conversion"], "merge must preserve independent tool bindings")
        try require(optionalSlots.allSatisfy { mergeApp.preferences[keyPath: $0] == localKey }, "merge lost optional bindings")
        try require(disabledSets.allSatisfy { mergeApp.preferences[keyPath: $0].contains("local") }, "merge lost disabled commands")
        try require(mergeApp.preferences.disabledRecords == srcPrefs.disabledRecords.union([.quicklink(localQuicklink.id)]),
                    "merge lost disabled records")
        try require(mergeApp.preferences.pluginHotKeys == srcPrefs.pluginHotKeys.merging(["sample/local": localKey]) { _, new in new },
                    "merge must preserve local plugin commands and prefer imported bindings")
        try require(mergeApp.preferences.snippetLayoutSettings == ["local": "saved", "preview": "expanded"], "merge lost layout")
        try require(mergeApp.preferences.quicklinks.contains(srcPrefs.quicklinks[0]), "merge lost quicklink artwork")
        try require(mergeApp.preferences.quicklinks.count == 2, "merge mode must keep local quicklink and add imported quicklink")
        try require(mergeApp.preferences.windowRooms.count == 2, "merge mode must keep local room and add imported room")
        try require(mergeApp.snippets.count == 2, "merge mode must keep local snippet and add imported snippet")
        let mergedLocalSnip = mergeApp.snippets.first { $0.id == "local-snip" }
        try require(mergedLocalSnip?.keyword == "", "merge mode must clear colliding keyword on older snippet")
        try require(mergeApp.modelProfileCatalog.profiles.count == 3, "merge mode must keep local model profile and add imported ones")
        try require(mergeApp.modelProfileCatalog.activeID == "local-prof", "merge mode must retain existing local active model profile")

        // 6. Backward compatibility with minimal older backup missing newer optional fields.
        let minimalJSON = """
        {
          "schemaVersion": 1,
          "appSettings": {
            "clipboardEnabled": false
          },
          "preferences": {
            "appearance": "light",
            "brandColor": "green"
          }
        }
        """
        let minimalApp = try AppModel(root: minimalRoot)
        let prepared = await ConfigurationBackupService.prepareRollback(from: minimalApp)
        let dock = minimalApp.preferences.showDockIcon
        minimalApp.preferences.showDockIcon.toggle()
        guard let prepared, let updated = ConfigurationBackupService.writeRollbackSnapshotIfPossible(
            from: minimalApp, prepared: prepared) else { throw SimulatedCommitError() }
        let snapshot = try ConfigurationBackupCodec.decodeAndValidate(Data(contentsOf: updated))
        try require(snapshot.preferences.showDockIcon == !dock, "A stale rollback must capture the latest preferences")
        minimalApp.preferences.showDockIcon = dock
        print("PASS prepared rollback and concurrent settings change")
        let minimalPreview = try ConfigurationBackupService.previewImport(
            from: Data(minimalJSON.utf8),
            sourceFileName: "legacy-minimal.json",
            currentApp: minimalApp
        )
        _ = try ConfigurationBackupService.applyImport(minimalPreview.backup, mode: .replace, into: minimalApp)
        try require(minimalApp.settings.clipboardEnabled == false, "minimal backup clipboardEnabled must apply")
        try require(minimalApp.preferences.appearance == "light", "minimal backup appearance must apply")
        try require(minimalApp.preferences.brandColor == BrandColor.green.rawValue, "minimal backup brandColor must apply")
        try require(minimalApp.snippets.isEmpty && minimalApp.modelProfileCatalog.profiles.isEmpty, "missing optional sections must default empty")

        // 7. Rejection tests: malformed JSON, missing structure, unsupported schemaVersion, invalid fields, zero mutation.
        let snapshotSettingsBeforeErrors = minimalApp.settings
        let snapshotPrefsBeforeErrors = minimalApp.preferences

        func assertRejects(_ data: Data, _ label: String, verify: (ConfigurationBackupError) -> Bool) throws {
            do {
                _ = try ConfigurationBackupCodec.decodeAndValidate(data)
                throw NSError(domain: "ConfigurationBackupRegression", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected rejection for \(label)"])
            } catch let error as ConfigurationBackupError {
                try require(verify(error), "Unexpected error \(error) for \(label)")
            }
        }

        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"agentAvatar":"custom"}}"#.utf8), "missing avatar") {
            $0 == .invalidValue("preferences.agentAvatar")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"customAgentAvatar":"YmFk"}}"#.utf8), "invalid avatar PNG") {
            $0 == .malformedJSON
        }
        try assertRejects(Data(), "empty file") { $0 == .emptyFile }
        try assertRejects(Data(repeating: 0x20, count: AskyConfigurationBackup.maxImportFileBytes + 1), "oversized file") {
            if case .fileTooLarge = $0 { return true }; return false
        }
        try assertRejects(Data("{corrupted".utf8), "corrupted JSON") { $0 == .malformedJSON }
        try assertRejects(Data("[]".utf8), "non-object root") { $0 == .malformedJSON }
        try assertRejects(Data(#"{"appSettings":{},"preferences":{}}"#.utf8), "missing schemaVersion") {
            $0 == .missingRequiredField("schemaVersion")
        }
        try assertRejects(Data(#"{"schemaVersion":true,"appSettings":{},"preferences":{}}"#.utf8), "boolean schemaVersion") {
            $0 == .missingRequiredField("schemaVersion")
        }
        try assertRejects(Data(#"{"schemaVersion":0,"appSettings":{},"preferences":{}}"#.utf8), "zero schemaVersion") {
            $0 == .invalidSchemaVersion(0)
        }
        try assertRejects(Data(#"{"schemaVersion":99,"appSettings":{},"preferences":{}}"#.utf8), "future schemaVersion") {
            $0 == .unsupportedSchemaVersion(found: 99, supported: 2)
        }
        try assertRejects(Data(#"{"schemaVersion":1,"preferences":{}}"#.utf8), "missing appSettings") {
            $0 == .missingRequiredField("appSettings")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{}}"#.utf8), "missing preferences") {
            $0 == .missingRequiredField("preferences")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"pluginHotKeys":{"sample/test":{"code":999,"modifiers":0,"label":"bad"}}}}"#.utf8), "invalid plugin shortcut") {
            $0 == .invalidValue("preferences.pluginHotKeys")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"appearance":"neon"}}"#.utf8), "invalid appearance") {
            $0 == .invalidValue("preferences.appearance")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{"fileScopes":["/tmp/../etc/passwd"]},"preferences":{}}"#.utf8), "path traversal") {
            $0 == .invalidValue("appSettings.fileScopes")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"quicklinks":[{"name":"BadIcon","template":"https://example.org","iconSymbol":"unknown"}]}}"#.utf8), "unknown quicklink icon") {
            $0 == .invalidValue("preferences.quicklinks.iconSymbol")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"quicklinks":[{"name":"Bad","template":"javascript:alert(1)"}]}}"#.utf8), "blocked quicklink scheme") {
            $0 == .invalidValue("preferences.quicklinks.template")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"quicklinks":[{"name":"BadSpace","template":" javascript:alert(1)"}]}}"#.utf8), "leading-space blocked quicklink scheme") {
            $0 == .invalidValue("preferences.quicklinks.template")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"quicklinks":[{"name":"BadCred","template":"https://user:pass@example.com/search?q={query}"}]}}"#.utf8), "quicklink embedded credentials") {
            $0 == .invalidValue("preferences.quicklinks.template")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"quicklinks":[{"name":"BadPath","template":"/tmp/../etc/passwd"}]}}"#.utf8), "quicklink path traversal") {
            $0 == .invalidValue("preferences.quicklinks.template")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{"windowRooms":[{"id":"33333333-3333-3333-3333-333333333333","name":"Room","iconSymbol":"rectangle.3.group","items":[{"bundleIdentifier":"com.apple.Terminal","applicationName":"Terminal","applicationPath":"/Applications/../../tmp/evil.app"}]}]}}"#.utf8), "windowRoom applicationPath traversal") {
            $0 == .invalidValue("preferences.windowRooms.items.applicationPath")
        }
        let oversizedDisabled = Array(repeating: "x", count: 520).joined()
        try assertRejects(Data("{\"schemaVersion\":1,\"appSettings\":{},\"preferences\":{\"disabledBuiltInCommands\":[\"\(oversizedDisabled)\"]}}".utf8), "overlong disabled command ID") {
            $0 == .invalidValue("preferences.disabledBuiltInCommands")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{},"modelProfiles":{"profiles":[{"id":"p1","provider":"openai","baseURL":"https://user:pass@api.openai.com/v1","modelName":"gpt-4"}]}}"#.utf8), "model baseURL credentials") {
            $0 == .invalidValue("modelProfiles.baseURL")
        }
        try assertRejects(Data(#"{"schemaVersion":1,"appSettings":{},"preferences":{},"modelProfiles":{"profiles":[],"activeID":"missing"}}"#.utf8), "dangling activeID") {
            $0 == .invalidValue("modelProfiles.activeID")
        }
        try require(minimalApp.settings == snapshotSettingsBeforeErrors && minimalApp.preferences == snapshotPrefsBeforeErrors,
                    "rejected files must leave existing configuration untouched")

        var badClient = legacy
        let badApp = ["name": customClient.name, "id": customClient.id, "appPath": "/tmp/../Example.app"]
        badClient["mcpApplications"] = [badApp]
        try assertRejects(JSONSerialization.data(withJSONObject: badClient), "MCP parent traversal") {
            $0 == .invalidValue("mcpApplications.appPath")
        }
        badClient["mcpApplications"] = Array(repeating: ["name": customClient.name, "id": customClient.id], count: 2)
        try assertRejects(JSONSerialization.data(withJSONObject: badClient), "duplicate MCP ID") {
            $0 == .invalidValue("mcpApplications")
        }
        let localClient = MCPInstance(id: customClient.id, name: "Local", enabled: true, sources: [.notepad])
        let localClients = MCPInstanceStore(mergeApp.store)
        try localClients.save(localClient, credentialHash: "keep-local")
        try ConfigurationBackupService.applyImport(preview.backup, mode: .replace, into: mergeApp, selection: [.mcp])
        try require(localClients.instance(credentialHash: "keep-local")?.name == "Local", "MCP identity overwritten")

        // 8. Atomic rollback when SQLite commit fails.
        minimalApp.webSearchBrowserID = "org.example.Before"
        do {
            _ = try ConfigurationBackupService.applyImport(preview.backup, mode: .replace, into: minimalApp) {
                throw SimulatedCommitError()
            }
            throw NSError(domain: "ConfigurationBackupRegression", code: 3, userInfo: [NSLocalizedDescriptionKey: "Expected commit failure"])
        } catch let error as ConfigurationBackupError {
            guard case .persistenceFailed = error else {
                throw NSError(domain: "ConfigurationBackupRegression", code: 4, userInfo: [NSLocalizedDescriptionKey: "Unexpected error \(error)"])
            }
        }
        try require(minimalApp.settings == snapshotSettingsBeforeErrors && minimalApp.preferences == snapshotPrefsBeforeErrors,
                    "failed commit must leave in-memory state rolled back")
        let reopenedAfterRollback = try AppModel(root: minimalRoot)
        try require(reopenedAfterRollback.settings == snapshotSettingsBeforeErrors && reopenedAfterRollback.preferences == snapshotPrefsBeforeErrors,
                    "failed commit must leave SQLite state rolled back")

        try require(reopenedAfterRollback.webSearchBrowserID == "org.example.Before" &&
                    MCPInstanceStore(reopenedAfterRollback.store).all().isEmpty &&
                    reopenedAfterRollback.scriptCommands.isEmpty, "application selections or scripts survived rollback")

        // 9. Every partial file contains only its own fields and can be restored in isolation.
        let partialApp = try AppModel(root: baseTemp.appendingPathComponent("partial"))
        partialApp.settings.chromeBookmarkFolderAccess = localBookmarkSentinel
        partialApp.preferences.appearance = "light"
        partialApp.upsertSnippet(Snippet(id: "keep", name: "Local", content: "Keep"))
        var projectedSettings = Set<String>()
        var projectedPreferences = Set<String>()
        for section in BackupSection.allCases {
            let data = try ConfigurationBackupService.exportData(from: sourceApp, sections: [section])
            let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let settings = root["appSettings"] as! [String: Any]
            let preferences = root["preferences"] as! [String: Any]
            try require(root["schemaVersion"] as? Int == 2, "selective backups need a new schema")
            try require(Set(settings.keys).isSubset(of: section.settingsKeys), "settings leakage in \(section)")
            try require(Set(preferences.keys).isSubset(of: section.preferenceKeys), "preferences leakage in \(section)")
            try require((root["mcpApplications"] != nil) == (section == .mcp), "MCP application leakage")
            try require((root["webSearchBrowserID"] != nil) == (section == .commands), "browser selection leakage")
            try require((root["scriptCommands"] != nil) == (section == .scriptCommands), "script leakage")
            try require((root["snippets"] != nil) == (section == .snippets), "snippet leakage")
            try require((root["aiCapabilities"] != nil) == (section == .agent), "skill settings leakage")
            try require((root["modelProfiles"] != nil) == (section == .models), "model leakage")
            try require(projectedSettings.isDisjoint(with: section.settingsKeys) &&
                        projectedPreferences.isDisjoint(with: section.preferenceKeys), "overlapping field ownership")
            projectedSettings.formUnion(section.settingsKeys)
            projectedPreferences.formUnion(section.preferenceKeys)
            let partial = try ConfigurationBackupService.previewImport(from: data, sourceFileName: "partial.json", currentApp: partialApp)
            try require(partial.summaryItems.map(\.id) == [section], "preview must show only included sections")
            try require(section == .general || !partial.languageWillChange, "unexpected language warning")
            if section == .quicklinks {
                do {
                    try ConfigurationBackupService.applyImport(partial.backup, mode: .replace, into: partialApp, selection: [.models])
                    throw SimulatedCommitError()
                } catch ConfigurationBackupError.invalidValue("sections") {}

                var broken = root
                broken["preferences"] = [:]
                try assertRejects(JSONSerialization.data(withJSONObject: broken), "missing selected array") {
                    $0 == .missingRequiredField("preferences.quicklinks")
                }
                broken["sections"] = []
                try assertRejects(JSONSerialization.data(withJSONObject: broken), "empty selection") { _ in true }
            }
            let before = try ConfigurationBackupService.exportData(from: partialApp, exportedAt: fixedDate)
            try ConfigurationBackupService.applyImport(partial.backup, mode: .replace, into: partialApp)
            if section == .calculator {
                try require(partialApp.settings.calculatorHistoryRetention == .ninetyDays, "calculator section must restore retention")
            }
            let old = try ConfigurationBackupCodec.decodeAndValidate(before)
            let after = ConfigurationBackupService.makeBackup(from: partialApp, exportedAt: fixedDate)
            for other in BackupSection.allCases where other != section {
                let left = try ConfigurationBackupCodec.encode(old, sections: [other])
                let right = try ConfigurationBackupCodec.encode(after, sections: [other])
                let lhs = try ConfigurationBackupCodec.decodeAndValidate(left)
                let rhs = try ConfigurationBackupCodec.decodeAndValidate(right)
                try require(lhs == rhs, "restoring \(section) changed \(other)")
            }
            print("SECTION \(section.rawValue) settings=\(section.settingsKeys.sorted()) preferences=\(section.preferenceKeys.sorted())")
        }
        try verifyNewFields(partialApp)
        // Synthesized CodingKeys mirror stored property names, including nil optionals omitted by JSONEncoder.
        func checkCoverage(_ value: Any, keys: Set<String>, machineBoundKeys: Set<String>) throws {
            let stored = Set(Mirror(reflecting: value).children.compactMap(\.label))
            try require(keys.isDisjoint(with: machineBoundKeys) && stored == keys.union(machineBoundKeys),
                        "backup field ownership mismatch: \(stored.symmetricDifference(keys.union(machineBoundKeys)))")
        }
        try checkCoverage(AppSettings(), keys: projectedSettings,
                          machineBoundKeys: ["chromeBookmarkFolderAccess", "mcpEnabled", "mcpCapabilities"])
        try checkCoverage(SettingsPreferences(), keys: projectedPreferences, machineBoundKeys: ["hasInitializedLoginItem"])
        try require(partialApp.preferences.pluginHotKeys == srcPrefs.pluginHotKeys, "v2 commands lost plugin bindings")
        let full = try JSONSerialization.jsonObject(with: exportedData) as! [String: Any]
        try require(Set((full["appSettings"] as! [String: Any]).keys).isSubset(of: projectedSettings), "unassigned settings")
        try require(Set((full["preferences"] as! [String: Any]).keys).subtracting(["hasInitializedLoginItem"])
            .isSubset(of: projectedPreferences), "unassigned preferences")
        try require(partialApp.settings.chromeBookmarkFolderAccess == localBookmarkSentinel, "local access changed")
        try require(partialApp.preferences.quicklinks == srcPrefs.quicklinks, "partial quicklinks mismatch")
        // The store stamps updatedAt with fractional seconds. The portable ISO 8601 file has second precision.
        try require(partialApp.snippets == preview.backup.snippets, "partial snippets mismatch")
        try require(partialApp.preferences.appearance == "dark", "partial appearance mismatch")
        try require(partialApp.settings.fileScopes == srcSettings.fileScopes, "partial search scopes mismatch")
        try require(partialApp.settings.terminalKeyword == srcSettings.terminalKeyword, "partial terminal mismatch")
        try require(partialApp.settings.clipboardExcludedApps == srcSettings.clipboardExcludedApps, "partial clipboard mismatch")
        try require(partialApp.settings.agentCustomInstructions == srcSettings.agentCustomInstructions, "partial agent mismatch")
        try require(partialApp.settings.agentReplyNotifications == true, "partial agent notifications mismatch")
        try require(partialApp.preferences.windowRooms == srcPrefs.windowRooms, "partial rooms mismatch")
        try require(partialApp.preferences.defaultCurrencyCode == srcPrefs.defaultCurrencyCode, "partial currency mismatch")
        try require(partialApp.preferences.aliases == srcPrefs.aliases, "partial aliases mismatch")
        try require(partialApp.settings.enabledSources == srcSettings.enabledSources, "partial sources mismatch")
        try require(partialApp.modelProfileCatalog.activeID == "prof-openai", "partial active profile mismatch")
        partialApp.preferences.appearance = "light"
        partialApp.preferences.quicklinks = [localQuicklink]
        try ConfigurationBackupService.applyImport(preview.backup, mode: .merge, into: partialApp, selection: [.quicklinks])
        try require(partialApp.preferences.appearance == "light" && partialApp.preferences.quicklinks.count == 2,
                    "selective merge must preserve other categories")
        try ConfigurationBackupService.applyImport(preview.backup, mode: .replace, into: partialApp, selection: [.quicklinks])
        try require(partialApp.preferences.appearance == "light" && partialApp.preferences.quicklinks == srcPrefs.quicklinks,
                    "selective restore from a full v1 file must preserve other categories")
        var withBindings = preview.backup
        for (index, slot) in optionalSlots.enumerated() {
            withBindings.preferences[keyPath: slot] = .init(code: UInt32(index), modifiers: 6912, label: "Key \(index)")
        }
        let bindingData = try ConfigurationBackupCodec.encode(withBindings, sections: [.general, .commands, .windows, .snippets])
        let bindingBackup = try ConfigurationBackupCodec.decodeAndValidate(bindingData)
        for mode in [ConfigurationImportMode.replace, .merge] {
            for slot in optionalSlots { partialApp.preferences[keyPath: slot] = localKey }
            try ConfigurationBackupService.applyImport(bindingBackup, mode: mode, into: partialApp)
            try require(optionalSlots.allSatisfy {
                partialApp.preferences[keyPath: $0] == withBindings.preferences[keyPath: $0]
            }, "selective import must prefer incoming optional shortcuts")
        }
        var oldV2 = try JSONSerialization.jsonObject(with: bindingData) as! [String: Any]
        var oldFields = oldV2["preferences"] as! [String: Any]
        oldFields.removeValue(forKey: "pluginHotKeys")
        oldV2["preferences"] = oldFields
        let oldBackup = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: oldV2))
        try ConfigurationBackupService.applyImport(oldBackup, mode: .merge, into: partialApp)
        try require(partialApp.preferences.pluginHotKeys == srcPrefs.pluginHotKeys, "older v2 merge discarded plugin shortcuts")

        // The AI section carries the normalized image, including when a built-in preset is active.
        let artwork = NSImage(named: AgentAvatar.warmCreamCat.assetName)!
        let png = NSBitmapImageRep(data: artwork.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        let custom = try AgentAvatarImage(importing: png)
        sourceApp.agentAvatar = AgentAvatarSelection(rawValue: AgentAvatarSelection.customID, custom: custom)
        let avatarData = try ConfigurationBackupService.exportData(from: sourceApp, sections: [.agent])
        let avatarBackup = try ConfigurationBackupCodec.decodeAndValidate(avatarData)
        try ConfigurationBackupService.applyImport(avatarBackup, mode: .replace, into: partialApp)
        try require(partialApp.agentAvatar == sourceApp.agentAvatar && partialApp.agentAvatar.preset == nil,
                    "custom avatar must survive selective restore")
        partialApp.agentAvatar.select(.chubbyAstronaut)
        let reopened = try AppModel(root: baseTemp.appendingPathComponent("partial", isDirectory: true))
        try require(reopened.agentAvatar.preset == .chubbyAstronaut && reopened.agentAvatar.custom == custom,
                    "changing presets must retain the custom image across restarts")
        await reopened.shutdown()
        await partialApp.shutdown()

        // 10. SettingsSearchIndex discovers the Configuration Backup section.
        let zhSearch = SettingsSearchIndex.search("导出配置", app: reopenedTarget)
        try require(zhSearch.contains { $0.id == "general-backup" }, "Chinese search must find general-backup")
        let enSearch = SettingsSearchIndex.search("backup", app: reopenedTarget)
        try require(enSearch.contains { $0.id == "general-backup" }, "English search must find general-backup")

        await sourceApp.shutdown()
        await targetApp.shutdown()
        await reopenedTarget.shutdown()
        await mergeApp.shutdown()
        await minimalApp.shutdown()
        await reopenedAfterRollback.shutdown()
    }
}
