import AppKit
import Carbon.HIToolbox
import Observation
import ToolService

@MainActor
protocol VoicePresentation: AnyObject {
    func begin(_ controller: VoiceInputController)
    func showListening(_ controller: VoiceInputController)
    func hide()
    func teardown()
}

@MainActor @Observable
final class VoiceInputController {
    enum Phase: Equatable { case idle, authorizing, starting, recording, finalizing }
    var glowStyle: VoiceGlowStyle = .aurora
    private(set) var phase = Phase.idle
    private(set) var origin: VoiceInputOrigin?
    private(set) var transcript = ""
    var onPermissionPrompt: (() -> Void)?
    private var gesture = VoiceGesturePhase.handsFree
    private var endpoint = VoiceEndpoint(started: 0)
    private var session = UUID()
    private var sendOnFinish = false
    private var explicitSend = false
    private var bridge: ComposerVoiceDictationBridge?
    private var submit: ((String) -> Void)?
    private var showError: ((String) -> Void)?
    private var recording: (any VoiceRecording)?
    private var authorization: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var flush: Task<Void, Never>?
    private let presentation: any VoicePresentation
    typealias Transcribe = @Sendable (Data) async throws -> String
    var prepareTranscription: () async throws -> Transcribe? = { nil }
    private var transcribe: Transcribe?
    var transcribing: Bool { phase == .finalizing && transcribe != nil }
    private let makeRecording: (() -> any VoiceRecording)?
    private let authorize: ((@MainActor () -> Void) async throws -> Void)?

    init(presentation: any VoicePresentation = VoiceBottomOverlayWindow(),
         makeRecording: (() -> any VoiceRecording)? = nil,
         authorize: ((@MainActor () -> Void) async throws -> Void)? = nil) {
        self.presentation = presentation
        self.makeRecording = makeRecording
        self.authorize = authorize
    }

    var active: Bool { phase != .idle }
    var inWindow: Bool { active && origin != .globalDirect }
    var liveEnvelope: VoiceEnvelopeSample { recording?.snapshot ?? .zero }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func begin(_ origin: VoiceInputOrigin, pressedAt: TimeInterval? = nil,
               bridge: ComposerVoiceDictationBridge? = nil,
               submit: @escaping (String) -> Void, showError: @escaping (String) -> Void) {
        guard !active else { return }
        let token = UUID()
        session = token
        self.origin = origin
        self.bridge = bridge
        self.submit = submit
        self.showError = showError
        gesture = pressedAt.map(VoiceGesturePhase.pressed) ?? .handsFree
        phase = .authorizing
        presentation.begin(self)
        authorization = Task { [weak self, authorize] in
            do {
                let service = try await self?.prepareTranscription()
                try Task.checkCancellation()
                let prompt: @MainActor () -> Void = { [weak self] in
                    guard let self, self.session == token else { return }
                    self.gesture = .handsFree
                    self.onPermissionPrompt?()
                }
                if let authorize { try await authorize(prompt) }
                else {
                    try await VoiceAuthorization.ensure(permissions: service == nil ? VoiceAuthorization.required : [.microphone],
                                                        beforePrompt: prompt)
                }
                guard let self, session == token, !Task.isCancelled else { return }
                phase = .starting
                transcribe = service
                let audio = makeRecording?() ?? VoiceAudioRecognizer(external: service != nil)
                recording = audio
                audio.start { [weak self] event in
                    Task { @MainActor in
                        guard let self, self.session == token else { return }
                        self.receive(event)
                    }
                }
            } catch {
                guard let self, session == token, !Task.isCancelled else { return }
                if let error = error as? TranscriptionError { fail(.transcription(error)) }
                else { fail((error as? VoiceInputFailure) ?? .unavailable) }
            }
        }
    }

    func release() {
        if gesture.release(at: now) { finish(send: true) }
    }

    func finish(send: Bool, explicit: Bool = false) {
        guard active else { return }
        if phase == .finalizing {
            if explicit { explicitSend = true; sendOnFinish = true }
            return
        }
        sendOnFinish = send && (transcribe == nil || origin == .globalDirect || explicit)
        explicitSend = explicit
        phase = .finalizing
        monitor?.cancel()
        guard let recording else { complete(); return }
        recording.endAudio()
        if transcribe != nil { return }
        presentation.hide()
        flush = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.complete()
        }
    }

    private func receive(_ event: VoiceAudioEvent) {
        switch event {
        case .audio(let wav):
            guard let transcribe, phase == .finalizing, flush == nil else { return }
            let token = session
            flush = Task { [weak self] in
                do {
                    let text = try await transcribe(wav)
                    guard let self, session == token, !Task.isCancelled else { return }
                    receive(.transcript(text, final: true))
                } catch {
                    guard let self, session == token, !Task.isCancelled else { return }
                    fail(.transcription((error as? TranscriptionError) ?? .network))
                }
            }
        case .ready:
            guard phase == .starting else { return }
            phase = .recording
            endpoint = VoiceEndpoint(started: now, lastRevision: now)
            presentation.showListening(self)
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    self?.checkEndpoint()
                }
            }
        case .transcript(let text, let final):
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty, clean != transcript {
                transcript = clean
                endpoint.lastRevision = now
                _ = bridge?.updatePartial(clean)
            }
            if final {
                if phase != .finalizing { sendOnFinish = origin != .composer }
                complete()
            }
        case .silence:
            if phase == .finalizing { complete() } else { cancel() }
        case .failure(let failure):
            if phase == .finalizing, failure == .unavailable { complete() }
            else { fail(failure) }
        }
    }

    private func checkEndpoint() {
        guard phase == .recording else { return }
        if transcribe != nil && now - endpoint.started >= Double(VoiceWAV.maxSeconds) {
            finish(send: origin == .globalDirect)
            return
        }
        let detected = transcribe == nil ? !transcript.isEmpty : endpoint.lastSpeech > 0 || liveEnvelope.rms >= 0.12
        let decision = endpoint.evaluate(at: now, level: liveEnvelope.rms, hasText: detected,
                                         globalHandsFree: origin == .globalDirect && gesture == .handsFree)
        switch decision {
        case .wait: break
        case .finish: finish(send: true)
        case .cancel: cancel()
        }
    }

    private func complete() {
        let text = transcript
        let action = submit
        let shouldSend = sendOnFinish && (explicitSend || (!text.isEmpty && (bridge?.updatePartial(text) ?? true)))
        reset()
        if shouldSend { action?(text) }
    }

    private func fail(_ failure: VoiceInputFailure) {
        let notify = showError
        cancel()
        notify?(failure.message)
    }

    func discardForDraftReset() {
        // A conversation switch has already replaced the model's draft. Do not write the old editor back.
        if inWindow { reset() }
    }

    func cancelIfInWindow() {
        if inWindow { cancel() }
    }

    func cancel() {
        guard active else { return }
        let current = bridge
        reset()
        current?.cancelAndRollback()
    }

    func forceTeardown() {
        cancel()
        presentation.teardown()
    }

    private func reset() {
        session = UUID()
        authorization?.cancel()
        authorization = nil
        monitor?.cancel()
        monitor = nil
        flush?.cancel()
        flush = nil
        recording?.teardown()
        recording = nil
        transcribe = nil
        presentation.teardown()
        bridge = nil
        submit = nil
        showError = nil
        transcript = ""
        sendOnFinish = false
        explicitSend = false
        origin = nil
        phase = .idle
    }

    isolated deinit { forceTeardown() }
}
