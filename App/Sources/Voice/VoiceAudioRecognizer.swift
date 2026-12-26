import AVFoundation
import Foundation
import Speech
import VoiceCaptureShim
import os

enum VoiceAudioEvent: Sendable {
    case ready
    case transcript(String, final: Bool)
    case failure(VoiceInputFailure)
    case silence
}

protocol VoiceRecording: AnyObject, Sendable {
    var snapshot: VoiceEnvelopeSample { get }
    func start(_ receive: @escaping @Sendable (VoiceAudioEvent) -> Void)
    func endAudio()
    func teardown()
}

/// The input tap never waits on the main actor. Serialize the last append against endAudio.
private final class VoiceAudioTap: @unchecked Sendable {
    let envelope = VoiceEnvelope()
    private let accepting = OSAllocatedUnfairLock(initialState: true)
    let request = SFSpeechAudioBufferRecognitionRequest()

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        accepting.withLockUnchecked { active in
            guard active else { return }
            request.append(buffer)
            envelope.consume(channel, count: Int(buffer.frameLength), sampleRate: buffer.format.sampleRate)
        }
    }

    func end() {
        accepting.withLock { active in
            guard active else { return }
            active = false
            request.endAudio()
            envelope.clear()
        }
    }
}

/// A fresh, single-use recognition session. Lifecycle operations run on one serial GCD queue.
/// The tap and recognition callbacks never synchronously dispatch back to that queue.
final class VoiceAudioRecognizer: VoiceRecording, @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.asky.voice.capture", qos: .userInitiated)
    private let tap = VoiceAudioTap()
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?

    var snapshot: VoiceEnvelopeSample { tap.envelope.snapshot }

    func start(_ receive: @escaping @Sendable (VoiceAudioEvent) -> Void) {
        queue.async { [self] in
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                receive(.failure(.microphone))
                return
            }
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                receive(.failure(.speech))
                return
            }
            guard AVCaptureDevice.default(for: .audio) != nil else {
                receive(.failure(.device))
                return
            }
            guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
                receive(.failure(.unavailable))
                return
            }
            self.recognizer = recognizer
            tap.request.shouldReportPartialResults = true
            tap.request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition { tap.request.requiresOnDeviceRecognition = true }
            task = recognizer.recognitionTask(with: tap.request) { @Sendable result, error in
                if let result {
                    receive(.transcript(result.bestTranscription.formattedString, final: result.isFinal))
                    if result.isFinal { return }
                }
                if let error = error as NSError? {
                    let noSpeech = error.domain == "kAFAssistantErrorDomain" && error.code == 1110
                    receive(noSpeech ? .silence : .failure(.unavailable))
                }
            }
            let engine = AVAudioEngine()
            guard AskyStartVoiceCapture(engine, { @Sendable [tap] buffer, _ in tap.append(buffer) }) else {
                receive(.failure(.device))
                return
            }
            self.engine = engine
            observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { _ in receive(.failure(.device)) }
            receive(.ready)
        }
    }

    private func stopCapture() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let engine { AskyStopVoiceCapture(engine) }
        engine = nil
        tap.end()
    }

    func endAudio() {
        queue.sync { stopCapture() }
    }

    func teardown() {
        queue.sync {
            stopCapture()
            task?.cancel()
            task = nil
            recognizer = nil
        }
    }
}
