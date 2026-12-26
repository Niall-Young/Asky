import AppKit
import Carbon.HIToolbox
import Contracts
import LocalStore
import Metal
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
        try shortcuts()
        try await permissions()
        gesturesAndEnvelope()
        dictation()
        try await lifecycle()
        try await composerLifecycle()
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        print("Voice shortcuts, envelope, dictation, authorization, teardown and offscreen rendering passed")
    }

    static func shortcuts() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        let key = legacy.voiceInputHotKey
        precondition(legacy.voiceInputEnabled && key.code == UInt32(kVK_Space) && key.modifierFlags == [.control, .shift])
        let coordinator = app.shortcutCoordinator
        precondition(GlobalHotKeySlot.voiceInput.commandID == nil)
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
        audio.emit(.transcript("帮我整理明天的日程", final: false))
        try await waitFor { !controller.transcript.isEmpty }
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
        let fallback = ImageRenderer(content: VoiceGlowFallback(sample: controller.liveEnvelope,
                                                               color: BrandTheme.shared.color.tint)
            .frame(width: 300, height: 120))
        precondition(fallback.cgImage != nil)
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
        let bottom = try await texture(mode: .screenBottom, sample: sample)
        let inside = try await texture(mode: .inWindow, sample: sample)
        _ = try await texture(mode: .screenBottom, sample: .zero)
        try await renderStates(controller, bottom: bottom, inside: inside)
    }

    static func renderStates(_ controller: VoiceInputController, bottom: CGImage, inside: CGImage) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = AudioFixture()
        let voice = VoiceInputController(presentation: PresentationFixture(), makeRecording: { audio },
                                         authorize: { _ in })
        let empty = AgentModel(app: try AppModel(root: root.appending(path: "empty")))
        let active = AgentModel(app: try AppModel(root: root.appending(path: "active"), voiceInputController: voice))
        defer { empty.app.stopForTermination(); active.app.stopForTermination() }

        let width: CGFloat = 560
        func desktop(_ background: Color) -> some View {
            Image(decorative: bottom, scale: 2)
                .resizable().frame(width: width, height: 220)
                .overlay(alignment: .bottom) {
                    VoiceLiveCaption(controller: controller).padding(.bottom, 64)
                }
                .background(background)
        }
        func chat(_ model: AgentModel) -> some View {
            ZStack(alignment: .bottom) {
                if model === active {
                    Image(decorative: inside, scale: 2)
                        .resizable().frame(width: width, height: 136)
                }
                Composer(model: model, showingReasoningMenu: .constant(false), spaceBelow: 0,
                         compactState: ComposerCompactState())
            }
            .frame(width: width, height: 152, alignment: .bottom)
            .background(Color(white: 0.105))
            .clipShape(RoundedRectangle(cornerRadius: AgentLayout.radius, style: .circular))
        }
        let preview = VStack(spacing: 18) {
            HStack(spacing: 18) {
                desktop(Color(red: 0.055, green: 0.052, blue: 0.10))
                desktop(.white)
            }
            HStack(spacing: 18) {
                chat(empty)
                chat(active)
            }
        }
        .padding(18)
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

    static func texture(mode: VoiceGlowSurface.Mode, sample: VoiceEnvelopeSample) async throws -> CGImage {
        let pipeline = VoiceGlowMetalPipeline.shared
        let state = pipeline.state!
        let width = 1120, height = mode == .screenBottom ? 440 : 272
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                           height: height, mipmapped: false)
        spec.usage = .renderTarget
        spec.storageMode = .shared
        let texture = state.device.makeTexture(descriptor: spec)!
        let uniforms = VoiceGlowUniforms(time: 3.5, sample: sample, mode: mode,
                                         color: BrandTheme.shared.color.color(for: .dark))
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
        precondition(maximumStep <= 5, "Glow must have no sharp ridges")
        precondition(opacity(height - 1, width / 2) > 100 && opacity(height - 1, 0) == 0)
        precondition(sample.rms > 0 ? opacity(height / 2, width / 2) > 8 : opacity(height / 2, width / 2) == 0)
        let data = pixels.withUnsafeBytes { Data($0) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: CGDataProvider(data: data as CFData)!,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}
