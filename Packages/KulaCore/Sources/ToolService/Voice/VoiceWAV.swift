import AVFAudio
import Foundation

/// A bounded, single-channel 16 kHz PCM recording. Conversion runs on the capture queue after tap removal.
public enum VoiceWAV {
    public static let maxSeconds = 120
    public static let maxBytes = 44 + 16_000 * maxSeconds * 2
    static let silence = wrap(Data(count: 32_000))

    public static func encode(mono samples: [Float], sampleRate: Double) throws -> Data {
        guard (8_000...192_000).contains(sampleRate), !samples.isEmpty,
              samples.count <= Int(sampleRate * Double(maxSeconds)),
              let source = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.floatChannelData?[0],
              let converter = AVAudioConverter(from: source, to: target) else { throw TranscriptionError.audio }
        let count = AVAudioFrameCount(ceil(Double(samples.count) * 16_000 / sampleRate))
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: count) else { throw TranscriptionError.audio }
        input.frameLength = input.frameCapacity
        channel.update(from: samples, count: samples.count)
        let feed = Input(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            guard let buffer = feed.next else { state.pointee = .endOfStream; return nil }
            feed.next = nil
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0, let pcm = output.int16ChannelData?[0] else {
            throw TranscriptionError.audio
        }
        return wrap(Data(bytes: pcm, count: Int(output.frameLength) * 2))
    }

    // The converter invokes this input block synchronously on one queue.
    private final class Input: @unchecked Sendable {
        var next: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { next = buffer }
    }

    private static func wrap(_ pcm: Data) -> Data {
        var wav = Data()
        func field<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        wav.append(Data("RIFF".utf8))
        field(UInt32(36 + pcm.count))
        wav.append(Data("WAVEfmt ".utf8))
        field(UInt32(16))
        field(UInt16(1))
        field(UInt16(1))
        field(UInt32(16_000))
        field(UInt32(32_000))
        field(UInt16(2))
        field(UInt16(16))
        wav.append(Data("data".utf8))
        field(UInt32(pcm.count))
        wav.append(pcm)
        return wav
    }
}
