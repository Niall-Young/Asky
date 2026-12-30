import AppKit
import SwiftUI
import LocalStore
@testable import ToolService
import os

private final class StressMic: VoiceRecording {
    let sink = OSAllocatedUnfairLock<(@Sendable (VoiceAudioEvent) -> Void)?>(initialState: nil)
    let snapshot = VoiceEnvelopeSample.zero

    func start(_ receive: @escaping @Sendable (VoiceAudioEvent) -> Void) {
        sink.withLock { $0 = receive }
        receive(.ready)
    }
    func emit(_ event: VoiceAudioEvent) { sink.withLock { $0 }?(event) }
    func endAudio() {}
    func teardown() { sink.withLock { $0 = nil } }
}

@MainActor
private final class StressCaptionFeed: VoiceCaptionFeed {
    var output: (@MainActor (VoiceCaptionLight?) -> Void)?
    var running = false
    var resizes = 0
    var delayStart = false

    func start(_ region: VoiceCaptionRegion, report: @escaping @MainActor (VoiceCaptionLight?) -> Void) async throws {
        output = report
        if delayStart { await Task.yield() }
        running = true
        report(.init(p10: 1, p90: 1))
    }

    func resize(_ rect: CGRect) async throws { resizes += 1 }
    func stop() { running = false }
}

@MainActor private final class StressPresentation: VoicePresentation {
    var overlay: VoiceBottomOverlayWindow?
    var monitoring = false
    var listening = false
    func begin(_ controller: VoiceInputController) { monitoring = true }
    func showListening(_ controller: VoiceInputController) { listening = true }
    func hide() { overlay?.hide(); listening = false }
    func teardown() { overlay?.teardown(); monitoring = false; listening = false }
}

private func audioFixture(seconds: Int) -> [Float] {
    let frequencies = [125, 375, 750, 2000, 4000]
    let frame = (0..<1024).map { index -> Float in
        frequencies.reduce(Float.zero) { sum, hz in
            sum + 0.12 * sin(Float(2 * index * hz) * .pi / 16000)
        }
    }
    return Array(Array(repeating: frame, count: seconds * 16000 / 1024 + 1).joined().prefix(seconds * 16000))
}

@MainActor
private func waitForVoice(_ ready: () -> Bool) async throws {
    let deadline = Tick.now + .seconds(2)
    while !ready() {
        guard Tick.now < deadline else { throw StressFailure("Voice state timeout") }
        try await Task.sleep(for: .milliseconds(1))
    }
}

extension StressRun {
    func voice() async throws {
        let seconds = full ? VoiceWAV.maxSeconds : 30
        let samples = audioFixture(seconds: seconds)
        let rounds = full ? 60 : 12
        try await engine("envelope", count: rounds) { _ in
            let envelope = VoiceEnvelope()
            samples.withUnsafeBufferPointer { buffer in
                for i in stride(from: 0, through: buffer.count - 1024, by: 1024) {
                    envelope.consume(buffer.baseAddress! + i, count: 1024, sampleRate: 16000)
                }
            }
            let result = envelope.snapshot
            guard (0..<5).allSatisfy({ (0.1...1).contains(result.bands[$0]) }) else {
                throw StressFailure("Missing voice bands")
            }
            return samples.count / 1024
        }
        try await engine("wav", count: rounds) { _ in
            try autoreleasepool {
                let wav = try VoiceWAV.encode(mono: samples, sampleRate: 16000)
                guard wav.count == 44 + seconds * 32000, wav.prefix(4) == Data("RIFF".utf8),
                      wav[24..<28] == Data([128, 62, 0, 0]), wav[34] == 16 else {
                    throw StressFailure("Invalid PCM header or length")
                }
                return wav.count
            }
        }
        for source in VoiceModelSource.allCases {
            try await sample(source.rawValue, count: full ? 120 : 24) { index in
                try await self.voiceSession(source, mode: index % 4)
            }
        }
        try await sample("caption", count: full ? 120 : 24) { i in try await self.captionSampling(i) }
        try await sample("glow", count: full ? 60 : 12) { i in try await self.glow(i) }
        try await idle()
    }

