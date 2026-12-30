import AppKit
import Observation
import ScreenCaptureKit

struct VoiceCaptionLight: Sendable {
    let p10: Double
    let p90: Double

    private static let linear = (0...255).map { index in
        let c = Double(index) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func luminance(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Double {
        0.2126 * linear[Int(r)] + 0.7152 * linear[Int(g)] + 0.0722 * linear[Int(b)]
    }

    // ScreenCaptureKit converts the cropped display region to sRGB BGRA before delivery.
    static func measure(_ buffer: CVPixelBuffer) -> Self? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        var values = [Double]()
        values.reserveCapacity(w * h)
        for y in 0..<h {
            let row = (base + y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: 4 * w, by: 4) where row[x + 3] == 255 {
                values.append(luminance(row[x + 2], row[x + 1], row[x]))
            }
        }
        guard !values.isEmpty else { return nil }
        values.sort()
        return Self(p10: values[values.count / 10], p90: values[values.count * 9 / 10])
    }
}

enum VoiceCaptionInk: Sendable {
    case graphite, snow

    var rgb: UInt32 { self == .graphite ? 0x16181D : 0xFAFCFF }

    var luminance: Double {
        VoiceCaptionLight.luminance(UInt8(rgb >> 16), UInt8((rgb >> 8) & 255), UInt8(rgb & 255))
    }
}

struct VoiceCaptionContrast {
    private(set) var ink: VoiceCaptionInk?
    private var pending: VoiceCaptionInk?

    mutating func accept(_ light: VoiceCaptionLight) {
        let dark = (light.p10 + 0.05) / (VoiceCaptionInk.graphite.luminance + 0.05)
        let pale = (VoiceCaptionInk.snow.luminance + 0.05) / (light.p90 + 0.05)
        let best: VoiceCaptionInk = dark >= pale ? .graphite : .snow
        // A split background needs the local halo. Keep the last ink across noisy midtones.
        guard max(dark, pale) >= 4.5, best != ink else { pending = nil; return }
        if ink == nil || min(dark, pale) < 3.7 || (pending == best && abs(dark - pale) >= 0.8) {
            ink = best
            pending = nil
        } else {
            pending = abs(dark - pale) >= 0.8 ? best : nil
        }
    }
}

struct VoiceCaptionRegion: Equatable, Sendable {
    let display: CGDirectDisplayID
    let window: CGWindowID
    let rect: CGRect

    init?(display: CGDirectDisplayID, window: CGWindowID, screen: CGRect, caption: CGRect) {
        let crop = caption.insetBy(dx: -4, dy: -3).intersection(screen)
        guard !caption.isEmpty, !crop.isEmpty, window != 0 else { return nil }
        self.display = display
        self.window = window
        rect = CGRect(x: crop.minX - screen.minX, y: screen.maxY - crop.maxY,
                      width: crop.width, height: crop.height)
    }
}

@MainActor
protocol VoiceCaptionFeed: AnyObject {
    func start(_ region: VoiceCaptionRegion, report: @escaping @MainActor (VoiceCaptionLight?) -> Void) async throws
    func resize(_ rect: CGRect) async throws
    func stop()
}

@MainActor @Observable
final class VoiceCaptionSampler {
    private(set) var ink: VoiceCaptionInk?
    @ObservationIgnored private var contrast = VoiceCaptionContrast()
    private var region: VoiceCaptionRegion?
    private var feed: (any VoiceCaptionFeed)?
    private var work: Task<Void, Never>?
    private let authorized: () -> Bool
    private let makeFeed: () -> any VoiceCaptionFeed

    init(authorized: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         makeFeed: @escaping () -> any VoiceCaptionFeed = { VoiceCaptionScreenFeed() }) {
        self.authorized = authorized
        self.makeFeed = makeFeed
    }

