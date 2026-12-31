import AppKit
import Carbon.HIToolbox
import Contracts
import CloudSync
import LocalStore
import Metal
import ScreenCaptureKit
import SwiftUI
import Theme
import ToolService
import os

private final class AudioFixture: VoiceRecording, Sendable {
    struct State: Sendable {
        var receive: (@Sendable (VoiceAudioEvent) -> Void)?
        var capturing = false
        var stopped = 0
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let snapshot = VoiceEnvelopeSample(rms: 0.78, bands: SIMD8(0.32, 0.86, 0.63, 0.94, 0.45, 0, 0, 0))
    func start(_ receive: @escaping @Sendable (VoiceAudioEvent) -> Void) {
        state.withLock { $0.receive = receive; $0.capturing = true }
        receive(.ready)
    }
    func emit(_ event: VoiceAudioEvent) { state.withLock { $0.receive }?(event) }
    func endAudio() { state.withLock { $0.capturing = false } }
    func teardown() {
        state.withLock { $0.receive = nil; $0.capturing = false; $0.stopped += 1 }
    }
}

@MainActor private final class PresentationFixture: VoicePresentation {
    var monitoring = false
    var listening = false
    func begin(_ controller: VoiceInputController) { monitoring = true }
    func showListening(_ controller: VoiceInputController) { listening = true }
    func hide() { listening = false }
    func teardown() { monitoring = false; listening = false }
}

@main @MainActor
enum VoiceInputRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(Keychain().isIsolated)
        try await shortcuts()
        try await recognitionSettings()
        try await modelControls()
        try await externalLifecycle()
        try await permissions()
        gesturesAndEnvelope()
        dictation()
        try await lifecycle()
        try await composerLifecycle()
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        precondition(Keychain.systemOperationCount == 0)
        print("Voice shortcuts, envelope, dictation, authorization, teardown and offscreen rendering passed")
    }

    static func shortcuts() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        precondition(legacy.voiceGlowStyle == .aurora && app.voiceInputController.glowStyle == .aurora)
        let newer = Data(#"{"voiceGlowStyle":"future","voiceInputEnabled":false}"#.utf8)
        let decoded = try JSONDecoder().decode(SettingsPreferences.self, from: newer)
        precondition(decoded.voiceGlowStyle == .aurora && !decoded.voiceInputEnabled)
        let bridge = AppSettingsSyncBridge(app: app)
        for style in VoiceGlowStyle.allCases {
            app.preferences.voiceGlowStyle = style
            let stored = app.store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)
            precondition(stored?.voiceGlowStyle == style && app.voiceInputController.glowStyle == style)
            let cloud = await bridge.exportWhitelistedSettings()
            precondition(cloud?.sanitized.voiceGlowStyleRaw == style.rawValue)
        }
        let reopened = try AppModel(root: root)
        precondition(reopened.voiceInputController.glowStyle == .mist)
        reopened.stopForTermination()
        var remote = await bridge.exportWhitelistedSettings()!
        for raw in ["amber", nil, "future"] {
            remote.voiceGlowStyleRaw = raw
            try await bridge.applyWhitelistedSettings(remote)
            precondition(app.voiceInputController.glowStyle == .amber)
        }
        let key = legacy.voiceInputHotKey
        precondition(legacy.voiceInputEnabled && key.code == UInt32(kVK_Space) && key.modifierFlags == [.control, .shift])
        let coordinator = app.shortcutCoordinator
        precondition(GlobalHotKeySlot.voiceInput.commandID == nil)
        precondition(app.preferences.voiceInputHotKey == .unassignedGlobal)
        precondition(coordinator.resetGlobal(.voiceInput) == .accepted)
        precondition(coordinator.conflictMessage(for: .global(.voiceInput), code: key.code, modifiers: key.modifiers) == nil)
        precondition(coordinator.conflictMessage(for: .global(.agent), code: key.code, modifiers: key.modifiers) != nil)
        coordinator.clearGlobal(.voiceInput)
        precondition(app.preferences.voiceInputHotKey == .unassignedGlobal)
        precondition(coordinator.resetGlobal(.voiceInput) == .accepted)
        precondition(coordinator.applyGlobal(.voiceInput, code: DoubleTapModifier.sentinelKeyCode,
                                             modifiers: UInt32(optionKey), label: "⌥ ⌥") == .accepted)
        app.preferences.voiceInputEnabled = false
        precondition(HotKeyManager.bindings(in: coordinator.activePreferences)[.global(.voiceInput)] == nil)
        let data = try ConfigurationBackupService.exportData(from: app, sections: [.general])
        let restored = try ConfigurationBackupCodec.decodeAndValidate(data)
        precondition(!restored.preferences.voiceInputEnabled && restored.preferences.voiceInputHotKey.label == "⌥ ⌥")
        precondition(restored.preferences.voiceGlowStyle == .amber)
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var preferences = object["preferences"] as! [String: Any]
        for key in ["voiceModel", "voiceGlowStyle", "voiceInputHotKey", "voiceInputEnabled"] { preferences.removeValue(forKey: key) }
        object["preferences"] = preferences
        let previous = try ConfigurationBackupCodec.decodeAndValidate(JSONSerialization.data(withJSONObject: object))
        precondition(previous.preferences.voiceGlowStyle == .aurora && previous.preferences.voiceModel.source == .system)
        var invalid = restored.preferences
        invalid.voiceInputHotKey = .init(code: 2345, modifiers: 0, label: "")
        do {
            try ConfigurationBackupCodec.validateShortcutPreferences(invalid)
            preconditionFailure("Invalid voice shortcut was accepted")
        } catch ConfigurationBackupError.invalidValue { }
        precondition(ComposerVoicePlacement.resolve(enabled: true, action: .send(enabled: false)) == .primary)
        precondition(ComposerVoicePlacement.resolve(enabled: true, action: .send(enabled: true)) == .secondary)
        precondition(ComposerVoicePlacement.resolve(enabled: true, action: .stop) == .secondary)
        precondition(ComposerVoicePlacement.resolve(enabled: false, action: .stop) == .hidden)
    }

    static func recognitionSettings() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        defer { app.stopForTermination() }
        let sync = AppSettingsSyncBridge(app: app)
        let vault = OSAllocatedUnfairLock(initialState: [String: String]())
        let keys = VoiceCredentials(read: { account in vault.withLock { $0[account] } },
                                    write: { value, account in vault.withLock { $0[account] = value } })
        var settings = app.preferences.voiceModel
        precondition(settings.source == .system)
        let model = ModelProfile(id: "fixture", provider: "groq", configuration: ModelConfiguration(
            baseURL: URL(string: "https://api.groq.com/openai/v1")!, modelName: "chat",
            credentialRef: ModelSettings.keyAccount(forProfileID: "fixture")))
        app.upsertModelProfile(model)
        await app.credentialSession.remember("existing-private-fixture", account: model.configuration.credentialRef)
        settings.select(model)
        settings.source = .existing
        precondition(settings.existingModel == "whisper-large-v3-turbo")
        _ = try await app.transcriptionClient(settings)
        settings.existingModel = "whisper-1"
        settings.select(model)
        precondition(settings.existingModel == VoiceProvider.groq.defaultModel)
        settings.existingModel = "whisper-large-v3"
        settings.select(model)
        precondition(settings.existingModel == "whisper-large-v3")
        var draft = VoiceProviderDraft(settings: settings)
        draft.appID = "12345"
        draft.key = "voice-private-fixture"
        let profile = try draft.profile(for: .volcengine)
        settings.connections[VoiceProvider.volcengine.rawValue] = profile
        _ = try await keys.key(for: .volcengine, profile: profile, saving: draft.key)
        let saved = try await keys.key(for: .volcengine, profile: profile)
        precondition(saved == draft.key && VoiceProviderDraft(settings: settings).key.isEmpty)
        draft.endpoint = "https://another.example/flash"
        do {
            _ = try await keys.key(for: .volcengine, profile: draft.profile(for: .volcengine))
            preconditionFailure("Token followed an endpoint change")
        } catch TranscriptionError.credential { }
        for source in VoiceModelSource.allCases {
            settings.source = source
            app.preferences.voiceModel = settings
            let stored = app.store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)!
            let cloud = await sync.exportWhitelistedSettings()!
            let data = try ConfigurationBackupService.exportData(from: app, sections: [.general])
            let backup = try ConfigurationBackupCodec.decodeAndValidate(data)
            precondition(stored.voiceModel == settings && cloud.sanitized.voiceModel == settings)
            precondition(backup.preferences.voiceModel == settings)
            for bytes in [try JSONEncoder().encode(stored), try JSONEncoder().encode(cloud), data] {
                precondition(bytes.range(of: Data(saved.utf8)) == nil)
                precondition(bytes.range(of: Data("existing-private-fixture".utf8)) == nil)
            }
            app.preferences.voiceModel = .init()
            try await sync.applyWhitelistedSettings(cloud)
            precondition(app.preferences.voiceModel == settings)
        }
        let reopened = try AppModel(root: root)
        precondition(reopened.preferences.voiceModel == settings)
        reopened.stopForTermination()
    }

    static func modelControls() async throws {
        func descendants(_ view: NSView) -> [NSView] {
            // The Settings host prewarms other pages under zero-opacity ancestors.
            guard !view.isHidden, view.alphaValue > 0 else { return [] }
            return [view] + view.subviews.flatMap(descendants)
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        defer { app.stopForTermination() }
        app.settingsRouter.selectedTab = .voiceInput
        let window = SettingsWindow.make(app: app)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(NSSize(width: 800, height: 1180))
        let host = window.contentView!
        func controls() async throws -> [NSView] {
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApp.isActive)
            return descendants(host)
        }
        let initial = try await controls()
        let recorders = initial.compactMap { $0 as? HotKeyRecorderField }
        precondition(recorders.count == 1 && recorders[0].label == app.preferences.voiceInputHotKey.label)
        if let toggle = initial.compactMap({ $0 as? NSSwitch }).first {
            let gap = toggle.convert(toggle.bounds, to: host).midY - recorders[0].convert(recorders[0].bounds, to: host).midY
            precondition(abs(gap) >= SettingsMetrics.rowMinHeight, "Enable and shortcut must occupy separate rows")
        }
        let customID = "local-speech-model"
        for provider in VoiceProvider.allCases {
            let address = provider == .custom ? "https://example.org/transcribe" : provider.endpoint
            let saved = try VoiceServiceProfile(endpoint: address, model: customID)
            var settings = VoiceModelSettings()
            settings.source = .dedicated
            settings.provider = provider
            settings.connections[provider.rawValue] = saved
            app.preferences.voiceModel = settings
            let views = try await controls()
            let choices = views.compactMap { $0 as? SettingsChoiceAnchorView }
            let inputs = views.compactMap { $0 as? NSTextField }.filter { $0.isEditable && $0.stringValue == customID }
            let expected = provider == .custom ? customID : provider.defaultModel
            precondition(settings.connection?.model == expected && VoiceProviderDraft(settings: settings).model == expected)
            if provider == .custom {
                precondition(inputs.count == 1 && choices.count == 3, "Custom models only have a text field")
            } else {
                let menus = choices.filter { $0.itemTitles == provider.modelPresets }
                precondition(inputs.isEmpty && menus.count == 1 && menus[0].selectedIndex == 0)
            }
        }
        for address in ["https://api.openai.com/v1", "https://api.groq.com/openai/v1", "https://api.siliconflow.cn/v1",
                        "https://openspeech.bytedance.com", "https://example.org/v1"] {
            let url = URL(string: address)!
            let profile = ModelProfile(provider: "custom", configuration: ModelConfiguration(
                baseURL: url, modelName: "chat", credentialRef: "fixture"))
            app.upsertModelProfile(profile)
            app.preferences.voiceModel.source = .existing
            app.preferences.voiceModel.select(profile)
            let provider = VoiceProvider.inferred(from: url)
            let views = try await controls()
            let choices = views.compactMap { $0 as? SettingsChoiceAnchorView }
            let inputs = views.compactMap { $0 as? NSTextField }.filter { $0.isEditable && $0.stringValue == provider.defaultModel }
            if provider == .custom {
                precondition(inputs.count == 1 && choices.count == 3)
            } else {
                let menu = choices.first { $0.itemTitles == provider.modelPresets }
                precondition(inputs.isEmpty && menu?.selectedIndex == 0)
                menu?.selectItem(at: provider.modelPresets.count - 1)
                precondition(app.preferences.voiceModel.existingModel == provider.modelPresets.last)
            }
        }
    }

    static func externalLifecycle() async throws {
        try await VoiceAuthorization.ensure(permissions: [.microphone], state: {
            precondition($0 == .microphone)
            return .authorized
        }, request: { _ in preconditionFailure() }, beforePrompt: { preconditionFailure() })
        let audio = AudioFixture()
        let ui = PresentationFixture()
        let voice = VoiceInputController(presentation: ui, makeRecording: { audio }, authorize: { _ in })
        var sent: [String] = []
        var errors: [String] = []
        func begin(_ bridge: ComposerVoiceDictationBridge? = nil) async throws {
            voice.begin(bridge == nil ? .globalDirect : .inWindowHotkey,
                        pressedAt: ProcessInfo.processInfo.systemUptime - 1, bridge: bridge,
                        submit: { sent.append($0) }, showError: { errors.append($0) })
            try await waitFor { voice.phase == .recording }
            voice.release()
            precondition(voice.transcribing && ui.listening && !audio.state.withLock { $0.capturing })
            if bridge == nil { checkLiveCaption(voice, text: L10n.text("正在转写…"), size: 16) }
            audio.emit(.audio(Data([1])))
        }
        voice.prepareTranscription = {
            { data in
                precondition(data == Data([1]))
                try await Task.sleep(for: .milliseconds(220))
                return "外部转写"
            }
        }
        try await begin()
        try await waitFor { !voice.active }
        precondition(sent == ["外部转写"] && !ui.monitoring && errors.isEmpty)
        let editor = ComposerTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 60))
        try await begin(ComposerVoiceDictationBridge(editor: editor)!)
        try await waitFor { !voice.active }
        precondition(editor.string == "外部转写" && sent.count == 1)
        try await begin()
        voice.cancel()
        voice.prepareTranscription = { { _ in throw TranscriptionError.network } }
        try await begin()
        try await waitFor { !voice.active }
        precondition(errors.count == 1 && !ui.monitoring && !ui.listening && sent.count == 1)
        voice.prepareTranscription = { throw TranscriptionError.credential }
        voice.begin(.globalDirect, submit: { _ in preconditionFailure() }, showError: { errors.append($0) })
        try await waitFor { !voice.active }
        precondition(errors.count == 2 && !audio.state.withLock { $0.capturing })
    }

    static func permissions() async throws {
        for denied in VoiceAuthorization.required {
            do {
                try await VoiceAuthorization.ensure(state: { $0 == denied ? .denied : .authorized },
                                                    request: { _ in preconditionFailure() },
                                                    beforePrompt: { preconditionFailure() })
                preconditionFailure("Denied permission accepted")
            } catch let failure as VoiceInputFailure {
                precondition(failure == (denied == .microphone ? .microphone : .speech))
            }
        }
        var prompts = 0
        try await VoiceAuthorization.ensure(state: { _ in .notDetermined }, request: { _ in .authorized },
                                            beforePrompt: { prompts += 1 })
        precondition(prompts == 2)
    }

    static func gesturesAndEnvelope() {
        var tap = VoiceGesturePhase.pressed(0)
        precondition(!tap.release(at: 0.349) && tap == .handsFree)
        var hold = VoiceGesturePhase.pressed(0)
        precondition(hold.release(at: 0.35))
        var endpoint = VoiceEndpoint(started: 10, lastRevision: 11)
        precondition(endpoint.evaluate(at: 12, level: 0.8, hasText: true, globalHandsFree: true) == .wait)
        precondition(endpoint.evaluate(at: 13.4, level: 0, hasText: true, globalHandsFree: true) == .wait)
        precondition(endpoint.evaluate(at: 13.5, level: 0, hasText: true, globalHandsFree: false) == .wait)
        precondition(endpoint.evaluate(at: 13.5, level: 0, hasText: true, globalHandsFree: true) == .finish)
        precondition(endpoint.evaluate(at: 18, level: 0, hasText: false, globalHandsFree: true) == .cancel)
        precondition(VoiceEnvelopeSample.follow(0, 1) == 0.42 && VoiceEnvelopeSample.follow(1, 0) == 0.85)
        for (i, frequency) in [140, 375, 750, 1875, 4500].enumerated() {
            let envelope = VoiceEnvelope()
            let tone: [Float] = (0..<1024).map { Float(sin(Double($0 * frequency) * .pi / 24000)) * 0.1 }
            for _ in 0..<8 { envelope.consume(tone, count: 1024, sampleRate: 48000) }
            let sample = envelope.snapshot
            precondition(sample.rms > 0.7 && sample.bands[i] == sample.bands.max())
            let quiet = [Float](repeating: 0, count: 1024)
            for _ in 0..<50 { envelope.consume(quiet, count: 1024, sampleRate: 48000) }
            precondition(envelope.snapshot == .zero)
        }
    }

    static func dictation() {
        let editor = ComposerTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 60))
        editor.string = "Hello🌏明天"
        editor.setSelectedRange(NSRange(location: 5, length: 2))
        let bridge = ComposerVoiceDictationBridge(editor: editor)!
        precondition(bridge.updatePartial("Wor") && bridge.updatePartial("World"))
        precondition(editor.string == "Hello World明天")
        bridge.cancelAndRollback()
        precondition(editor.string == "Hello🌏明天" && editor.selectedRange().length == 2)
        let tag = MessageCapabilityTag(id: "calendar", source: .calendar, title: "日历")
        editor.resetDraft(tags: [tag])
        let chips = ComposerVoiceDictationBridge(editor: editor)!
        precondition(chips.updatePartial("查一下") && chips.updatePartial("查一下明天"))
        precondition(editor.capabilities.count == 1 && editor.string.hasSuffix("查一下明天"))
        editor.insertPlainString("早上")
        precondition(chips.updatePartial("查一下明天的日程"))
        precondition(editor.string.hasSuffix("查一下明天早上的日程"))
        chips.cancelAndRollback()
        precondition(editor.string.hasSuffix("查一下明天早上") && editor.capabilities.count == 1)
    }

    static func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Voice event timed out")
    }

    static func lifecycle() async throws {
        let audio = AudioFixture()
        let presentation = PresentationFixture()
        let controller = VoiceInputController(presentation: presentation, makeRecording: { audio }, authorize: { _ in })
        var sent: [String] = []
        var errors: [String] = []
        func begin(_ origin: VoiceInputOrigin = .globalDirect, hold: Bool = false) {
            controller.begin(origin, pressedAt: ProcessInfo.processInfo.systemUptime - (hold ? 1 : 0),
                             submit: { sent.append($0) }, showError: { errors.append($0) })
        }
        func assertClean() {
            precondition(!controller.active && controller.transcript.isEmpty && !presentation.listening && !presentation.monitoring)
            precondition(audio.state.withLock { !$0.capturing && $0.receive == nil })
        }
        begin()
        controller.release()
        try await waitFor { presentation.listening }
        let stale = audio.state.withLock { $0.receive }
        checkLiveCaption(controller, text: L10n.text("正在聆听…"), size: 16)
        let long = String(repeating: "明天 10:30 review 회의 来週の予定 ", count: 16)
        audio.emit(.transcript(long, final: false))
        try await waitFor { controller.transcript == long.trimmingCharacters(in: .whitespaces) }
        checkLiveCaption(controller, text: String(controller.transcript.suffix(240)), size: 20, multiline: true)
        audio.emit(.transcript("帮我整理明天的日程", final: false))
        try await waitFor { controller.transcript == "帮我整理明天的日程" }
        checkLiveCaption(controller, text: controller.transcript, size: 20)
        try await render(controller)
        controller.finish(send: true)
        precondition(!audio.state.withLock { $0.capturing })
        audio.emit(.transcript("帮我整理明天的日程。", final: true))
        try await waitFor { !controller.active }
        assertClean()
        precondition(sent == ["帮我整理明天的日程。"])
        begin(hold: true)
        try await waitFor { presentation.listening }
        stale?(.transcript("old", final: true))
        controller.release()
        precondition(controller.phase == .finalizing)
        controller.cancel()
        assertClean()
        begin()
        try await waitFor { presentation.listening }
        controller.finish(send: true)
        try await waitFor { !controller.active }
        assertClean()
        precondition(sent.count == 1)
        begin(.composer)
        try await waitFor { presentation.listening }
        audio.emit(.failure(.device))
        try await waitFor { !controller.active }
        precondition(errors == [VoiceInputFailure.device.message])
        assertClean()
        begin(.inWindowHotkey)
        try await waitFor { presentation.listening }
        controller.cancelIfInWindow()
        controller.forceTeardown()
        controller.forceTeardown()
        assertClean()
        precondition(audio.state.withLock { $0.stopped } == 5)
        let rejected = VoiceInputController(presentation: presentation, makeRecording: { preconditionFailure() },
                                            authorize: { _ in throw VoiceInputFailure.microphone })
        rejected.begin(.composer, submit: { _ in preconditionFailure() }, showError: { errors.append($0) })
        try await waitFor { !rejected.active }
        precondition(errors.last == VoiceInputFailure.microphone.message && !presentation.monitoring)
    }

    static func composerLifecycle() async throws {
        let editor = ComposerTextView(frame: NSRect(x: 0, y: 0, width: 440, height: 60))
        editor.string = "已有草稿"
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        let audio = AudioFixture()
        let ui = PresentationFixture()
        var prompts = 0
        var sent: [String] = []
        let controller = VoiceInputController(presentation: ui, makeRecording: { audio }, authorize: { prompt in
            if prompts == 0 { prompt() }
        })
        controller.onPermissionPrompt = { prompts += 1 }
        func begin(_ origin: VoiceInputOrigin) async throws {
            let bridge = ComposerVoiceDictationBridge(editor: editor)!
            controller.begin(origin, pressedAt: ProcessInfo.processInfo.systemUptime - 1, bridge: bridge,
                             submit: { _ in sent.append(editor.string) }, showError: { _ in preconditionFailure() })
            try await waitFor { controller.phase == .recording }
        }
        try await begin(.inWindowHotkey)
        controller.release()
        precondition(controller.phase == .recording && prompts == 1)
        audio.emit(.transcript("第一段", final: false))
        try await waitFor { editor.string.hasSuffix("第一段") }
        controller.cancelIfInWindow()
        precondition(editor.string == "已有草稿" && sent.isEmpty)
        try await begin(.composer)
        audio.emit(.transcript("请保留", final: false))
        try await waitFor { editor.string.hasSuffix("请保留") }
        controller.finish(send: false)
        try await waitFor { !controller.active }
        precondition(sent.isEmpty && editor.string == "已有草稿请保留")
        try await begin(.inWindowHotkey)
        audio.emit(.transcript("再追加", final: false))
        try await waitFor { editor.string.hasSuffix("再追加") }
        controller.release()
        try await waitFor { !controller.active }
        precondition(sent == ["已有草稿请保留再追加"])
        try await begin(.composer)
        controller.finish(send: true, explicit: true)
        audio.emit(.transcript("尾音", final: true))
        try await waitFor { !controller.active }
        precondition(sent.last == "已有草稿请保留再追加尾音" && sent.count == 2)
        try await begin(.inWindowHotkey)
        controller.release()
        try await waitFor { !controller.active }
        precondition(sent.count == 2, "An empty shortcut must not send an existing draft")
        try await begin(.composer)
        controller.forceTeardown()
        precondition(!ui.monitoring && !ui.listening && !audio.state.withLock { $0.capturing })
    }

    static func checkLiveCaption(_ controller: VoiceInputController, text: String, size: CGFloat, multiline: Bool = false) {
        let actual = ImageRenderer(content: VoiceLiveCaption(controller: controller).frame(width: 660)).cgImage!
        let expected = ImageRenderer(content: VoiceCaptionText(text: text, ink: nil, fontSize: size)
            .frame(maxWidth: 620).padding(.horizontal, 16).frame(width: 660)).cgImage!
        precondition((multiline ? 60...90 : 15...32).contains(actual.height))
        let pixels = actual.dataProvider!.data! as Data
        let reference = expected.dataProvider!.data! as Data
        precondition(pixels.count == reference.count && zip(pixels, reference).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    static func captionContrast() {
        let region = VoiceCaptionRegion(display: 2, window: 9, screen: CGRect(x: -1000, y: -80, width: 1000, height: 800),
                                        caption: CGRect(x: -532, y: -16, width: 64, height: 20))!
        let config = VoiceCaptionScreenFeed.configuration(region.rect)
        precondition(config.sourceRect == CGRect(x: 464, y: 713, width: 72, height: 26))
        precondition(config.width == 64 && config.height == 16 && config.minimumFrameInterval.seconds == 0.25)
        precondition(!config.showsCursor && !config.capturesAudio && config.colorSpaceName == CGColorSpace.sRGB)
        var contrast = VoiceCaptionContrast()
        for (index, expected) in [VoiceCaptionInk.graphite, .snow, .snow].enumerated() {
            var buffer: CVPixelBuffer?
            precondition(CVPixelBufferCreate(nil, 64, 16, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
            let frame = buffer!
            CVPixelBufferLockBaseAddress(frame, [])
            for y in 0..<16 {
                let row = CVPixelBufferGetBaseAddress(frame)! + CVPixelBufferGetBytesPerRow(frame) * y
                for x in 0..<64 {
                    let white = index == 0 ? y != 10 : (index == 2 && x >= 32)
                    row.storeBytes(of: white ? UInt32.max : 0xff000000, toByteOffset: x * 4, as: UInt32.self)
                }
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            let sample = VoiceCaptionLight.measure(frame)!
            precondition(sample.p10 == (index == 0 ? 1 : 0) && sample.p90 == (index == 1 ? 0 : 1))
            contrast.accept(sample)
            precondition(contrast.ink == expected)
            checkCaptionPixels(plate: index, ink: contrast.ink, scheme: .light)
            for scheme in [ColorScheme.light, .dark] {
                checkCaptionPixels(plate: index, ink: nil, scheme: scheme)
            }
        }
        for i in 0..<20 {
            let y = i.isMultiple(of: 2) ? 0.222 : 0.17
            contrast.accept(.init(p10: y, p90: y))
            precondition(contrast.ink == .snow)
        }
        for _ in 0..<2 { contrast.accept(.init(p10: 0.222, p90: 0.222)) }
        precondition(contrast.ink == .graphite)
    }

    static func checkCaptionPixels(plate: Int, ink: VoiceCaptionInk?, scheme: ColorScheme) {
        let text = "正在聆听"
        let dark = (ink ?? (scheme == .dark ? .snow : .graphite)) == .graphite
        let caption = VoiceCaptionText(text: text, ink: ink, fontSize: 16)
        let ground = ZStack {
            if plate == 0 {
                Color.white
                Color.black.opacity(0.4).frame(height: 1).offset(y: 4)
            } else if plate == 1 {
                Color.black
            } else {
                HStack(spacing: 0) { Color.black; Color.white }
            }
        }
        func bitmap(_ content: some View) -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: content.frame(width: 116, height: 62).environment(\.colorScheme, scheme))
            renderer.scale = 2
            return NSBitmapImageRep(cgImage: renderer.cgImage!)
        }
        func luminance(_ color: NSColor) -> Double {
            let c = color.usingColorSpace(.sRGB)!
            return VoiceCaptionLight.luminance(UInt8((c.redComponent * 255).rounded()),
                                               UInt8((c.greenComponent * 255).rounded()),
                                               UInt8((c.blueComponent * 255).rounded()))
        }
        let transparent = bitmap(caption)
        let composed = bitmap(ground.overlay { caption })
        let backing = bitmap(ground.overlay { caption.underlay(for: dark ? .graphite : .snow) })
        let expected = (dark ? VoiceCaptionInk.graphite : .snow).luminance
        var cores = 0, shadow = 0
        var minimum = 21.0
        for y in 0..<124 {
            for x in 0..<232 {
                let layer = transparent.colorAt(x: x, y: y)!
                if y < 4 || y >= 120 { precondition(layer.alphaComponent < 0.04) }
                if layer.alphaComponent > 0.03 && (y < 46 || y > 79) { shadow += 1 }
                // Compare fully covered stroke pixels against the same scene with only the ink removed.
                guard layer.alphaComponent == 1, abs(luminance(layer) - expected) < 0.01 else { continue }
                let value = luminance(composed.colorAt(x: x, y: y)!)
                let bg = luminance(backing.colorAt(x: x, y: y)!)
                minimum = min(minimum, (max(bg, value) + 0.05) / (min(bg, value) + 0.05))
                cores += 1
            }
        }
        print("Caption", plate, scheme, dark, "contrast", minimum, "cores", cores, "shadow", shadow)
        precondition(cores > 700 && shadow > 20 && minimum >= 4.5)
    }

    static func render(_ controller: VoiceInputController) async throws {
        let saved = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = saved }
        for enabled in [false, true] {
            SurfaceCompatibility.state.liquidGlassEnabled = enabled
            let panel = SurfacePanel()
            VoiceBottomOverlayWindow.configure(panel, size: CGSize(width: 660, height: 220),
                                               bottomInset: 64, controller: controller)
            precondition(panel.styleMask.contains(.nonactivatingPanel) && !panel.canBecomeKey && !panel.isVisible)
            precondition(!panel.hasShadow && panel.ignoresMouseEvents && !panel.isOpaque)
            precondition(panel.contentView != nil && !(panel.contentView is LegacySurfaceContainerView))
            if #available(macOS 26, *) { precondition(!(panel.contentView is GlassSurfaceView)) }
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.remove()
            precondition(panel.contentView == nil)
        }
        captionContrast()
        var previews = [ColorScheme: Set<Data>]()
        var lightMist: Data?
        for style in VoiceGlowStyle.allCases {
            let fallback = ImageRenderer(content: VoiceGlowFallback(sample: controller.liveEnvelope, profile: style.profile)
                .frame(width: 300, height: 120))
            precondition(fallback.cgImage != nil)
            for scheme in [ColorScheme.light, .dark] {
                let preview = VoiceGlowPreview(style: style).frame(width: 440).environment(\.colorScheme, scheme)
                let frame = ImageRenderer(content: preview).cgImage!
                precondition(frame.width == 440 && frame.height == 112)
                let pixels = frame.dataProvider!.data! as Data
                precondition(previews[scheme, default: []].insert(pixels).inserted, "Preview styles must be distinct")
                let repeated = ImageRenderer(content: preview).cgImage!.dataProvider!.data! as Data
                // Gradient rasterization can round a color channel one level differently on redraw.
                precondition(repeated.count == pixels.count && zip(repeated, pixels).allSatisfy {
                    abs(Int($0) - Int($1)) <= 1
                }, "Static preview changed for \(style) in \(scheme)")
                let bitmap = NSBitmapImageRep(cgImage: frame)
                for (x, y) in [(0, 0), (20, 10), (439, 110), (220, 111)] {
                    precondition(bitmap.colorAt(x: x, y: y)!.alphaComponent < 0.05, "Preview must have no card or rim")
                }
                if scheme == .dark && style == .mist { precondition(lightMist != pixels) }
                if scheme == .light && style == .mist {
                    lightMist = pixels
                    let mist = bitmap.colorAt(x: 120, y: 96)!.usingColorSpace(.sRGB)!
                    precondition(mist.blueComponent - mist.redComponent > 0.12)
                }
            }
        }
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let pipeline = VoiceGlowMetalPipeline.shared
        try await waitFor { pipeline.state != nil }
        let sample = controller.liveEnvelope
        let bars = (0..<5).map { VoiceBars.height($0, sample: sample) }
        precondition(bars == Array(bars.reversed()) && bars.max()! <= 11 && VoiceBars.size == 14)
        let clock = VoiceGlowClock()
        _ = clock.advance(to: 0, sample: .zero)
        let slow = clock.advance(to: 0.05, sample: .zero)
        precondition(clock.advance(to: 0.1, sample: sample) - slow > slow)
        var images: [CGImage] = []
        for style in VoiceGlowStyle.allCases {
            controller.glowStyle = style
            precondition(controller.phase == .recording)
            images.append(try await texture(mode: .screenBottom, sample: sample, style: style))
            _ = try await texture(mode: .inWindow, sample: sample, style: style)
            _ = try await texture(mode: .screenBottom, sample: .zero, style: style)
        }
        precondition(Set(images.map { $0.dataProvider!.data! as Data }).count == VoiceGlowStyle.allCases.count)
        controller.glowStyle = .aurora
        let inside = try await texture(mode: .inWindow, sample: sample, style: .prism)
        try await renderStates(controller, images: images, inside: inside)
    }

    static func renderStates(_ controller: VoiceInputController, images: [CGImage], inside: CGImage) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = AudioFixture()
        let voice = VoiceInputController(presentation: PresentationFixture(), makeRecording: { audio },
                                         authorize: { _ in })
        let empty = AgentModel(app: try AppModel(root: root.appending(path: "empty")))
        let active = AgentModel(app: try AppModel(root: root.appending(path: "active"), voiceInputController: voice))
        defer { empty.app.stopForTermination(); active.app.stopForTermination() }

        // Capture the caption during a pause so the desktop is pure white / dark at the glyphs.
        let quiet = try await texture(mode: .screenBottom, sample: .zero, style: .aurora)
        let width: CGFloat = 560
        func desktop(_ scheme: ColorScheme) -> some View {
            return Image(decorative: quiet, scale: 2)
                .resizable().frame(width: width, height: 220)
                .overlay(alignment: .bottom) {
                    VoiceLiveCaption(controller: controller).padding(.bottom, 64)
                }
                .background(scheme == .light ? Color.white : Color(red: 0.046, green: 0.056, blue: 0.11))
                .environment(\.colorScheme, scheme)
        }
        func picker(_ scheme: ColorScheme, model: AgentModel) -> some View {
            VStack(spacing: SettingsMetrics.sectionHeaderSpacing) {
                VoiceGlowPicker(selection: Binding(get: { model.app.preferences.voiceGlowStyle },
                                                   set: { model.app.preferences.voiceGlowStyle = $0 }))
                    .labeledContentStyle(SettingsLabelStyle())
                    .settingsCardRow()
                    .settingsCardSurface()
                VoiceGlowPreview(style: model.app.preferences.voiceGlowStyle)
            }
                .padding(22)
                .frame(width: width)
                .background(scheme == .light ? Color(white: 0.956) : Color(white: 0.116))
                .environment(\.colorScheme, scheme)
        }
        func chat(_ model: AgentModel) -> some View {
            ZStack(alignment: .bottom) {
                if model === active {
                    Image(decorative: inside, scale: 2)
                        .resizable().frame(width: width, height: 136)
                }
                Composer(model: model, showingReasoningMenu: .constant(false),
                         compactState: ComposerCompactState())
            }
            .frame(width: width, height: 152, alignment: .bottom)
            .background(Color(white: 0.105))
            .clipShape(RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular))
        }
        let preview = VStack(spacing: 14) {
            HStack(spacing: 14) {
                desktop(.dark)
                desktop(.light)
            }
            HStack(spacing: 11) {
                ForEach(VoiceGlowStyle.allCases.indices, id: \.self) { index in
                    Image(decorative: images[index], scale: 2)
                        .resizable().frame(width: 218, height: 128)
                        .overlay(alignment: .top) {
                            Text(verbatim: VoiceGlowStyle.allCases[index].title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.top, 15)
                        }
                        .background(Color(red: 0.056, green: 0.067, blue: 0.126))
                }
            }
            HStack(spacing: 14) {
                picker(.dark, model: empty)
                picker(.light, model: active)
            }
            HStack(spacing: 14) {
                chat(empty)
                chat(active)
            }
        }
        .padding(14)
        .background(Color(white: 0.035))
        .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: preview)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await waitFor { active.composerCapabilityEditor.editor != nil }
        active.toggleWindowVoiceInput()
        try await waitFor { voice.phase == .recording }
        active.app.preferences.voiceGlowStyle = .prism
        precondition(voice.phase == .recording && voice.glowStyle == .prism && audio.state.withLock { $0.capturing })
        let draft = controller.transcript + "\n把上午的会议单独列出来"
        audio.emit(.transcript(draft, final: false))
        try await waitFor { active.draft == draft }
        // Let the editor finish expanding and its transient scroll indicator fade before capture.
        try await Task.sleep(for: .milliseconds(1800))
        host.layoutSubtreeIfNeeded()
        precondition(!window.isVisible && !NSApp.isActive)
        precondition(empty.composerPrimaryAction == .send(enabled: false))
        precondition(active.composerPrimaryAction == .send(enabled: true) && active.voice.inWindow)
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let path = ProcessInfo.processInfo.environment["ASKY_VOICE_PREVIEW"] {
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
        }
    }

    static func texture(mode: VoiceGlowSurface.Mode, sample: VoiceEnvelopeSample, style: VoiceGlowStyle) async throws -> CGImage {
        let pipeline = VoiceGlowMetalPipeline.shared
        let state = pipeline.state!
        let width = 1120, height = mode == .screenBottom ? 440 : 272
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                           height: height, mipmapped: false)
        spec.usage = .renderTarget
        spec.storageMode = .shared
        let texture = state.device.makeTexture(descriptor: spec)!
        let uniforms = VoiceGlowUniforms(time: 3.5, sample: sample, mode: mode,
                                         style: style)
        let command = pipeline.encode(uniforms, to: texture, using: state)!
        await withCheckedContinuation { continuation in
            command.addCompletedHandler { _ in continuation.resume() }
            command.commit()
        }
        precondition(command.status == .completed)
        var pixels = [UInt32](repeating: 0, count: width * height)
        texture.getBytes(&pixels, bytesPerRow: width * 4,
                         from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        func opacity(_ row: Int, _ column: Int) -> UInt32 { pixels[row * width + column] >> 24 }
        var maximumStep: UInt32 = 0
        for column in stride(from: 0, to: width, by: 8) {
            precondition(opacity(0, column) == 0)
            var alpha: UInt32 = 0
            for row in 1..<height {
                let current = opacity(row, column)
                if current > alpha { maximumStep = max(maximumStep, current - alpha) }
                alpha = current
            }
        }
        precondition(maximumStep <= 5, "Glow must have no sharp ridges \(style) \(mode) \(sample.rms) \(maximumStep)")
        precondition(opacity(height - 1, width / 2) > 100 && opacity(height - 1, 0) == 0)
        precondition(sample.rms > 0 ? opacity(height / 2, width / 2) > 8 : opacity(height / 2, width / 2) == 0, "Unexpected glow height \(style) \(mode) \(opacity(height / 2, width / 2))")
        let data = pixels.withUnsafeBytes { Data($0) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: CGDataProvider(data: data as CFData)!,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}
