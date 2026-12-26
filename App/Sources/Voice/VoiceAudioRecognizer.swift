import AVFoundation
import Foundation
import Speech
import ToolService
import VoiceCaptureShim
import os

enum VoiceAudioEvent: Sendable {
    case ready
    case audio(Data)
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
    let request: SFSpeechAudioBufferRecognitionRequest?
    private var samples: [Float] = []
    private var rate: Double = 0

    init(external: Bool) {
        request = external ? nil : SFSpeechAudioBufferRecognitionRequest()
    }

    // Reserve on the capture queue so ordinary 44.1/48 kHz taps never resize the array in real time.
    func prepare() {
        if request == nil { samples.reserveCapacity(48_000 * VoiceWAV.maxSeconds) }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        accepting.withLockUnchecked { active in
            guard active else { return }
            if let request {
                request.append(buffer)
            } else {
                let sampleRate = buffer.format.sampleRate
                guard (8_000...192_000).contains(sampleRate), rate == 0 || rate == sampleRate else { return }
                rate = sampleRate
                let remaining = Int(rate * Double(VoiceWAV.maxSeconds)) - samples.count
                let count = min(remaining, Int(buffer.frameLength))
                if count > 0 { samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count)) }
            }
            envelope.consume(channel, count: Int(buffer.frameLength), sampleRate: buffer.format.sampleRate)
        }
    }

    func end() -> ([Float], Double) {
        accepting.withLock { active in
            active = false
            request?.endAudio()
            envelope.clear()
            defer { samples = [] }
            return (samples, rate)
        }
    }
}

/// A fresh, single-use recognition session. Lifecycle operations run on one serial GCD queue.
/// The tap and recognition callbacks never synchronously dispatch back to that queue.
final class VoiceAudioRecognizer: VoiceRecording, @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.asky.voice.capture", qos: .userInitiated)
    private let tap: VoiceAudioTap
    private var receiver: (@Sendable (VoiceAudioEvent) -> Void)?

    init(external: Bool = false) { tap = VoiceAudioTap(external: external) }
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
            guard AVCaptureDevice.default(for: .audio) != nil else {
                receive(.failure(.device))
                return
            }
            if let request = tap.request {
                guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                    receive(.failure(.speech))
                    return
                }
                guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
                    receive(.failure(.unavailable))
                    return
                }
                self.recognizer = recognizer
                request.shouldReportPartialResults = true
                request.addsPunctuation = true
                request.requiresOnDeviceRecognition = true
                task = recognizer.recognitionTask(with: request) { @Sendable result, error in
                    if let result {
                        receive(.transcript(result.bestTranscription.formattedString, final: result.isFinal))
                        if result.isFinal { return }
                    }
                    if let error = error as NSError? {
                        let noSpeech = error.domain == "kAFAssistantErrorDomain" && error.code == 1110
                        receive(noSpeech ? .silence : .failure(.unavailable))
                    }
                }
            } else {
                receiver = receive
            }
            tap.prepare()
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

    private func stopCapture(submit: Bool) {
        guard let current = engine else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        AskyStopVoiceCapture(current)
        engine = nil
        let (samples, rate) = tap.end()
        defer { receiver = nil }
        guard submit, let receiver else { return }
        do { receiver(.audio(try VoiceWAV.encode(mono: samples, sampleRate: rate))) }
        catch { receiver(.failure(.transcription(.audio))) }
    }

    func endAudio() {
        queue.async { [self] in stopCapture(submit: true) }
    }

    func teardown() {
        queue.async { [self] in
            stopCapture(submit: false)
            receiver = nil
            task?.cancel()
            task = nil
            recognizer = nil
        }
    }
}