    func follow(_ next: VoiceCaptionRegion?) {
        guard let next else { stop(); return }
        guard region != next else { return }
        if region?.display == next.display, region?.window == next.window {
            region = next
            if work == nil, let feed { scheduleResize(feed) }
            return
        }
        stop()
        guard authorized() else { return }
        region = next
        let source = makeFeed()
        feed = source
        work = Task { [weak self, source] in
            do {
                try Task.checkCancellation()
                try await source.start(next) { [weak self, weak source] sample in
                    guard let self, let source, self.feed === source else { return }
                    guard let sample else { self.stop(); return }
                    self.contrast.accept(sample)
                    if self.ink != self.contrast.ink { self.ink = self.contrast.ink }
                }
                guard let self, self.feed === source else { source.stop(); return }
                self.work = nil
                if self.region != next { self.scheduleResize(source) }
            } catch {
                if self?.feed === source { self?.stop() }
            }
        }
    }

    // Coalesce partial transcripts without restarting capture or queuing a resize per syllable.
    private func scheduleResize(_ source: any VoiceCaptionFeed) {
        work = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
                guard let next = self?.region, self?.feed === source else { return }
                try await source.resize(next.rect)
                guard let self, self.feed === source else { return }
                self.work = nil
                if self.region != next { self.scheduleResize(source) }
            } catch {
                if self?.feed === source { self?.stop() }
            }
        }
    }

    func stop() {
        work?.cancel()
        work = nil
        let old = feed
        feed = nil
        old?.stop()
        region = nil
        contrast = VoiceCaptionContrast()
        ink = nil
    }

    isolated deinit { stop() }
}

@MainActor
final class VoiceCaptionScreenFeed: NSObject, VoiceCaptionFeed, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var report: (@MainActor (VoiceCaptionLight?) -> Void)?

    static func configuration(_ rect: CGRect) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = 64
        config.height = rect.height > 56 ? 48 : (rect.height > 34 ? 32 : 16)
        config.scalesToFit = true
        config.preservesAspectRatio = false
        config.colorSpaceName = CGColorSpace.sRGB
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.capturesAudio = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: 4)
        config.queueDepth = 3
        return config
    }

    func start(_ region: VoiceCaptionRegion, report: @escaping @MainActor (VoiceCaptionLight?) -> Void) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw CancellationError() }
        var content = try await ScreenCaptureWatch.shared.fetchShareableContent()
        try Task.checkCancellation()
        // During the panel's 140 ms fade-in the window server may still omit it.
        if !content.windows.contains(where: { $0.windowID == region.window }) {
            try await Task.sleep(for: .milliseconds(150))
            guard CGPreflightScreenCaptureAccess() else { throw CancellationError() }
            content = try await ScreenCaptureWatch.shared.fetchShareableContent()
            try Task.checkCancellation()
        }
        guard let display = content.displays.first(where: { $0.displayID == region.display }),
              let hud = content.windows.first(where: { $0.windowID == region.window }),
              CGPreflightScreenCaptureAccess() else { throw CancellationError() }
        let filter = SCContentFilter(display: display, excludingWindows: [hud])
        let source = SCStream(filter: filter, configuration: Self.configuration(region.rect), delegate: self)
        try source.addStreamOutput(self, type: .screen,
                                   sampleHandlerQueue: DispatchQueue(label: "app.asky.voice.light", qos: .utility))
        self.report = report
        stream = source
        try await source.startCapture()
        // Stop can race a late successful start while the panel is being dismissed.
        if stream == nil { try? await source.stopCapture() }
    }

    func resize(_ rect: CGRect) async throws {
        try await stream?.updateConfiguration(Self.configuration(rect))
    }

    func stop() {
        report = nil
        guard let source = stream else { return }
        stream = nil
        try? source.removeStreamOutput(self, type: .screen)
        source.stopCapture(completionHandler: nil)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in self?.report?(nil) }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sample.imageBuffer, let light = VoiceCaptionLight.measure(buffer) else { return }
        Task { @MainActor [weak self] in self?.report?(light) }
    }
}
