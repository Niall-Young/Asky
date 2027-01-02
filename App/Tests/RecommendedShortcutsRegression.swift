import AppKit
import LocalStore
import SwiftUI
import ToolService

extension LocalShortcutsRegression {
    private static func checkPreferenceProtection(root: URL) throws {
        let store = try LocalStore(root: root.appending(path: "preference-protection"))
        let key = SettingsPreferences.key
        store.setSetting("migration.builtInFeatures.v2", "1")
        let unreadable = #"{"hotKeyCode":49,"hotKeyModifiers":256,"hotKeyLabel":"⌘ Space","windowCycleMode":"future"}"#
        store.setSetting(key, unreadable)
        do {
            _ = try AppModel(root: store.root)
            preconditionFailure("An unreadable preference row must not become fresh defaults")
        } catch is DecodingError {}
        precondition(store.setting(key) == unreadable)

        var configured = SettingsPreferences()
        GlobalHotKeySlot.launcher.write(.init(code: 49, modifiers: 256, label: "⌘ Space"), into: &configured)
        configured.windowCycleMode = .largerFirst
        store.setCodableSetting(key, configured)
        let app = try AppModel(root: store.root)
        let before = store.setting(key)
        let olderProcess = try LocalStore(root: store.root)
        olderProcess.setSetting(key, #"{"hotKeyCode":49,"hotKeyModifiers":2048,"hotKeyLabel":"⌥ Space","hasInitializedLoginItem":true}"#)
        precondition(store.setting(key) == before)
        try app.initializeLaunchAtLogin(register: {})
        let reopened = try AppModel(root: store.root)
        precondition(reopened.preferences.launcherHotKey == configured.launcherHotKey)
        precondition(reopened.preferences.hasInitializedLoginItem)
        precondition(HotKeyManager.bindings(in: reopened.preferences)[.global(.launcher)] == configured.launcherHotKey)
        print("PASS unreadable preferences, downgrade protection, login initialization and launcher binding")
    }

    static func checkRecommendedShortcuts() async throws {
        precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        precondition(LocalStore.hasIsolatedHome)
        try checkPreferenceProtection(root: root)
        for (global, local) in [(false, true), (true, false), (false, false)] {
            do {
                try HotKey.validateDoubleTapMonitors(global: global, local: local)
                preconditionFailure("A missing monitor must not count as a registration")
            } catch HotKey.Failure.monitorUnavailable {}
        }
        try HotKey.validateDoubleTapMonitors(global: true, local: true)
        let fresh = root.appending(path: "fresh")
        let app = try AppModel(root: fresh)
        let coordinator = app.shortcutCoordinator
        precondition(app.keychain.isIsolated)
        let initial = app.preferences
        precondition(initial == SettingsPreferences() && !app.shortcutBannerDismissed)
        precondition(HotKeyManager.bindings(in: initial) == [.global(.launcher): GlobalHotKeySlot.launcher.defaultShortcut])
        let reopened = try AppModel(root: fresh)
        precondition(reopened.preferences == initial && !reopened.shortcutBannerDismissed)
        let plan = RecommendedShortcuts(in: initial)
        precondition(plan.changes.count == 5 && !plan.isApplied && !plan.needsConfirmation)
        precondition(Set(plan.changes.map { $0.recommended.label }) == ["⌃⇧ W", "⌃⇧ C", "⌃⇧ A", "⌃⇧ Space", "⌥ N"])
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        precondition(RecommendedShortcuts(in: legacy).isApplied)
        for marker in ["migration.builtInFeatures.v1", "migration.builtInFeatures.v2", AppSettings.key] {
            let store = try LocalStore(root: root.appending(path: marker))
            store.setSetting(marker, marker == AppSettings.key ? "{}" : "1")
            let upgraded = try AppModel(root: store.root)
            precondition(upgraded.shortcutBannerDismissed && RecommendedShortcuts(in: upgraded.preferences).isApplied)
        }

        let custom = LauncherActionShortcut(code: 38, modifiers: 6144, label: "⌃⌥ J")
        var prior = legacy
        GlobalHotKeySlot.clipboard.write(custom, into: &prior)
        GlobalHotKeySlot.windowSearch.write(.unassignedGlobal, into: &prior)
        prior.notepadHotKey = nil
        prior.searchCommandHotKeys = ["screenshotArea": .init(code: 4, modifiers: 6144, label: "⌃⌥ H")]
        let store = try LocalStore(root: root.appending(path: "configured"))
        store.setSetting("migration.builtInFeatures.v2", "1")
        store.setCodableSetting(SettingsPreferences.key, prior)
        let original = store.setting(SettingsPreferences.key)
        let upgraded = try AppModel(root: store.root)
        precondition(upgraded.preferences == prior && store.setting(SettingsPreferences.key) == original)
        precondition(upgraded.shortcutBannerDismissed)
        try checkManualDismissal(root: root, custom: custom)

        GlobalHotKeySlot.launcher.write(custom, into: &app.preferences)
        app.preferences.searchCommandHotKeys = prior.searchCommandHotKeys
        let revision = app.store.settingsRevision
        precondition(coordinator.applyRecommendedShortcuts() == .applied)
        precondition(app.store.settingsRevision == revision + 1)
        let applied = app.preferences
        precondition(applied.launcherHotKey == custom && applied.searchCommandHotKeys == prior.searchCommandHotKeys)
        precondition(!applied.notepadEnabled && applied.notepadHotKey == .defaultNotepad)
        precondition(RecommendedShortcuts(in: applied).isApplied)
        let saved = try AppModel(root: fresh)
        precondition(saved.preferences == applied)
        for change in plan.changes {
            let key = change.recommended
            precondition(ShortcutCoordinator.conflictingTitle(in: applied, for: change.target,
                                                             code: key.code, modifiers: key.modifiers) == nil)
        }
        app.preferences.notepadEnabled = true
        precondition(HotKeyManager.bindings(in: coordinator.activePreferences)[.panel(.notepad)] == .defaultNotepad)
        for slot in RecommendedShortcuts.globalSlots {
            coordinator.clearGlobal(slot)
            precondition(!RecommendedShortcuts(in: app.preferences).isApplied)
            precondition(coordinator.applyRecommendedShortcuts() == .applied)
        }
        coordinator.clearPanelHotKey(.notepad)
        precondition(!RecommendedShortcuts(in: app.preferences).isApplied)
        precondition(coordinator.applyRecommendedShortcuts() == .applied)
        app.preferences.clipboardHotKeyLabel = "Control Shift C"
        precondition(RecommendedShortcuts(in: app.preferences).isApplied)

        app.preferences = prior
        guard case .confirm(let pending) = coordinator.applyRecommendedShortcuts() else {
            preconditionFailure("Do not overwrite a custom binding without confirmation")
        }
        precondition(app.preferences == prior)
        coordinator.clearGlobal(.agent)
        let edited = app.preferences
        guard case .rejected = coordinator.applyRecommendedShortcuts(confirming: pending) else {
            preconditionFailure("Stale confirmation must not commit")
        }
        precondition(app.preferences == edited)
        app.preferences = initial
        GlobalHotKeySlot.launcher.write(GlobalHotKeySlot.agent.defaultShortcut, into: &app.preferences)
        let collision = app.preferences
        guard case .rejected = coordinator.applyRecommendedShortcuts() else { preconditionFailure("Launcher collision") }
        precondition(app.preferences == collision)
        app.preferences = initial
        app.onAgentHotKeyChange = { _, _ in false }
        guard case .rejected = coordinator.applyRecommendedShortcuts() else { preconditionFailure("Unavailable key") }
        precondition(app.preferences == initial)
        app.onAgentHotKeyChange = nil
        app.preferences.snippetsHotKey = GlobalHotKeySlot.clipboard.defaultShortcut
        let occupied = app.preferences
        guard case .rejected = coordinator.applyRecommendedShortcuts() else { preconditionFailure("Snippet collision") }
        precondition(app.preferences == occupied)
        app.preferences.snippetsEnabled = false
        precondition(coordinator.applyRecommendedShortcuts() == .applied)
        precondition(!app.preferences.snippetsEnabled && app.preferences.snippetsHotKey == occupied.snippetsHotKey)
        try await checkShortcutBanner(root: root, legacy: upgraded, custom: custom)
        precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        print("PASS preset, upgrade, persistence, conflicts, confirmation, isActive=false, Keychain.systemOperationCount=0")
    }

    private static func checkManualDismissal(root: URL, custom: LauncherActionShortcut) throws {
        let edits: [(String, (AppModel) -> Void)] = [
            ("launcher", { $0.shortcutCoordinator.clearGlobal(.launcher) }),
            ("local", { $0.shortcutCoordinator.clearLocal(.copyPath) }),
            ("module", { $0.preferences.snippetHotKeys["sample"] = custom }),
            ("quickAction", { $0.preferences.quickActions.actions[0].shortcut = custom }),
            ("app", { $0.preferences.setApplicationHotKey(custom, forPath: "/Applications/Example.app") }),
            ("plugin", { $0.preferences.pluginHotKeys["example/action"] = custom })
        ]
        for (name, edit) in edits {
            let path = root.appending(path: name)
            let app = try AppModel(root: path)
            app.preferences.quickActions.actions[0].enabled.toggle()
            app.preferences.windowRooms.append(WindowRoom(name: "Room"))
            app.preferences.aliases.append(LauncherAlias(alias: "qa", kind: "shortcut", target: "Test"))
            app.preferences.voiceInputEnabled.toggle()
            let launcher = app.preferences.launcherHotKey
            guard case .rejected = app.shortcutCoordinator.applyGlobal(.agent, code: launcher.code,
                modifiers: launcher.modifiers, label: launcher.label) else { preconditionFailure("Expected collision") }
            precondition(!app.shortcutBannerDismissed)
            edit(app)
            precondition(app.shortcutBannerDismissed && app.store.setting(SettingsPreferences.shortcutBannerDismissedKey) == "1", name)
            let reopened = try AppModel(root: path)
            precondition(reopened.shortcutBannerDismissed, name)
        }
        print("PASS manual edits persist, rejected shortcuts and non-binding edits leave banner eligible")
    }

    private static func checkShortcutBanner(root: URL, legacy: AppModel, custom: LauncherActionShortcut) async throws {
        let size = CGSize(width: SettingsMetrics.detailMinimumWidth, height: SettingsMetrics.windowInitialSize.height)
        for language in ["zh-Hans", "zh-Hant", "en", "ja", "ko", "es", "fr", "pt"] {
            let bundle = Bundle(url: Bundle.main.url(forResource: language, withExtension: "lproj")!)!
            func width(_ key: String, _ token: DSTypography.Token) -> CGFloat {
                ceil((L10n.text(key, bundle: bundle) as NSString).size(withAttributes: [.font: token.font]).width)
            }
            let button = width("一键应用", .button) + 2 * DSSpacing.lg
            let copy = max(width("一键应用推荐快捷键", .bannerTitle), width("为五项常用功能设置快捷键，省去逐条录制", .caption))
            let available = size.width - 2 * DSSpacing.lg - 3 * DSSpacing.sm - 84 - DSSpacing.md - DSSpacing.xl - button
            precondition(copy <= available, "Truncated banner for \(language): \(copy) > \(available)")
        }
        print("PASS single-line banner labels in 8 locales")
        for appearance in ["light", "dark"] {
            let button = "apply-recommended-shortcuts"
            let app = try AppModel(root: root.appending(path: appearance))
            let router = app.settingsRouter
            router.selectTab(.shortcuts)
            let window = SettingsEditingWindow(contentRect: CGRect(origin: .zero, size: size),
                                               styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let presenter = AppDialogPresenter.shared
            presenter.offscreenOwner = window
            defer { presenter.offscreenOwner = nil; DSSettingsMeasurement.record = nil; window.close() }
            let dark = appearance == "dark"
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            var cards = [CGRect]()
            var thumbnail = CGRect.zero, copy = CGRect.zero
            DSSettingsMeasurement.record = { role, frame in
                if role == "card" && frame.width > 0 { cards.append(frame) }
                if role == "shortcut-banner-thumbnail" { thumbnail = frame }
                if role == "shortcut-banner-copy" { copy = frame }
            }
            let probe = DSActionProbe()
            func mount(_ app: AppModel) {
                let view = ShortcutsSettingsView(app: app)
                    .frame(width: size.width, height: size.height)
                    .background(SolidWindowPalette.settingsWindowBackground(dark ? .dark : .light))
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.displayScale, 2)
                    .environment(\.dsActionProbe, probe)
                    .environment(app.settingsToast)
                let host = NSHostingView(rootView: view)
                host.wantsLayer = true
                window.contentView = host
            }
            func settle() async throws {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(420))
                window.contentView?.layoutSubtreeIfNeeded()
                precondition(!NSApp.isActive && !window.isVisible && Keychain.systemOperationCount == 0)
            }
            mount(legacy)
            try await settle()
            precondition(probe.actions[button] == nil && probe.mounts[button] == nil)
            mount(app)
            try await settle()
            func save(_ image: NSBitmapImageRep, _ state: String) throws {
                guard let path = ProcessInfo.processInfo.environment["ASKY_SHORTCUT_IMAGES"] else { return }
                let url = URL(filePath: path).appending(path: "shortcuts-banner-\(state)-\(appearance)@2x.png")
                try image.representation(using: .png, properties: [:])!.write(to: url)
            }
            let preview = try OffscreenWindowRenderer.capture(window)
            try save(preview, "preview")
            guard let banner = cards.last(where: { $0.height == 66 }),
                  let next = cards.last(where: { $0.height == 92 }) else { fatalError("Missing cards \(cards)") }
            precondition(banner.minX == 16 && size.width - banner.maxX == 16 &&
                         next.minX == banner.minX && next.maxX == banner.maxX, "\(cards)")
            let action = probe.frames[button]!
            let label = (L10n.text("一键应用") as NSString).size(withAttributes: [.font: DSTypography.Token.button.font])
            precondition(action.height == 32 && DSButton.Style.banner.radius == 8 &&
                         abs(action.width - label.width - 32) <= 1 && action.midY == thumbnail.midY,
                         "Banner action \(action), label \(label), thumbnail \(thumbnail)")
            precondition(thumbnail.minX - banner.minX == 8 && thumbnail.minY - banner.minY == 8 &&
                         banner.maxY - thumbnail.maxY == 8 && copy.width > 0 && action.minX - copy.maxX >= 20)
            // Sample inside the leading padding so translated labels cannot affect the gradient check.
            func gray(_ y: CGFloat) -> CGFloat {
                let pixel = preview.colorAt(x: Int((action.minX + 7) * 2), y: Int(y * 2))!.usingColorSpace(.sRGB)!
                precondition(abs(pixel.redComponent - pixel.blueComponent) < 0.025)
                return pixel.greenComponent
            }
            let top = gray(action.minY + 3), middle = gray(action.midY), bottom = gray(action.maxY - 3)
            precondition(top < middle && middle < bottom, "Expected dark to light: \(top), \(middle), \(bottom)")
            print("PASS \(appearance) banner delta X = 0 pt, inset 8 pt, gap \(action.minX - copy.maxX) pt, action \(action), gray \(top) to \(bottom)")
            // A separate visit exercises immediate application with no existing assignments.
            let fresh = try AppModel(root: root.appending(path: appearance + "-apply"))
            mount(fresh)
            try await settle()
            let revision = fresh.store.settingsRevision
            probe.actions[button]!()
            try await settle()
            precondition(fresh.store.settingsRevision == revision + 1)
            precondition(RecommendedShortcuts(in: fresh.preferences).isApplied && fresh.settingsToast.current?.kind == .success)
            precondition(probe.actions[button] == nil && cards.last(where: { $0.height == 92 })?.minY == banner.minY,
                         "Applied banner should leave no gap: \(cards.suffix(6))")
            try save(OffscreenWindowRenderer.capture(window), "applied")

            func simulateApply(_ app: AppModel) async throws {
                let router = app.settingsRouter
                app.settingsToast.dismiss()
                let before = app.preferences
                let raw = app.store.setting(SettingsPreferences.key)
                let revision = app.store.settingsRevision
                router.shortcutBannerPreview = .active
                try await settle()
                probe.actions[button]!()
                try await settle()
                precondition(probe.actions[button] == nil && router.shortcutBannerPreview == .completed)
                precondition(app.settingsToast.current?.kind == .success &&
                             app.settingsToast.current?.message == L10n.text("已应用推荐快捷键"))
                precondition(app.preferences == before && app.store.settingsRevision == revision &&
                             app.store.setting(SettingsPreferences.key) == raw)
                app.settingsToast.dismiss()
            }
            mount(fresh)
            try await settle()
            precondition(probe.actions[button] == nil)
            try await simulateApply(fresh)

            mount(app)
            try await settle()
            let before = cards.last { $0.height == 92 }
            precondition(before == next && probe.actions[button] != nil)
            func voiceRecorder() -> HotKeyRecorderField {
                func find(_ view: NSView) -> HotKeyRecorderField? {
                    if let field = view as? HotKeyRecorderField,
                       field.label == app.preferences.voiceInputHotKey.label { return field }
                    for child in view.subviews {
                        if let field = find(child) { return field }
                    }
                    return nil
                }
                return find(window.contentView!)!
            }
            func recorderY() -> CGFloat {
                let field = voiceRecorder()
                return field.convert(field.bounds, to: window.contentView).midY
            }
            let originalY = recorderY()
            func record() {
                precondition(voiceRecorder().apply(custom.code, custom.modifiers, custom.label) == .accepted)
            }
            record()
            precondition(app.shortcutBannerDismissed && app.store.setting(SettingsPreferences.shortcutBannerDismissedKey) == "1")
            try await settle()
            precondition(probe.actions[button] != nil && recorderY() == originalY && cards.last(where: { $0.height == 92 }) == before)
            voiceRecorder().onClear?()
            try await settle()
            precondition(probe.actions[button] != nil && recorderY() == originalY && cards.last(where: { $0.height == 92 }) == before)
            let reopened = try AppModel(root: app.store.root)
            precondition(reopened.shortcutBannerDismissed && reopened.preferences == SettingsPreferences())
            record()
            try await settle()
            for index in [1, 0] {
                probe.actions[button]!()
                try await settle()
                guard let dialog = presenter.activeOverlay(in: window), dialog.buttonCount == 2,
                      let action = dialog.button(at: index) else { fatalError("Missing shortcut confirmation") }
                precondition(app.preferences.voiceInputHotKey == custom && app.settingsToast.current == nil)
                let card = dialog.cardBox.view!
                // SwiftUI can still be applying the entry scale after the first layout pass.
                let deadline = ContinuousClock.now + .seconds(2)
                while abs(card.convert(card.bounds, to: nil).width - card.bounds.width) > 0.1,
                      ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                    window.contentView?.layoutSubtreeIfNeeded()
                }
                let frame = card.convert(card.bounds, to: nil)
                precondition(abs(frame.width - DSSizing.alertWidth) <= 0.5 && abs(frame.midX - size.width / 2) <= 1,
                             "Dialog frame \(frame), bounds \(card.bounds), window \(window.frame)")
                action.performClick(nil)
                try await settle()
                precondition(presenter.activeOverlay(in: window) == nil)
                if index == 1 {
                    precondition(app.preferences.voiceInputHotKey == custom && app.settingsToast.current == nil)
                } else {
                    precondition(RecommendedShortcuts(in: app.preferences).isApplied && app.settingsToast.current?.kind == .success)
                    // The confirmation closes before the banner starts its own transition.
                    try await settle()
                    precondition(probe.actions[button] == nil, "Banner still mounted after confirming")
                }
            }
            mount(reopened)
            try await settle()
            precondition(probe.actions[button] == nil && cards.last(where: { $0.height == 92 })?.minY == banner.minY)
            try await simulateApply(reopened)
            print("PASS \(appearance) manual record/clear delta Y = 0 pt, hidden on re-entry, preview leaves disk unchanged")
        }
    }
}