    func voiceSession(_ source: VoiceModelSource, mode: Int) async throws {
        let mic = StressMic(), ui = StressPresentation()
        let activeCalls = OSAllocatedUnfairLock(initialState: 0)
        weak var released: VoiceInputController?
        var replies = [String](), errors = [String]()
        do {
            let voice = VoiceInputController(presentation: ui, makeRecording: { mic }, authorize: { _ in })
            released = voice
            voice.prepareTranscription = {
                guard source != .system else { return nil }
                let profile = source == .existing
                    ? try VoiceServiceProfile.existing(baseURL: URL(string: "https://example.test/v1")!, model: "whisper-1")
                    : try VoiceServiceProfile(endpoint: "https://example.test/dedicated", model: "fixture")
                let client = try VoiceTranscriptionClient(provider: .custom, profile: profile, key: "fixture") { request in
                    activeCalls.withLock { $0 += 1 }
                    defer { activeCalls.withLock { $0 -= 1 } }
                    guard request.url == profile.url, request.httpMethod == "POST" else { throw TranscriptionError.configuration }
                    if mode == 2 { throw URLError(.timedOut) }
                    if mode == 3 { try await Task.sleep(for: .seconds(10)) }
                    return (Data(#"{"text":"fixture"}"#.utf8),
                            HTTPURLResponse(url: profile.url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return { wav in try await client.transcribe(wav) }
            }
            voice.begin(.globalDirect, submit: { replies.append($0) }, showError: { errors.append($0) })
            if mode == 1 {
                voice.cancel()
            } else {
                try await waitForVoice { voice.phase == .recording && ui.listening }
                voice.finish(send: true)
                if source == .system {
                    // Mode 2 lets the native 180 ms final transcript deadline expire.
                    if mode == 0 { mic.emit(.transcript("fixture", final: true)) }
                    if mode == 3 { voice.cancel() }
                } else {
                    mic.emit(.audio(VoiceWAV.silence))
                    if mode == 3 {
                        try await waitForVoice { activeCalls.withLock { $0 } == 1 }
                        voice.cancel()
                    }
                }
            }
            try await waitForVoice { !voice.active && activeCalls.withLock { $0 } == 0 }
            mic.emit(.transcript("late", final: true))
            guard voice.phase == .idle, voice.origin == nil, voice.transcript.isEmpty, !voice.transcribing,
                  !ui.monitoring, !ui.listening, mic.sink.withLock({ $0 == nil }),
                  replies == (mode == 0 ? ["fixture"] : []), errors.count == (mode == 2 && source != .system ? 1 : 0)
            else { throw StressFailure("Voice reset failed for \(source) mode \(mode)") }
        }
        try await waitForVoice { released == nil }
    }

    func captionSampling(_ index: Int) async throws {
        let allowed = index % 4 != 0
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        func region(_ width: CGFloat) -> VoiceCaptionRegion {
            VoiceCaptionRegion(display: 1, window: 42, screen: screen,
                               caption: CGRect(x: 720 - width / 2, y: 64, width: width, height: 20))!
        }
        weak var released: VoiceCaptionSampler?
        weak var releasedFeed: StressCaptionFeed?
        do {
            var starts = 0
            let sampler = VoiceCaptionSampler(authorized: { allowed }, makeFeed: {
                starts += 1
                let feed = StressCaptionFeed()
                feed.delayStart = index % 4 == 2
                releasedFeed = feed
                return feed
            })
            released = sampler
            let ui = StressPresentation()
            ui.overlay = VoiceBottomOverlayWindow(sampler: sampler)
            let mic = StressMic()
            let voice = VoiceInputController(presentation: ui, makeRecording: { mic }, authorize: { _ in })
            voice.begin(.globalDirect, submit: { _ in }, showError: { _ in })
            try await waitForVoice { ui.listening }
            sampler.follow(region(64))
            if !allowed {
                guard starts == 0 && sampler.ink == nil else { throw StressFailure("Unexpected capture") }
            } else if index % 4 == 2 {
                await Task.yield()
            } else {
                try await waitForVoice { sampler.ink == .graphite && releasedFeed?.running == true }
                for w in 65...180 { sampler.follow(region(CGFloat(w))) }
                if index == 1 {
                    try await waitForVoice { releasedFeed?.resizes == 1 }
                    guard starts == 1 else { throw StressFailure("Capture restarted during dictation") }
                }
            }
            let late = releasedFeed?.output
            switch index % 3 {
            case 0: voice.cancel()
            case 1: voice.finish(send: true)
            default: voice.forceTeardown() // Same entry point as willSleepNotification.
            }
            late?(.init(p10: 0, p90: 0))
            guard releasedFeed?.running != true && sampler.ink == nil else {
                throw StressFailure("Voice capture survived dismissal")
            }
            voice.forceTeardown()
        }
        try await waitForVoice { released == nil && releasedFeed == nil }
        guard Keychain.systemOperationCount == 0 else { throw StressFailure("Voice reached Security") }
    }

    func glow(_ i: Int) async throws {
        weak var overlay: SurfacePanel?
        weak var preview: NSPanel?
        weak var owner: VoiceInputController?
        try autoreleasepool {
            let controller = VoiceInputController(presentation: StressPresentation())
            controller.glowStyle = VoiceGlowStyle.allCases[i % VoiceGlowStyle.allCases.count]
            let bottom = SurfacePanel()
            let card = panel(VoiceGlowPreview(style: controller.glowStyle), width: 440, height: 160)
            owner = controller
            overlay = bottom
            preview = card
            VoiceBottomOverlayWindow.configure(bottom, size: CGSize(width: 660, height: 220),
                                               bottomInset: 64, controller: controller)
            try draw(card)
            try draw(bottom)
            _ = teardown(card)
            bottom.remove()
            bottom.close()
        }
        try await waitForVoice { overlay == nil && preview == nil && owner == nil }
    }
}
