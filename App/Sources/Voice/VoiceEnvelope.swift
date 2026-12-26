import Accelerate
import Foundation
import os

struct VoiceEnvelopeSample: Equatable, Sendable {
    var rms: Float = 0
    var bands: SIMD8<Float> = .zero
    static let zero = Self()

    static func normalized(_ rms: Float) -> Float {
        guard rms.isFinite, rms > 0 else { return 0 }
        return pow(min(1, max(0, (20 * log10(rms) + 52) / 41)), 0.72)
    }

    static func follow(_ previous: Float, _ value: Float) -> Float {
        let target = value < 0.035 ? 0 : value
        let result = previous + (target - previous) * (target > previous ? 0.42 : 0.15)
        return result < 0.001 ? 0 : result
    }
}

/// One writer (the input tap). Only a fixed-size snapshot crosses to the display.
final class VoiceEnvelope: @unchecked Sendable {
    private let latest = OSAllocatedUnfairLock(initialState: VoiceEnvelopeSample.zero)
    private let fft = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))
    private let edges: [Float] = [90, 220, 500, 1200, 2800, 6500]
    private let window = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
    private let real = UnsafeMutablePointer<Float>.allocate(capacity: 512)
    private let imaginary = UnsafeMutablePointer<Float>.allocate(capacity: 512)
    private var smoothed = VoiceEnvelopeSample.zero

    init() {
        vDSP_hann_window(window, 1024, Int32(vDSP_HANN_NORM))
    }

    deinit {
        if let fft { vDSP_destroy_fftsetup(fft) }
        window.deallocate()
        samples.deallocate()
        real.deallocate()
        imaginary.deallocate()
    }

    var snapshot: VoiceEnvelopeSample { latest.withLock { $0 } }

    func clear() { latest.withLock { $0 = .zero } }

    func consume(_ input: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        guard let fft, count > 0, sampleRate.isFinite, sampleRate >= 8000 else { return }
        let n = min(1024, count)
        let frame = input.advanced(by: count - n)
        var rms: Float = 0
        vDSP_rmsqv(input, 1, &rms, vDSP_Length(count))
        smoothed.rms = VoiceEnvelopeSample.follow(smoothed.rms, VoiceEnvelopeSample.normalized(rms))

        // Center short buffers in the Hann window, then reuse the sample storage for power bins.
        if n < 1024 { vDSP_vclr(samples, 1, 1024) }
        let offset = (1024 - n) / 2
        vDSP_vmul(frame, 1, window + offset, 1, samples + offset, 1, vDSP_Length(n))
        var split = DSPSplitComplex(realp: real, imagp: imaginary)
        samples.withMemoryRebound(to: DSPComplex.self, capacity: 512) {
            vDSP_ctoz($0, 2, &split, 1, 512)
        }
        vDSP_fft_zrip(fft, &split, 1, 10, FFTDirection(FFT_FORWARD))
        vDSP_zvmags(&split, 1, samples, 1, 512)
        let bins = 1024 / Float(sampleRate)
        for index in 0..<5 {
            let low = max(1, min(512, Int(ceil(edges[index] * bins))))
            let high = min(512, Int(ceil(edges[index + 1] * bins)))
            var power: Float = 0
            if high > low { vDSP_sve(samples + low, 1, &power, vDSP_Length(high - low)) }
            let energy = VoiceEnvelopeSample.normalized(sqrt(power) / Float(n))
            smoothed.bands[index] = VoiceEnvelopeSample.follow(smoothed.bands[index], energy)
        }
        latest.withLock { $0 = smoothed }
    }
}
