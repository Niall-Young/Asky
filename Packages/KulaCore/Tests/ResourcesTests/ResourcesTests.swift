import Testing
import Foundation
@testable import Resources

@Suite struct ResourcesTests {
    @Test func lruRespectsCostLimitAndRecency() {
        let c = CostLRUCache<String, Int>(name: "t", costLimit: 100)
        c.insert(1, for: "a", cost: 40)
        c.insert(2, for: "b", cost: 40)
        _ = c.value(for: "a")            // a is now most recent
        c.insert(3, for: "c", cost: 40)  // evicts b
        #expect(c.value(for: "b") == nil)
        #expect(c.value(for: "a") == 1)
        #expect(c.totalCost <= 100)
        #expect(!c.insert(9, for: "huge", cost: 101))
        c.trim(toFraction: 0.5)
        #expect(c.totalCost <= 50)
    }

    @Test func budgetsMatchDocs() {
        #expect(Budgets.imageCacheBytes == 32 << 20)
        #expect(Budgets.textCacheBytes == 16 << 20)
        #expect(Budgets.historyFirstPage == 40)
        #expect(Budgets.messageWindow == 120)
        #expect(Budgets.maxToolRounds == 50)
    }

    @Test(.timeLimit(.minutes(1))) func cancelledWaitersLeaveWithoutWaitingForRelease() async throws {
        let limiter = ConcurrencyLimiter(limit: 1)
        await limiter.acquire()
        let queued = (0..<12).map { _ in
            Task { try await limiter.withCancellablePermit { _ = Issue.record("Cancelled operation ran") } }
        }
        while await limiter.waitingCount < queued.count { await Task.yield() }
        let start = ContinuousClock.now
        for task in queued { task.cancel() }
        for task in queued {
            do { try await task.value; Issue.record("Expected cancellation") }
            catch is CancellationError {}
        }
        #expect(start.duration(to: .now) < .milliseconds(50))
        #expect(await limiter.waitingCount == 0)
        #expect(await limiter.activeCount == 1)
        await limiter.release()
        #expect(await limiter.activeCount == 0)
        #expect(await limiter.peakActiveCount == 1)
        await limiter.resetPeakActiveCount()
        #expect(await limiter.peakActiveCount == 0)
    }

    @Test func limiterCapsConcurrency() async {
        let lim = ConcurrencyLimiter(limit: 2)
        let peak = Peak()
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<8 {
                g.addTask {
                    await lim.withPermit {
                        peak.enter()
                        try? await Task.sleep(for: .milliseconds(20))
                        peak.leave()
                    }
                }
            }
        }
        #expect(peak.max <= 2)
    }

    @Test func limiterClampsNonPositiveLimitAndPreventsReleaseUnderflow() async {
        let zeroLimiter = ConcurrencyLimiter(limit: 0)
        let negativeLimiter = ConcurrencyLimiter(limit: -5)
        // Extra release() calls before acquire must never underflow running below 0.
        await zeroLimiter.release()
        await zeroLimiter.release()

        let peak = Peak()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    await zeroLimiter.withPermit {
                        peak.enter()
                        try? await Task.sleep(for: .milliseconds(10))
                        peak.leave()
                    }
                }
            }
        }
        #expect(peak.max == 1)

        let ran = await negativeLimiter.withPermit { true }
        #expect(ran)
    }

    @Test func thumbnailDecodeIsBounded() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        try makePNG(width: 2000, height: 1000, to: url)
        let img = try #require(ThumbnailService.decode(url: url, maxPixelSize: 256))
        #expect(max(img.width, img.height) <= 256)
    }

    @Test func cachedThumbnailReturnsSynchronouslyAfterLoad() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try makePNG(width: 400, height: 200, to: url)
        let service = ThumbnailService()
        #expect(service.cachedThumbnail(for: url, maxPixelSize: 256) == nil)
        let loaded = try #require(await service.thumbnail(for: url, maxPixelSize: 256))
        let cached = try #require(service.cachedThumbnail(for: url, maxPixelSize: 256))
        #expect(cached.width == loaded.width && cached.height == loaded.height)
    }

    @Test func warmedThumbnailsFollowReplacementCorruptionAndDeletion() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let service = ThumbnailService()
        for side in [160, 1600] {
            try makePNG(width: 400, height: 200, to: url)
            let landscape = try #require(await service.thumbnail(for: url, maxPixelSize: side))
            #expect(landscape.width > landscape.height)
            try makePNG(width: 200, height: 400, to: url)
            let portrait = try #require(await service.thumbnail(for: url, maxPixelSize: side))
            #expect(portrait.height > portrait.width)
            try Data([137, 80, 78, 71]).write(to: url)
            #expect(await service.thumbnail(for: url, maxPixelSize: side) == nil)
            #expect(service.cachedThumbnail(for: url, maxPixelSize: side) == nil)
            try makePNG(width: 400, height: 200, to: url)
            _ = try #require(await service.thumbnail(for: url, maxPixelSize: side))
            try FileManager.default.removeItem(at: url)
            #expect(await service.thumbnail(for: url, maxPixelSize: side) == nil)
            #expect(service.cachedThumbnail(for: url, maxPixelSize: side) == nil)
        }
    }

    @Test func purgePreviewsDropsLargeBitmapsWhileKeepingRowThumbnails() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try makePNG(width: 800, height: 600, to: url)
        let service = ThumbnailService()
        _ = try #require(await service.thumbnail(for: url, maxPixelSize: 120))
        _ = try #require(await service.thumbnail(for: url, maxPixelSize: 512))
        #expect(service.cachedThumbnail(for: url, maxPixelSize: 120) != nil)
        #expect(service.cachedThumbnail(for: url, maxPixelSize: 512) != nil)
        service.purgePreviews()
        #expect(service.cachedThumbnail(for: url, maxPixelSize: 120) != nil)
        #expect(service.cachedThumbnail(for: url, maxPixelSize: 512) == nil)
        service.purgeAll()
        #expect(service.cachedThumbnail(for: url, maxPixelSize: 120) == nil)
    }
}

final class Peak: @unchecked Sendable {
    private let l = NSLock()
    private var cur = 0
    private(set) var max = 0
    func enter() { l.withLock { cur += 1; max = Swift.max(max, cur) } }
    func leave() { l.withLock { cur -= 1 } }
}

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func makePNG(width: Int, height: Int, to url: URL) throws {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(dest))
}
